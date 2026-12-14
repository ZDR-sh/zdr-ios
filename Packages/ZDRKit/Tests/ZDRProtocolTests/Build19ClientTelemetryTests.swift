import Foundation
import os
import Testing
@testable import ZDRCrypto
@testable import ZDRProtocol

// MARK: - Build 19 Client Telemetry Test Doubles

private final class B19TelemetryClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ initial: Date = Date(timeIntervalSince1970: 1_750_000_000)) {
        self.current = initial
    }

    func now() -> Date {
        lock.withLock { current }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock {
            current = current.addingTimeInterval(seconds)
        }
    }
}

private struct B19RecordedRequest: Sendable {
    let payload: Data
    let bearerToken: String?

    var jsonObject: [String: Any]? {
        (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any]
    }
}

private final class B19MockTelemetryTransport: ZDRTelemetryTransporting, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [B19RecordedRequest] = []
    private var _statusCode: Int?
    private var _delayNanoseconds: UInt64 = 0
    private var _cancelledCount: Int = 0

    init(statusCode: Int? = 202, delayNanoseconds: UInt64 = 0) {
        self._statusCode = statusCode
        self._delayNanoseconds = delayNanoseconds
    }

    var requests: [B19RecordedRequest] {
        lock.withLock { _requests }
    }

    var cancelledCount: Int {
        lock.withLock { _cancelledCount }
    }

    func send(payload: Data, bearerToken: String?) async -> Int? {
        let (delay, code) = lock.withLock { (_delayNanoseconds, _statusCode) }
        if delay > 0 {
            do {
                try await Task.sleep(nanoseconds: delay)
            } catch {
                lock.withLock { _cancelledCount += 1 }
                return nil
            }
        }
        lock.withLock {
            _requests.append(B19RecordedRequest(payload: payload, bearerToken: bearerToken))
        }
        return code
    }
}

private final class B19URLProtocol: URLProtocol, @unchecked Sendable {
    enum Action: Sendable {
        case http(statusCode: Int, body: Data)
        case nonHTTP(Data)
        case fail(Error)
    }

    typealias Handler = @Sendable (URLRequest) -> Action

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]

    static func register(id: String, handler: @escaping Handler) {
        lock.withLock { handlers[id] = handler }
    }

    static func unregister(id: String) {
        lock.withLock { _ = handlers.removeValue(forKey: id) }
    }

    static func makeSession(handlerID: String) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [B19URLProtocol.self]
        config.httpAdditionalHeaders = ["X-B19-Handler-ID": handlerID]
        return URLSession(configuration: config)
    }

    static func readBody(_ request: URLRequest) -> Data {
        if let data = request.httpBody, !data.isEmpty {
            return data
        }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            out.append(buffer, count: count)
        }
        return out
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handlerID = request.value(forHTTPHeaderField: "X-B19-Handler-ID") ?? ""
        let handler = Self.lock.withLock { Self.handlers[handlerID] }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        switch handler(request) {
        case .http(let statusCode, let body):
            let response = HTTPURLResponse(
                url: request.url ?? URL(string: "https://api.zdr.sh")!,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        case .nonHTTP(let body):
            let response = URLResponse(
                url: request.url ?? URL(string: "https://api.zdr.sh")!,
                mimeType: "application/json",
                expectedContentLength: body.count,
                textEncodingName: nil
            )
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        case .fail(let error):
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class B19Keychain: KeychainStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: [String: Data]] = [:]
    private var shouldFailSave = false

    func setShouldFailSave(_ fail: Bool) {
        lock.withLock { shouldFailSave = fail }
    }

    func save(_ data: Data, service: String, account: String) throws {
        try lock.withLock {
            if shouldFailSave {
                throw NSError(domain: "B19Keychain", code: -25308)
            }
            items[service, default: [:]][account] = data
        }
    }

    func load(service: String, account: String) throws -> Data? {
        lock.withLock { items[service]?[account] }
    }

    func delete(service: String, account: String) throws {
        lock.withLock { _ = items[service]?.removeValue(forKey: account) }
    }

    func listAccounts(service: String) throws -> [String] {
        lock.withLock { Array((items[service] ?? [:]).keys) }
    }

    func deleteAll(service: String) throws {
        lock.withLock { _ = items.removeValue(forKey: service) }
    }
}

private struct B19FailingImageGenerator: ZDRImageGenerating {
    let error: Error
    func generatePNG(prompt: String, style: ZDRImageStyle) async throws -> Data {
        throw error
    }
}

private final class B19FailingVoiceEngine: ZDRVoiceDictationEngine, @unchecked Sendable {
    let error: Error
    init(error: Error) { self.error = error }

    var isOnDeviceRecognitionAvailable: Bool { true }

    func startDictation(locale: Locale) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        let err = self.error
        return AsyncThrowingStream { continuation in
            continuation.finish(throwing: err)
        }
    }

    func stopDictation() async {}
    func cancelDictation() async {}
}

private struct B19FailingReleaseFetcher: ZDRAppReleaseFetching {
    func fetchReleaseManifest() async throws -> ZDRAppReleaseManifest? {
        throw URLError(.timedOut)
    }
}

private struct B19SampleError: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private final class B19FailingLiveActivityDriver: ZDRLiveActivityDriver, @unchecked Sendable {
    var areActivitiesEnabled: Bool { true }
    var hasAnyActiveActivities: Bool { false }
    func isActivityActive(id: String) -> Bool { false }

    func start(
        attributes: ZDRAgentActivityAttributes,
        state: ZDRAgentActivityAttributes.ContentState,
        staleDate: Date?
    ) throws -> String {
        throw B19SampleError(message: "activity_limit_reached")
    }

    func update(
        activityID: String,
        state: ZDRAgentActivityAttributes.ContentState,
        staleDate: Date?
    ) async {}

    func end(
        activityID: String?,
        finalState: ZDRAgentActivityAttributes.ContentState?,
        dismissal: ZDRLiveActivityDismissalPolicy
    ) async {}
}

