import Foundation
import os
import Testing
import ZDRCrypto
@testable import ZDRProtocol

// MARK: - Build 29 error-only OTLP reporter tests

private final class Build29SpyExporter: ZDRLogExporting, @unchecked Sendable {
    private let lock = NSLock()
    private var _payloads: [Data] = []
    private var _status: Int? = 202

    var payloads: [Data] { lock.withLock { _payloads } }
    var calls: Int { lock.withLock { _payloads.count } }

    func setStatus(_ status: Int?) {
        lock.withLock { _status = status }
    }

    func send(payload: Data) async -> Int? {
        lock.withLock { _payloads.append(payload) }
        return lock.withLock { _status }
    }
}

private final class Build29OTLPURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            var req = request
            if req.httpBody == nil, let stream = req.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buf = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let n = stream.read(&buf, maxLength: buf.count)
                    if n <= 0 { break }
                    data.append(buf, count: n)
                }
                req.httpBody = data
            }
            let (response, data) = try handler(req)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func build29Decode(_ data: Data) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func build29ResourceAttributes(_ payload: [String: Any]) throws -> [String: String] {
    let resourceLogs = try #require(payload["resourceLogs"] as? [[String: Any]])
    let first = try #require(resourceLogs.first)
    let resource = try #require(first["resource"] as? [String: Any])
    let attributes = try #require(resource["attributes"] as? [[String: Any]])
    var result: [String: String] = [:]
    for attribute in attributes {
        let key = try #require(attribute["key"] as? String)
        let value = try #require(attribute["value"] as? [String: Any])
        result[key] = try #require(value["stringValue"] as? String)
    }
    return result
}

@Suite("Build 29 error-only OTLP reporting", .serialized)
struct Build29ErrorReportingTests {
    private let fixedNow = Date(timeIntervalSince1970: 1_798_000_000)
    private let expectedNanos = "1798000000000000000"

    @Test("Default is OFF and build 29 errors make no network request until the user opts in")
    func defaultOffAndBetaCannotForce() async throws {
        let spy = Build29SpyExporter()
        let fixedNow = self.fixedNow
        let reporter = ZDRErrorReporter(
            exporter: spy,
            versionProvider: { "0.1.0 (29)" },
            channelProvider: { .beta }, // beta channel must not force reporting
            osVersionProvider: { "27.2" },
            nowProvider: { fixedNow }
        )
        #expect(reporter.isEnabled == false)

        #expect(reporter.record(errorType: "network.timeout", category: .network, summary: "Request timed out") == nil)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(spy.calls == 0)

        // Beta remains off until the user toggles it. There is no policy setter.
        #expect(reporter.isEnabled == false)
        #expect(reporter.makePayload(errorType: "network.timeout", category: .network, summary: "Request timed out") != nil)

        // User opt-in is the only path that sends.
        reporter.isEnabled = true
        let task = try #require(reporter.record(errorType: "network.timeout", category: .network, summary: "Request timed out"))
        #expect(await task.value == 202)
        #expect(spy.calls == 1)
    }