private final class B19MockHostedTransport: HostedAgentTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _homeResult: Result<HostedAgentHome, Error>
    private var _decideError: Error?
    private var _turnEvents: [HostedAgentTurnEvent] = []

    init(homeResult: Result<HostedAgentHome, Error>) {
        self._homeResult = homeResult
    }

    func setHomeResult(_ result: Result<HostedAgentHome, Error>) {
        lock.withLock { _homeResult = result }
    }

    func setDecideError(_ error: Error?) {
        lock.withLock { _decideError = error }
    }

    func setTurnEvents(_ events: [HostedAgentTurnEvent]) {
        lock.withLock { _turnEvents = events }
    }

    func bootstrapSession(force: Bool) async throws {}
    func resetSessionForBurn() async {}

    func fetchHome() async throws -> HostedAgentHome {
        try lock.withLock { try _homeResult.get() }
    }

    func createAgent(name: String, purpose: String) async throws -> HostedAgentHome {
        try lock.withLock { try _homeResult.get() }
    }

    func setPaused(agentID: String, paused: Bool) async throws -> HostedAgentState { .ready }

    func rebuild(agentID: String, note: String) async throws -> HostedAgentHome {
        try lock.withLock { try _homeResult.get() }
    }

    func deleteAgent(agentID: String) async throws {}

    func bindConversation(agentID: String) async throws -> HostedAgentConversation {
        HostedAgentConversation(conversationID: "conv-1")
    }

    func fetchMessages(
        conversationID: String,
        after sequence: Int?
    ) async throws -> HostedAgentMessagePage {
        HostedAgentMessagePage(messages: [], hasMore: false)
    }

    func fetchRuns(agentID: String) async throws -> HostedAgentRunList {
        HostedAgentRunList(runs: [], nextBefore: nil)
    }

    func fetchTransitions(agentID: String) async throws -> [HostedAgentTransition] { [] }

    func decideApproval(
        agentID: String,
        approvalID: String,
        decision: HostedAgentApprovalDecision
    ) async throws -> HostedAgentApproval {
        if let err = lock.withLock({ _decideError }) {
            throw err
        }
        return HostedAgentApproval(id: approvalID, state: .approved)
    }

    func turn(
        agentID: String,
        conversationID: String,
        model: String,
        turnID: String,
        text: String
    ) async -> HostedAgentTurnStream {
        let events = lock.withLock { _turnEvents }
        let stream = AsyncThrowingStream<HostedAgentTurnEvent, Error> { continuation in
            for event in events {
                continuation.yield(event)
            }
            continuation.finish()
        }
        return HostedAgentTurnStream(events: stream, cancellation: {})
    }
}

private func waitForCondition(
    timeoutNanoseconds: UInt64 = 5_000_000_000,
    _ predicate: @escaping @Sendable () async -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .nanoseconds(Int64(timeoutNanoseconds)))
    while ContinuousClock.now < deadline {
        if await predicate() {
            return true
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return await predicate()
}

// MARK: - Build 19 Client Telemetry Tests

@Suite("Build 19 Client Telemetry & Policy")
struct Build19ClientTelemetryTests {

    @Test("Categories, channels, architecture, version formatting, and wire JSON schema")
    func categoriesChannelsVersionAndWireSchema() throws {
        #expect(
            Set(ZDRTelemetryCategory.allCases.map(\.rawValue))
                == Set(["updater", "crash", "auth", "runtime", "tool", "network", "ui"])
        )
        #expect(Set(ZDRTelemetryChannel.allCases.map(\.rawValue)) == Set(["stable", "beta"]))

        #expect(ZDRTelemetryChannel.detectCurrent() == .beta)
        #expect(ZDRTelemetryChannel.detectCurrent(isDebug: true) == .beta)
        #expect(
            ZDRTelemetryChannel.detectCurrent(
                isDebug: false,
                receiptURL: URL(fileURLWithPath: "/private/var/StoreKit/sandboxReceipt")
            ) == .beta
        )
        #expect(
            ZDRTelemetryChannel.detectCurrent(
                isDebug: false,
                receiptURL: URL(fileURLWithPath: "/private/var/StoreKit/receipt")
            ) == .stable
        )
        let bundleChannel = ZDRTelemetryChannel.detectCurrent(bundle: .main, isDebug: false)
        #expect(bundleChannel == .beta || bundleChannel == .stable)

        #expect(["arm64", "x86_64", "unknown"].contains(ZDRTelemetryErrorEvent.currentArch))
        #expect(!ZDRTelemetryErrorEvent.currentAppVersion().isEmpty)
        #expect(ZDRTelemetryErrorEvent.formatAppVersion(shortVersion: "0.1.0", buildVersion: "19") == "0.1.0 (19)")
        #expect(ZDRTelemetryErrorEvent.formatAppVersion(shortVersion: "1.2.0", buildVersion: nil) == "1.2.0")
        #expect(ZDRTelemetryErrorEvent.formatAppVersion(shortVersion: nil, buildVersion: "42") == "42")
        #expect(ZDRTelemetryErrorEvent.formatAppVersion(shortVersion: "  \u{0000}\u{200B} ", buildVersion: "") == "0.1.0")

        // Verify strict wire JSON contract (no unknown keys, no nulls in context)
        let eventWithContext = ZDRTelemetryErrorEvent(
            version: "0.1.0 (19)",
            channel: .beta,
            category: .network,
            errorCode: "network.timeout",
            errorSummary: "Timed out talking to 10.0.0.1 for alice@example.com",
            context: [
                "attempt": .int(2),
                "retryable": .bool(true),
                "latency_ms": .double(123.5),
                "nan_drop": .double(.nan),
                "inf_drop": .double(.infinity),
                "note": .string("See /Users/alice/secret.txt with Bearer tok123456")
            ],
            occurredAtMS: 1_750_000_000_000
        )

        let data = try JSONEncoder().encode(eventWithContext)
        let dict = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let allowedTopKeys: Set<String> = [
            "app", "version", "os", "arch", "channel", "category",
            "error_code", "error_summary", "context", "occurred_at_ms"
        ]
        #expect(Set(dict.keys).isSubset(of: allowedTopKeys))
        #expect(dict["app"] as? String == "zdr-ios")
        #expect(dict["version"] as? String == "0.1.0 (19)")
        #expect(dict["os"] as? String == "ios")
        #expect(dict["channel"] as? String == "beta")
        #expect(dict["category"] as? String == "network")
        #expect(dict["error_code"] as? String == "network.timeout")
        #expect(dict["occurred_at_ms"] as? Int64 == 1_750_000_000_000)

        let summary = try #require(dict["error_summary"] as? String)
        #expect(!summary.contains("10.0.0.1"))
        #expect(!summary.contains("alice@example.com"))
        #expect(summary.contains("[redacted-ip]"))
        #expect(summary.contains("[redacted-email]"))

        let ctx = try #require(dict["context"] as? [String: Any])
        #expect(ctx["nan_drop"] == nil)
        #expect(ctx["inf_drop"] == nil)
        #expect(ctx["attempt"] as? Int == 2)
        #expect(ctx["retryable"] as? Bool == true)
        #expect(ctx["latency_ms"] as? Double == 123.5)
        let ctxNote = try #require(ctx["note"] as? String)
        #expect(!ctxNote.contains("/Users/alice"))
        #expect(!ctxNote.contains("tok123456"))
        #expect(ctxNote.contains("/[redacted-path]"))
        #expect(ctxNote.contains("Bearer [redacted]"))
        for value in ctx.values {
            #expect(!(value is NSNull))
            #expect(!(value is [String: Any]))
            #expect(!(value is [Any]))
        }

        // Empty context must be omitted entirely (never encoded as null)
        let eventWithoutContext = ZDRTelemetryErrorEvent(
            version: "0.1.0 (19)",
            channel: .stable,
            category: .ui,
            errorCode: "ui.render",
            errorSummary: "Layout fallback",
            context: ["bad key!": .string("ignored"), "nan": .double(.nan)],
            occurredAtMS: 1_750_000_000_123
        )
        let dataNoCtx = try JSONEncoder().encode(eventWithoutContext)
        let dictNoCtx = try #require(try JSONSerialization.jsonObject(with: dataNoCtx) as? [String: Any])
        #expect(dictNoCtx["context"] == nil)

        // Direct encoding of non-finite double encodes safely as 0.0 (never throws or writes null)
        let nanEncoded = try JSONEncoder().encode(["v": ZDRTelemetryContextValue.double(.nan)])
        let nanObj = try #require(try JSONSerialization.jsonObject(with: nanEncoded) as? [String: Any])
        #expect(nanObj["v"] as? Double == 0.0)
    }

    @Test("Scrubber redacts secrets, Bearer, emails, IPv4, paths, control/Cf chars, and enforces all caps")
    func scrubberComprehensiveRedactionAndCaps() {
        #expect(ZDRTelemetryScrubber.scrubText("hello", maxRunes: 0) == "")

        let dirty = """
        \u{0000}\u{0007}\u{200B}\u{202E}\u{FEFF}  Key zdr_live_123456789012345678901234 \
        and Bearer eyJhbGciOiJIUzI1NiJ9.payload.sig \
        from user+tag@company.example.com at 192.168.10.25 \
        paths /Users/alice/Documents/file.txt /var/mobile/Containers/Data/app.db /private/var/tmp/x.log \
        version 1.2.3\n\t   tail\u{007F}
        """
        let scrubbed = ZDRTelemetryScrubber.scrubText(dirty, maxRunes: 512)
        #expect(!scrubbed.contains("zdr_live_123456789012345678901234"))
        #expect(!scrubbed.contains("eyJhbGciOiJIUzI1NiJ9"))
        #expect(!scrubbed.contains("user+tag@company.example.com"))
        #expect(!scrubbed.contains("192.168.10.25"))
        #expect(!scrubbed.contains("/Users/alice"))
        #expect(!scrubbed.contains("/var/mobile"))
        #expect(!scrubbed.contains("/private/var"))
        #expect(scrubbed.contains("Bearer [redacted]"))
        #expect(scrubbed.contains("[redacted-email]"))
        #expect(scrubbed.contains("[redacted-ip]"))
        #expect(scrubbed.contains("/[redacted-path]"))
        #expect(scrubbed.contains("version 1.2.3 tail"))
        for scalar in scrubbed.unicodeScalars {
            #expect(scalar.properties.generalCategory != .control)
            #expect(scalar.properties.generalCategory != .format)
        }

        // Clamping by Unicode scalars & pending space boundary
        let longText = String(repeating: "a", count: 700)
        #expect(ZDRTelemetryScrubber.scrubText(longText, maxRunes: 512).unicodeScalars.count == 512)
        #expect(ZDRTelemetryScrubber.scrubText("abc def", maxRunes: 4) == "abc")
        #expect(ZDRTelemetryScrubber.scrubText("abc def", maxRunes: 5) == "abc d")

        // Error code sanitization
        #expect(ZDRTelemetryScrubber.sanitizeErrorCode("auth.unauthorized:401/v1-ok_2") == "auth.unauthorized:401/v1-ok_2")
        #expect(ZDRTelemetryScrubber.sanitizeErrorCode("  !@#$%^&*()  ") == "unknown_error")
        let overlongCode = String(repeating: "x", count: 100)
        #expect(ZDRTelemetryScrubber.sanitizeErrorCode(overlongCode).count == 64)

        // Version sanitization
        #expect(ZDRTelemetryScrubber.sanitizeVersion("\u{0000}\u{200B}  ") == "0.1.0")
        let overlongVersion = String(repeating: "9", count: 80)
        #expect(ZDRTelemetryScrubber.sanitizeVersion(overlongVersion).count == 48)

        // Context sanitization: sorted max 16, valid key charset & length, value scrubbing
        var hugeContext: [String: ZDRTelemetryContextValue] = [
            "": .string("empty-key"),
            String(repeating: "k", count: 49): .string("too-long-key"),
            "bad:key": .string("colon-not-allowed"),
            "bad/key": .string("slash-not-allowed"),
            "drop_nan": .double(.nan)
        ]
        for idx in 0..<20 {
            let key = String(format: "k_%02d", idx)
            hugeContext[key] = .string(String(repeating: "v", count: 200))
        }
        let cleanCtx = ZDRTelemetryScrubber.sanitizeContext(hugeContext)
        #expect(cleanCtx.count == 16)
        #expect(cleanCtx["k_00"] == .string(String(repeating: "v", count: 128)))
        #expect(cleanCtx["k_15"] != nil)
        #expect(cleanCtx["k_16"] == nil)
        #expect(cleanCtx["bad:key"] == nil)
        #expect(cleanCtx["drop_nan"] == nil)
    }

    @Test("ZDRHTTPTelemetryTransport uses hardened ephemeral TLS 1.3 session, enforces 16 KiB cap, and handles auth & errors")
    func httpTransportBehavior() async throws {
        // Default hardened session checks
        let defaultTransport = ZDRHTTPTelemetryTransport()
        #expect(defaultTransport.endpointURL.absoluteString == "https://api.zdr.sh/v1/telemetry/errors")
        #expect(defaultTransport.usesHardenedEphemeralSession)

        // Custom session tests via B19URLProtocol
        let handlerID = "telemetry-http-\(UUID().uuidString)"
        let capturedHeaders = OSAllocatedUnfairLock<[[String: String]]>(initialState: [])
        let capturedMethods = OSAllocatedUnfairLock<[String]>(initialState: [])
        let capturedPaths = OSAllocatedUnfairLock<[String]>(initialState: [])
        let mode = OSAllocatedUnfairLock<Int>(initialState: 0)

        B19URLProtocol.register(id: handlerID) { request in
            capturedMethods.withLock { $0.append(request.httpMethod ?? "") }
            capturedPaths.withLock { $0.append(request.url?.path ?? "") }
            capturedHeaders.withLock { $0.append(request.allHTTPHeaderFields ?? [:]) }
            let currentMode = mode.withLock { $0 }
            if currentMode == 0 {
                return .http(statusCode: 202, body: Data(#"{"accepted":true,"id":"evt-1"}"#.utf8))
            } else if currentMode == 1 {
                return .nonHTTP(Data())
            } else {
                return .fail(URLError(.cannotConnectToHost))
            }
        }
        defer { B19URLProtocol.unregister(id: handlerID) }

        let session = B19URLProtocol.makeSession(handlerID: handlerID)
        let transport = ZDRHTTPTelemetryTransport(
            apiOrigin: URL(string: "https://api.zdr.sh")!,
            session: session
        )

        // Empty and oversize payloads rejected locally without hitting URLSession
        #expect(await transport.send(payload: Data(), bearerToken: nil) == nil)
        #expect(await transport.send(payload: Data(repeating: 0x61, count: 16_385), bearerToken: "tok") == nil)
        #expect(capturedPaths.withLock { $0.isEmpty })

        // Authenticated request
        let payload = Data(#"{"app":"zdr-ios"}"#.utf8)
        let statusWithAuth = await transport.send(payload: payload, bearerToken: "  zdr_test_token_1234567890  ")
        #expect(statusWithAuth == 202)

        // Unauthenticated (nil and whitespace token) omits Authorization header
        let statusNoAuth = await transport.send(payload: payload, bearerToken: "   ")
        #expect(statusNoAuth == 202)

        // Non-HTTP response returns nil
        mode.withLock { $0 = 1 }
        #expect(await transport.send(payload: payload, bearerToken: nil) == nil)

        // Network failure returns nil (never throws)
        mode.withLock { $0 = 2 }
        #expect(await transport.send(payload: payload, bearerToken: nil) == nil)

        let methods = capturedMethods.withLock { $0 }
        let paths = capturedPaths.withLock { $0 }
        let headers = capturedHeaders.withLock { $0 }
        #expect(methods == ["POST", "POST", "POST", "POST"])
        #expect(paths == ["/v1/telemetry/errors", "/v1/telemetry/errors", "/v1/telemetry/errors", "/v1/telemetry/errors"])
        #expect(headers[0]["Content-Type"] == "application/json")
        #expect(headers[0]["Authorization"] == "Bearer zdr_test_token_1234567890")
        #expect(headers[1]["Authorization"] == nil)
    }

    @Test("ZDRClientTelemetryReporter enforces policy, dedup, burst window, oversize guard, tokenProvider, and resetForBurn")
    func reporterPolicyDedupBurstAndBurn() async throws {
        let clock = B19TelemetryClock()
        let transport = B19MockTelemetryTransport(statusCode: 202)
        let reporter = ZDRClientTelemetryReporter(
            transport: transport,
            versionProvider: { "0.1.0 (19)" },
            channelProvider: { .beta },
            nowProvider: { clock.now() },
            dedupWindowSeconds: 300,
            maxEventsPerMinute: 3,
            tokenProvider: { "zdr_reporter_tok_1234567890" }
        )

        #expect(reporter.isUserEnabled)
        #expect(!reporter.isRequiredByPolicy)
        #expect(reporter.isEffectivelyEnabled)

        // Disabled when user opts out and not required by policy
        reporter.isUserEnabled = false
        #expect(!reporter.isEffectivelyEnabled)
        #expect(reporter.record(category: .network, errorCode: "network.timeout", summary: "Skipped") == nil)

        // Required by policy overrides user opt-out
        reporter.isRequiredByPolicy = true
        #expect(reporter.isEffectivelyEnabled)

        let t1 = try #require(reporter.record(category: .network, errorCode: "network.timeout", summary: "First"))
        #expect(await t1.value == 202)

        // Same (category, code) within 300s is deduplicated
        clock.advance(by: 120)
        #expect(reporter.record(category: .network, errorCode: "network.timeout", summary: "Duplicate") == nil)

        // Same code in different category is allowed
        let t2 = try #require(reporter.record(category: .runtime, errorCode: "network.timeout", summary: "Other cat"))
        #expect(await t2.value == 202)

        // After >= 300s from first send, same key is allowed again
        clock.advance(by: 181)
        let t3 = try #require(reporter.record(category: .network, errorCode: "network.timeout", summary: "After dedup"))
        #expect(await t3.value == 202)

        // Burst cap: maxEventsPerMinute == 3; t3 was at t=301s, send 2 more unique keys within 60s -> 3rd succeeds, 4th blocked
        let t4 = try #require(reporter.record(category: .tool, errorCode: "tool.a", summary: "Burst 2"))
        let t5 = try #require(reporter.record(category: .tool, errorCode: "tool.b", summary: "Burst 3"))
        #expect(await t4.value == 202)
        #expect(await t5.value == 202)
        #expect(reporter.record(category: .tool, errorCode: "tool.c", summary: "Burst 4 blocked") == nil)

        // Advance >= 60s -> burst window resets
        clock.advance(by: 61)
        let t6 = try #require(reporter.record(category: .tool, errorCode: "tool.c", summary: "Allowed after 60s"))
        #expect(await t6.value == 202)

        // Verify tokenProvider and payload fields
        let firstReq = try #require(transport.requests.first)
        #expect(firstReq.bearerToken == "zdr_reporter_tok_1234567890")
        #expect(firstReq.jsonObject?["version"] as? String == "0.1.0 (19)")

        // Oversize payload guard
        reporter.maxPayloadBytes = 10
        #expect(reporter.record(category: .ui, errorCode: "ui.too_big", summary: "Big") == nil)
        reporter.maxPayloadBytes = ZDRHTTPTelemetryTransport.maxPayloadBytes

        // makeEvent direct helper
        let directEvent = reporter.makeEvent(category: .crash, errorCode: "crash.unclean", summary: "Unclean exit")
        #expect(directEvent.category == .crash)
        #expect(directEvent.errorCode == "crash.unclean")

        // resetForBurn cancels slow in-flight task AND clears dedup/burst windows
        let slowTransport = B19MockTelemetryTransport(statusCode: 202, delayNanoseconds: 5_000_000_000)
        let slowReporter = ZDRClientTelemetryReporter(
            transport: slowTransport,
            nowProvider: { clock.now() },
            dedupWindowSeconds: 300,
            maxEventsPerMinute: 1
        )
        let inFlight = try #require(slowReporter.record(category: .runtime, errorCode: "runtime.slow", summary: "Slow"))
        // Burst window is now full (1/1)
        #expect(slowReporter.record(category: .runtime, errorCode: "runtime.other", summary: "Blocked") == nil)
        slowReporter.resetForBurn()
        #expect(await inFlight.value == nil)
        // After burn reset, same error code and burst slot are immediately available again
        let postBurn = try #require(slowReporter.record(category: .runtime, errorCode: "runtime.slow", summary: "Fresh"))
        slowReporter.resetForBurn()
        _ = await postBurn.value
    }

    @Test("ZDRCrashSentinelStore persists, consumes, wipes on clean exit/burn, and handles corrupt markers")
    func crashSentinelLifecycle() throws {
        // Default directory check & nil fallback
        let defaultStore = ZDRCrashSentinelStore()
        #expect(defaultStore.markerFileURL.lastPathComponent == "session_marker.json")
        #expect(defaultStore.directoryURL.lastPathComponent == "ZDRDiagnostics")
        #expect(ZDRCrashSentinelStore.defaultDirectoryURL(baseURL: nil).lastPathComponent == "ZDRDiagnostics")

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-b19-sentinel-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ZDRCrashSentinelStore(directoryURL: tempDir)
        #expect(store.consumePreviousUncleanMarker() == nil)

        // Write active marker and verify excluded from backup + consumed once
        store.markActive(version: "0.1.0 (19)", channel: "beta", phase: "active", nowMS: 1_750_000_000_000)
        let resourceValues = try store.markerFileURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(resourceValues.isExcludedFromBackup == true)

        let consumed = try #require(store.consumePreviousUncleanMarker())
        #expect(
            consumed
                == ZDRCrashSentinelMarker(
                    version: "0.1.0 (19)",
                    channel: "beta",
                    lastPhase: "active",
                    startedAtMS: 1_750_000_000_000
                )
        )
        #expect(store.consumePreviousUncleanMarker() == nil)

        // Clean exit removes marker
        store.markActive(version: "0.1.0 (19)", channel: "beta", phase: "active")
        store.markCleanExit()
        #expect(store.consumePreviousUncleanMarker() == nil)

        // Wipe for burn removes marker
        store.markActive(version: "0.1.0 (19)", channel: "stable", phase: "streaming")
        store.wipeForBurn()
        #expect(store.consumePreviousUncleanMarker() == nil)

        // Corrupt JSON marker returns nil and deletes corrupt file
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try Data("{corrupt".utf8).write(to: store.markerFileURL)
        #expect(store.consumePreviousUncleanMarker() == nil)
        #expect(!FileManager.default.fileExists(atPath: store.markerFileURL.path))
    }

    @Test("AccountProfile and DeviceLoginPollResult decode optional beta and telemetry_required fields")
    func accountProfileAndDeviceLoginPolicyDecoding() async throws {
        // Direct ZdrAccountProfile decoding
        let fullJSON = Data(
            #"{"email":"beta@zdr.sh","slug":"beta","name":"Beta","balance_micros":1000000,"spent_micros":0,"offline_fallback":false,"beta":true,"telemetry_required":true}"#
                .utf8
        )
        let decodedFull = try JSONDecoder().decode(ZdrAccountProfile.self, from: fullJSON)
        #expect(decodedFull.isBeta == true)
        #expect(decodedFull.telemetryRequired == true)

        let minimalProfile = try JSONDecoder().decode(ZdrAccountProfile.self, from: Data("{}".utf8))
        #expect(minimalProfile.isBeta == false)
        #expect(minimalProfile.telemetryRequired == false)

        // End-to-end via ZDRCloudTransport.fetchAccount() and pollDeviceLogin() (primary + fallback)
        let handlerID = "policy-decode-\(UUID().uuidString)"
        let fallbackMode = OSAllocatedUnfairLock<Bool>(initialState: false)
        B19URLProtocol.register(id: handlerID) { request in
            let path = request.url?.path ?? ""
            if path == "/v1/me" {
                return .http(
                    statusCode: 200,
                    body: Data(
                        #"{"email":"u@zdr.sh","slug":"u","name":"User","balance_micros":5000000,"beta":true,"telemetry_required":true}"#
                            .utf8
                    )
                )
            }
            if path == "/api/cli/device/token" {
                if fallbackMode.withLock({ $0 }) {
                    return .http(statusCode: 404, body: Data())
                }
                return .http(
                    statusCode: 200,
                    body: Data(
                        #"{"api_key":"zdr_dev_key_1234567890","account_name":"Tester","base_url":"https://api.zdr.sh","beta":true,"telemetry_required":true}"#
                            .utf8
                    )
                )
            }
            if path == "/v1/cli/tokens" {
                return .http(
                    statusCode: 200,
                    body: Data(#"{"token":"zdr_fb_key_1234567890","beta":false,"telemetry_required":true}"#.utf8)
                )
            }
            return .http(statusCode: 404, body: Data())
        }
        defer { B19URLProtocol.unregister(id: handlerID) }

        let cloud = try ZDRCloudTransport(
            apiKey: "zdr_live_key_1234567890",
            session: B19URLProtocol.makeSession(handlerID: handlerID)
        )

        let profile = try await cloud.fetchAccount()
        #expect(profile.isBeta == true)
        #expect(profile.telemetryRequired == true)

        let primaryPoll = try await cloud.pollDeviceLogin(deviceCode: "dev-1")
        #expect(
            primaryPoll
                == .approved(
                    apiKey: "zdr_dev_key_1234567890",
                    accountName: "Tester",
                    baseURL: "https://api.zdr.sh",
                    isBeta: true,
                    telemetryRequired: true
                )
        )

        fallbackMode.withLock { $0 = true }
        let fallbackPoll = try await cloud.pollDeviceLogin(deviceCode: "dev-2")
        #expect(
            fallbackPoll
                == .approved(
                    apiKey: "zdr_fb_key_1234567890",
                    accountName: "zdr.sh",
                    baseURL: "https://api.zdr.sh",
                    isBeta: false,
                    telemetryRequired: true
                )
        )
    }

    @Test("HarnessCoordinator persists telemetry preference, enforces server policy, resets on burn/sign-out, and instruments all error sites")
    @MainActor
    func coordinatorPolicyPreferencesAndInstrumentation() async throws {
        let suiteName = "sh.zdr.tests.b19.telemetry.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let vaultDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-b19-vault-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: vaultDir) }

        // 1. Default HarnessCoordinator creates a real telemetryReporter backed by ZDRHTTPTelemetryTransport
        let defaultCoord = HarnessCoordinator(
            keychain: B19Keychain(),
            userDefaults: defaults,
            vaultDirectoryURL: vaultDir
        )
        #expect(defaultCoord.telemetryEnabled == true)
        #expect(defaultCoord.isTelemetryRequiredByPolicy == false)
        #expect(defaultCoord.isTelemetryEffectivelyEnabled == true)
        #expect(defaultCoord.telemetryReporter.isUserEnabled == true)

        // Toggle off and verify persistence across restart
        defaultCoord.telemetryEnabled = false
        #expect(defaults.object(forKey: "sh.zdr.telemetryEnabled") as? Bool == false)
        #expect(defaultCoord.telemetryReporter.isUserEnabled == false)
        #expect(defaultCoord.isTelemetryEffectivelyEnabled == false)

        // 2. Mocked cloud & telemetry coordinator restores persisted telemetryEnabled = false
        let handlerID = "coord-telemetry-\(UUID().uuidString)"
        B19URLProtocol.register(id: handlerID) { request in
            let path = request.url?.path ?? ""
            switch path {
            case "/api/cli/device":
                return .http(
                    statusCode: 200,
                    body: Data(
                        #"{"device_code":"dc-1","user_code":"ABCD-1234","verification_uri":"https://zdr.sh/app/device","verification_uri_complete":"https://zdr.sh/app/device?code=ABCD-1234","expires_in":300,"interval":60}"#
                            .utf8
                    )
                )
            case "/api/cli/device/token":
                return .http(
                    statusCode: 200,
                    body: Data(
                        #"{"api_key":"zdr_beta_key_1234567890","account_name":"BetaUser","base_url":"https://api.zdr.sh","beta":true,"telemetry_required":true}"#
                            .utf8
                    )
                )
            case "/v1/me":
                return .http(
                    statusCode: 200,
                    body: Data(
                        #"{"email":"beta@zdr.sh","slug":"beta","name":"BetaUser","balance_micros":2000000,"beta":true,"telemetry_required":true}"#
                            .utf8
                    )
                )
            case "/v1/usage":
                return .http(statusCode: 200, body: Data(#"{"balance_eur":"2.00"}"#.utf8))
            case "/v1/models":
                return .http(statusCode: 200, body: Data(#"{"data":[]}"#.utf8))
            case "/v1/beta":
                return .http(statusCode: 200, body: Data(#"{"enabled":false}"#.utf8))
            case "/v1/sandboxes/images":
                return .http(statusCode: 500, body: Data())
            default:
                return .http(statusCode: 200, body: Data("{}".utf8))
            }
        }
        defer { B19URLProtocol.unregister(id: handlerID) }

        let telemetryTransport = B19MockTelemetryTransport(statusCode: 202)
        let reporter = ZDRClientTelemetryReporter(
            transport: telemetryTransport,
            dedupWindowSeconds: 0,
            maxEventsPerMinute: 100
        )
        let keychain = B19Keychain()
        let cloud = try ZDRCloudTransport(session: B19URLProtocol.makeSession(handlerID: handlerID))

        let coord = HarnessCoordinator(
            keychain: keychain,
            userDefaults: defaults,
            cloudTransport: cloud,
            vaultDirectoryURL: vaultDir,
            imageGenerator: B19FailingImageGenerator(error: ZDRImageGenerationError.creationFailed),
            voiceDictationEngine: B19FailingVoiceEngine(error: ZDRVoiceDictationError.microphonePermissionDenied),
            appReleaseFetcher: B19FailingReleaseFetcher(),
            supportedVoiceLocalesProvider: { [Locale(identifier: "en_US")] },
            voiceLanguageOptionsProvider: { [] },
            telemetryReporter: reporter
        )

        #expect(coord.telemetryEnabled == false)
        #expect(coord.telemetryReporter.isUserEnabled == false)
        #expect(coord.isTelemetryEffectivelyEnabled == false)

        // Device login with telemetry_required = true forces policy ON even though user preference is false
        _ = try await coord.startCloudDeviceLogin()
        await coord.pollDeviceLoginNow()
        await coord.waitForDeviceLoginIdleForTesting()
        #expect(coord.isCloudSignedIn)
        #expect(coord.accountProfile?.isBeta == true)
        #expect(coord.accountProfile?.telemetryRequired == true)
        #expect(coord.isTelemetryRequiredByPolicy == true)
        #expect(coord.isTelemetryEffectivelyEnabled == true)
        #expect(coord.telemetryReporter.isRequiredByPolicy == true)

        // Test all handleTransportError classifications & target kinds
        coord.activeTarget = .zdrCloud
        coord.handleTransportError(ZDRTransportError.unauthorized)
        coord.activeTarget = .cloudSandbox(id: "sb-1", name: "SecretBoxName")
        coord.handleTransportError(ZDRTransportError.rateLimited(retryAfterSeconds: 12))
        coord.activeTarget = .loopback(port: 9999, token: "secret-tok")
        coord.handleTransportError(ZDRTransportError.timeout)
        coord.activeTarget = .pairedHarness(id: "h-secret")
        coord.handleTransportError(ZDRTransportError.serverError(statusCode: 503))
        coord.handleTransportError(ZDRTransportError.zdrRetentionUnverified)
        coord.handleTransportError(ZDRTransportError.zdrRouteUnavailable)
        coord.handleTransportError(ZDRTransportError.contextWindowExceeded)
        coord.handleTransportError(ZDRTransportError.protocolViolation)
        coord.handleTransportError(B19SampleError(message: "Custom failure"))

        // Skipped offline / billing errors
        coord.handleTransportError(ZDRTransportError.notConnected)
        coord.handleTransportError(ZDRTransportError.networkFailure("offline"))
        coord.handleTransportError(ZDRTransportError.insufficientBalance)

        // Cloud Sandbox operation failure
        await coord.loadCloudSandboxImages()
        #expect(coord.cloudSandboxOperationError != nil)

        // App update manifest fetch error
        await coord.checkForAppUpdates(force: true)
        #expect(coord.lastUpdateCheckError != nil)

        // Image generation failure
        coord.activeTarget = .zdrCloud
        await coord.generateImage(prompt: "Super private prompt text that must never leak", style: .illustration)
        _ = await waitForCondition { await MainActor.run { !coord.isGenerating } }

        // Voice dictation failure (non-cancelled)
        coord.toggleVoiceDictation()
        _ = await waitForCondition { await MainActor.run { !coord.isDictating && coord.dictationError != nil } }

        // Vault persistence failure via persistenceQueue (fresh coordinator with failing keychain so master key is uncached)
        let failingKeychain = B19Keychain()
        failingKeychain.setShouldFailSave(true)
        let failVaultSuite = "sh.zdr.tests.b19.vaultfail.\(UUID().uuidString)"
        let failVaultDefaults = try #require(UserDefaults(suiteName: failVaultSuite))
        defer { failVaultDefaults.removePersistentDomain(forName: failVaultSuite) }
        let failVaultDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-b19-fail-vault-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: failVaultDir) }
        let failVaultReporter = ZDRClientTelemetryReporter(
            transport: telemetryTransport,
            dedupWindowSeconds: 0,
            maxEventsPerMinute: 100
        )
        let failVaultCoord = HarnessCoordinator(
            keychain: failingKeychain,
            userDefaults: failVaultDefaults,
            cloudTransport: cloud,
            vaultDirectoryURL: failVaultDir,
            telemetryReporter: failVaultReporter
        )
        let badSession = ConversationSession(
            id: "sess-vault-fail",
            title: "Private Title",
            messages: [ChatMessage(role: .user, text: "Private body")]
        )
        await failVaultCoord.persistenceQueue.saveImmediately(
            badSession,
            generation: await failVaultCoord.persistenceQueue.currentBurnGeneration()
        )

        // HostedAgentStore wired via coordinator.hostedAgentStore()
        let wiredStore = coord.hostedAgentStore()
        wiredStore.onTelemetryError?(
            .auth,
            "auth.hosted_agent_unauthorized",
            "Hosted agent unauthorized",
            ["operation": .string("refresh")]
        )

        // Wait for all 15 expected events to land on mock telemetry transport
        let expectedCodes: Set<String> = [
            "auth.unauthorized",
            "network.rate_limited",
            "network.timeout",
            "network.server_error",
            "network.zdr_verification_failed",
            "network.context_window_exceeded",
            "network.transport_error",
            "tool.sandbox_operation_failed",
            "updater.manifest_fetch_failed",
            "tool.image_generation_failed",
            "tool.voice_dictation_error",
            "runtime.vault_save_failed",
            "auth.hosted_agent_unauthorized"
        ]
        let reachedAll = await waitForCondition {
            let codes = Set(telemetryTransport.requests.compactMap { $0.jsonObject?["error_code"] as? String })
            return expectedCodes.isSubset(of: codes)
        }
        #expect(reachedAll)

        // Privacy audit across EVERY recorded payload: zero PII/prompts/titles/names
        for req in telemetryTransport.requests {
            let text = String(data: req.payload, encoding: .utf8) ?? ""
            #expect(!text.contains("Super private prompt"))
            #expect(!text.contains("SecretBoxName"))
            #expect(!text.contains("Private Title"))
            #expect(!text.contains("Private body"))
            #expect(!text.contains("secret-tok"))
            #expect(!text.contains("h-secret"))
            #expect(!text.contains("beta@zdr.sh"))
        }

        // Verify signOutCloud resets deviceLoginTelemetryRequired & accountProfile
        await coord.signOutCloud()
        #expect(coord.isTelemetryRequiredByPolicy == false)
        #expect(coord.telemetryReporter.isRequiredByPolicy == false)
        #expect(coord.isTelemetryEffectivelyEnabled == false)

        // Verify burnAllSessions clears deviceLoginTelemetryRequired and calls telemetryReporter.resetForBurn()
        coord.telemetryEnabled = true
        await coord.burnAllSessions()
        #expect(coord.isTelemetryRequiredByPolicy == false)
    }

    @Test("ZDRLiveActivityController invokes onStartFailed when Activity start throws")
    @MainActor
    func liveActivityStartFailedCallback() async {
        let captured = OSAllocatedUnfairLock<[String]>(initialState: [])
        let controller = ZDRLiveActivityController(
            driver: B19FailingLiveActivityDriver(),
            onStartFailed: { description in
                captured.withLock { $0.append(description) }
            }
        )
        let state = ZDRAgentActivityAttributes.ContentState(
            phase: .thinking,
            targetLabel: "ZDR Cloud",
            statusVerb: "Thinking",
            startedAt: Date(),
            completedAt: nil,
            route: .session,
            activeTaskCount: 1
        )
        await controller.handleForegroundSync(activeState: state)
        let errors = captured.withLock { $0 }
        #expect(errors.count == 1)
        #expect(errors[0].contains("activity_limit_reached"))
        #expect(controller.lastStartErrorDescription?.contains("activity_limit_reached") == true)
    }

    @Test("HostedAgentStore emits telemetry errors on unauthorized, network, non-typed, approval, and turn failure events")
    @MainActor
    func hostedAgentStoreTelemetryErrors() async throws {
        struct CapturedTelemetry: Equatable {
            let category: ZDRTelemetryCategory
            let code: String
            let operation: String?
            let status: Int64?
        }

        var captured: [CapturedTelemetry] = []
        let agent = HostedAgent(
            id: "ag-1",
            name: "Worker",
            state: .ready,
            kind: "hermes"
        )
        let home = HostedAgentHome(
            agent: agent,
            product: HostedAgentProduct(feeEUR: "0.00", allowanceTokens: 1000, period: "month", model: "hermes"),
            kinds: [],
            defaultKind: "hermes"
        )

        let transport = B19MockHostedTransport(
            homeResult: .failure(
                HostedAgentError(kind: .notSignedIn, status: 401, code: "session_expired")
            )
        )
        let store = HostedAgentStore(
            transport: transport,
            notifier: NoOpHostedAgentNotifier(),
            sleep: { _ in }
        )
        store.onTelemetryError = { category, code, _, context in
            let op: String?
            if case .string(let s) = context["operation"] { op = s } else { op = nil }
            let st: Int64?
            if case .int(let n) = context["status"] { st = n } else { st = nil }
            captured.append(CapturedTelemetry(category: category, code: code, operation: op, status: st))
        }

        // 1. Unauthorized error -> .auth / "auth.hosted_agent_unauthorized"
        await store.refreshAll()
        #expect(
            captured.last
                == CapturedTelemetry(
                    category: .auth,
                    code: "auth.hosted_agent_unauthorized",
                    operation: "request",
                    status: 401
                )
        )

        // 2. Server unavailable error -> .network / "network.hosted_agent_error"
        transport.setHomeResult(
            .failure(HostedAgentError(kind: .serverUnavailable, status: 503, code: "upstream_down"))
        )
        await store.refreshAll()
        #expect(
            captured.last
                == CapturedTelemetry(
                    category: .network,
                    code: "network.hosted_agent_error",
                    operation: "request",
                    status: 503
                )
        )

        // 3. Non-HostedAgentError -> .network / "network.hosted_agent_error"
        transport.setHomeResult(.failure(B19SampleError(message: "socket reset")))
        await store.refreshAll()
        #expect(
            captured.last
                == CapturedTelemetry(
                    category: .network,
                    code: "network.hosted_agent_error",
                    operation: "request",
                    status: nil
                )
        )

        // 4. Load valid home, then fail approval resolution & turn stream failure frame
        transport.setHomeResult(.success(home))
        await store.refreshAll()

        transport.setDecideError(HostedAgentError(kind: .conflict, status: 409, code: "stale_approval"))
        await store.resolve(HostedAgentApproval(id: "ap-1", state: .pending), decision: .allow)
        #expect(
            captured.last
                == CapturedTelemetry(
                    category: .network,
                    code: "network.hosted_agent_error",
                    operation: "decide_approval",
                    status: 409
                )
        )

        transport.setTurnEvents([.failure(code: "agent_interrupted", message: "Interrupted")])
        store.draft = "Hello"
        await store.send()
        #expect(
            captured.last
                == CapturedTelemetry(
                    category: .network,
                    code: "network.hosted_agent_error",
                    operation: "turn_stream",
                    status: nil
                )
        )
    }
}