    @Test("Opt-in payload matches the OTLP/HTTP JSON logs contract exactly")
    func payloadShape() async throws {
        let spy = Build29SpyExporter()
        let fixedNow = self.fixedNow
        let reporter = ZDRErrorReporter(
            exporter: spy,
            versionProvider: { "0.1.0 (29)" },
            channelProvider: { .beta },
            osVersionProvider: { "27.2" },
            nowProvider: { fixedNow }
        )
        reporter.isEnabled = true
        let task = try #require(reporter.record(errorType: "network.timeout", category: .network, summary: "Request timed out"))
        #expect(await task.value == 202)

        let expectedNanos = self.expectedNanos
        let payloadData = try #require(spy.payloads.first)
        let payload = try build29Decode(payloadData)
        #expect(Set(payload.keys) == ["resourceLogs"])

        let resourceAttributes = try build29ResourceAttributes(payload)
        #expect(Set(resourceAttributes.keys) == [
            "service.name", "service.version", "os.type", "os.version",
            "host.arch", "deployment.environment.name"
        ])
        #expect(resourceAttributes["service.name"] == "zdr-ios")
        #expect(resourceAttributes["service.version"] == "0.1.0 (29)")
        #expect(resourceAttributes["os.type"] == "ios")
        #expect(resourceAttributes["os.version"] == "27.2")
        #expect(resourceAttributes["host.arch"] == ZDRErrorReporter.currentArch)
        #expect(resourceAttributes["deployment.environment.name"] == "beta")

        let resourceLogs = try #require(payload["resourceLogs"] as? [[String: Any]])
        let scopeLogs = try #require(resourceLogs.first?["scopeLogs"] as? [[String: Any]])
        let scope = try #require(scopeLogs.first?["scope"] as? [String: Any])
        #expect(scope["name"] as? String == "zdr.error-reporting")
        #expect(scope["version"] as? String == "0.1.0")

        let records = try #require(scopeLogs.first?["logRecords"] as? [[String: Any]])
        #expect(records.count == 1)
        let record = try #require(records.first)
        #expect(record["timeUnixNano"] as? String == expectedNanos)
        #expect(record["observedTimeUnixNano"] as? String == expectedNanos)
        #expect((record["timeUnixNano"] as? String).flatMap(UInt64.init) != nil)
        #expect(record["severityNumber"] as? Int == 17)
        #expect(record["severityText"] as? String == "ERROR")

        let body = try #require(record["body"] as? [String: Any])
        #expect(Set(body.keys) == ["stringValue"])
        #expect(body["stringValue"] as? String == "Request timed out")

        let attributes = try #require(record["attributes"] as? [[String: Any]])
        var recordAttributes: [String: String] = [:]
        for attribute in attributes {
            let key = try #require(attribute["key"] as? String)
            let value = try #require(attribute["value"] as? [String: Any])
            recordAttributes[key] = try #require(value["stringValue"] as? String)
        }
        #expect(Set(recordAttributes.keys) == ["error.type", "error.category"])
        #expect(recordAttributes["error.type"] == "network.timeout")
        #expect(recordAttributes["error.category"] == "network")

        // No account, device, user, prompt, context-map or metrics fields may appear.
        let jsonText = String(decoding: payloadData, as: UTF8.self)
        for forbidden in ["user_id", "device_id", "account_id", "email", "prompt", "context", "metric", "authorization"] {
            #expect(!jsonText.lowercased().contains("\"\(forbidden)\"") && !jsonText.lowercased().contains("\"\(forbidden)s\""))
        }
    }

    @Test("Scrubber removes tokens, emails, IPv4/IPv6 and home paths and caps the summary at 512")
    func scrubber() throws {
        let raw = "Bearer sk-live-secret zdr_live_abcdef123456 user@example.com 192.168.1.10 2001:db8::1 /Users/alice/Library/App /private/var/mobile/Containers/Data /var/mobile/tmp failed"
        let scrubbed = ZDRErrorScrubber.scrubSummary(raw)
        #expect(!scrubbed.contains("sk-live-secret"))
        #expect(!scrubbed.contains("zdr_live_abcdef123456"))
        #expect(!scrubbed.contains("user@example.com"))
        #expect(!scrubbed.contains("192.168.1.10"))
        #expect(!scrubbed.contains("2001:db8::1"))
        #expect(!scrubbed.contains("/Users/alice"))
        #expect(!scrubbed.contains("/private/var/mobile"))
        #expect(!scrubbed.contains("/var/mobile"))
        #expect(scrubbed.lowercased().contains("[redacted"))

        let long = String(repeating: "x", count: 2_000)
        #expect(ZDRErrorScrubber.scrubSummary(long).count == ZDRErrorScrubber.maxSummaryRunes)
        #expect(ZDRErrorScrubber.scrubSummary("").isEmpty)
        #expect(ZDRErrorScrubber.sanitizeErrorType("bad type with spaces") == "badtypewithspaces")
        #expect(ZDRErrorScrubber.sanitizeErrorType("") == "unknown_error")
        #expect(ZDRErrorScrubber.scrubSummary("Contact a@b.co at 10.0.0.1").contains("[redacted-email]"))
    }

    @Test("Endpoint resolver defaults to otel.zdr.sh, supports env/Info.plist debug overrides and rejects insecure URLs")
    func endpointResolution() {
        #expect(ZDRLogEndpointResolver.resolve(environment: [:], infoDictionary: nil) == URL(string: "https://otel.zdr.sh/v1/logs"))
        let env = ["ZDR_OTEL_LOGS_ENDPOINT": "https://staging.example.test/v1/logs"]
        #expect(ZDRLogEndpointResolver.resolve(environment: env, infoDictionary: nil) == URL(string: "https://staging.example.test/v1/logs"))
        let plist = ["ZDROtelLogsEndpoint": "https://plist.example.test/v1/logs"]
        #expect(ZDRLogEndpointResolver.resolve(environment: [:], infoDictionary: plist) == URL(string: "https://plist.example.test/v1/logs"))
        #expect(ZDRLogEndpointResolver.resolve(environment: env, infoDictionary: plist) == URL(string: "https://staging.example.test/v1/logs"))
        #expect(ZDRLogEndpointResolver.resolve(environment: ["ZDR_OTEL_LOGS_ENDPOINT": "http://insecure.example.test/v1/logs"], infoDictionary: nil) == ZDRLogEndpointResolver.defaultEndpointURL)
        #expect(ZDRLogEndpointResolver.resolve(environment: ["ZDR_OTEL_LOGS_ENDPOINT": "http://127.0.0.1:4318/v1/logs"], infoDictionary: nil) == ZDRLogEndpointResolver.defaultEndpointURL)
        #expect(ZDRLogEndpointResolver.resolve(environment: ["ZDR_OTEL_LOGS_ENDPOINT": "http://127.0.0.1:4318/v1/logs"], infoDictionary: nil, allowLoopback: true) == URL(string: "http://127.0.0.1:4318/v1/logs"))
        #expect(ZDRLogEndpointResolver.resolve(environment: ["ZDR_OTEL_LOGS_ENDPOINT": "https://user:pass@example.test/logs"], infoDictionary: nil) == ZDRLogEndpointResolver.defaultEndpointURL)
    }

    @Test("HTTP exporter posts JSON to /v1/logs without cookies or Authorization")
    func httpExporter() async throws {
        let payload = Data(#"{"resourceLogs":[]}"#.utf8)
        final class Captured: @unchecked Sendable {
            private let lock = NSLock()
            var request: URLRequest?
            func set(_ request: URLRequest) { lock.withLock { self.request = request } }
            var value: URLRequest? { lock.withLock { request } }
        }
        let captured = Captured()
        Build29OTLPURLProtocol.handler = { request in
            captured.set(request)
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 202,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data())
        }
        defer { Build29OTLPURLProtocol.handler = nil }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Build29OTLPURLProtocol.self]
        let session = URLSession(configuration: config)
        let exporter = ZDRHTTPLogExporter(
            endpointURL: URL(string: "https://otel.example.test/v1/logs")!,
            session: session,
            suppressInAutomatedTests: false
        )
        #expect(exporter.endpointURL.absoluteString == "https://otel.example.test/v1/logs")
        let status = await exporter.send(payload: payload)
        #expect(status == 202)

        let request = try #require(captured.value)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/v1/logs")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.httpShouldHandleCookies == false)
        #expect(request.httpBody == payload)

        // Oversized payloads are rejected locally.
        let oversized = Data(repeating: 1, count: ZDRHTTPLogExporter.maxPayloadBytes + 1)
        #expect(await exporter.send(payload: oversized) == nil)
        #expect(await exporter.send(payload: Data()) == nil)
    }

    @Test("Release channel detection identifies TestFlight and debug as beta without enabling reporting")
    func releaseChannelDetection() {
        let prodReceipt = URL(fileURLWithPath: "/private/var/StoreKit/receipt")
        let sandboxReceipt = URL(fileURLWithPath: "/private/var/StoreKit/sandboxReceipt")
        #expect(ZDRReleaseChannel.detectCurrent(isDebug: false, receiptURL: prodReceipt, hasEmbeddedProvisioningProfile: true) == .beta)
        #expect(ZDRReleaseChannel.detectCurrent(isDebug: false, receiptURL: prodReceipt, hasEmbeddedProvisioningProfile: false) == .stable)
        #expect(ZDRReleaseChannel.detectCurrent(isDebug: false, receiptURL: sandboxReceipt, hasEmbeddedProvisioningProfile: false) == .beta)
        #expect(ZDRReleaseChannel.detectCurrent(isDebug: false, receiptURL: prodReceipt, hasEmbeddedProvisioningProfile: nil) == .stable)
    }
}
