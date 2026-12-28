import Foundation
import os
import Testing
import ZDRCrypto
@testable import ZDRProtocol

// MARK: - Account-session admin alert push registration (Build 28)

private final class Build28AdminPushURLProtocol: URLProtocol, @unchecked Sendable {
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

@Suite("Build 28 account-session admin push registration", .serialized)
struct Build28AdminPushAccountTests {
    private struct Captured: Sendable {
        let method: String
        let url: URL
        let authorization: String?
        let contentType: String?
        let body: Data?
    }

    private func makeTransport() throws -> (ZDRCloudTransport, URLSession) {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Build28AdminPushURLProtocol.self]
        let session = URLSession(configuration: config)
        let transport = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:9")!,
            apiOrigin: URL(string: "http://127.0.0.1:9")!,
            apiKey: "zdr_test_account_session_key_0123456789",
            session: session,
            allowLoopbackForTesting: true
        )
        return (transport, session)
    }

    private func respond(_ request: URLRequest, status: Int, json: String = "{}") -> (HTTPURLResponse, Data) {
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "http://127.0.0.1:9")!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (response, Data(json.utf8))
    }

    @Test("register uses the account API key Bearer token, /v1 path and documented body")
    func registerRequestShapeAndOutcomes() async throws {
        let (transport, _) = try makeTransport()
        let captured = OSAllocatedUnfairLock<Captured?>(initialState: nil)

        Build28AdminPushURLProtocol.handler = { request in
            let data = request.httpBody
            captured.withLock {
                $0 = Captured(
                    method: request.httpMethod ?? "",
                    url: request.url!,
                    authorization: request.value(forHTTPHeaderField: "Authorization"),
                    contentType: request.value(forHTTPHeaderField: "Content-Type"),
                    body: data
                )
            }
            return respond(
                request,
                status: 200,
                json: #"{"device":{"token":"abc123","environment":"production","device_name":"Test iPhone","created_at":"2026-12-28T00:00:00Z","last_seen_at":"2026-12-28T00:00:00Z"}}"#
            )
        }
        defer { Build28AdminPushURLProtocol.handler = nil }

        let outcome = try await transport.registerAdminPushDevice(
            token: "abc123",
            environment: "production",
            deviceName: "Test iPhone"
        )
        #expect(outcome == .success)

        let request = try #require(captured.withLock { $0 })
        #expect(request.method == "POST")
        #expect(request.url.path == "/v1/admin/push/devices")
        #expect(request.authorization == "Bearer zdr_test_account_session_key_0123456789")
        #expect(request.contentType == "application/json")
        let body = try #require(request.body)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["token"] as? String == "abc123")
        #expect(json["environment"] as? String == "production")
        #expect(json["device_name"] as? String == "Test iPhone")

        // Non-admin accounts get 403: surface as notAuthorized so the app can ignore it.
        Build28AdminPushURLProtocol.handler = { request in respond(request, status: 403, json: #"{"error":"admin_required"}"#) }
        #expect(try await transport.registerAdminPushDevice(token: "abc123", environment: "production", deviceName: nil) == .notAuthorized)

        // Not-yet-deployed route or method mismatch: unavailable, never a crash.
        Build28AdminPushURLProtocol.handler = { request in respond(request, status: 404, json: #"{"error":"not_found"}"#) }
        #expect(try await transport.registerAdminPushDevice(token: "abc123", environment: "sandbox", deviceName: nil) == .unavailable)
    }

    @Test("unregister and test-alert use the documented account-session routes")
    func unregisterAndTestRoutes() async throws {
        let (transport, _) = try makeTransport()
        let captured = OSAllocatedUnfairLock<[Captured]>(initialState: [])

        Build28AdminPushURLProtocol.handler = { request in
            captured.withLock {
                $0.append(
                    Captured(
                        method: request.httpMethod ?? "",
                        url: request.url!,
                        authorization: request.value(forHTTPHeaderField: "Authorization"),
                        contentType: request.value(forHTTPHeaderField: "Content-Type"),
                        body: request.httpBody
                    )
                )
            }
            if request.httpMethod == "DELETE" {
                return respond(request, status: 204, json: "")
            }
            return respond(request, status: 200, json: "{}")
        }
        defer { Build28AdminPushURLProtocol.handler = nil }

        #expect(try await transport.unregisterAdminPushDevice(token: "abc123") == .success)
        #expect(try await transport.sendAdminPushTest() == .success)

        let requests = captured.withLock { $0 }
        #expect(requests.count == 2)
        #expect(requests[0].method == "DELETE")
        #expect(requests[0].url.path == "/v1/admin/push/devices/abc123")
        #expect(requests[0].authorization == "Bearer zdr_test_account_session_key_0123456789")
        #expect(requests[1].method == "POST")
        #expect(requests[1].url.path == "/v1/admin/push/test")
        #expect(requests[1].authorization == "Bearer zdr_test_account_session_key_0123456789")
    }

    @Test("missing account key stays unauthorized and never hits the network")
    func missingKeyIsUnauthorized() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Build28AdminPushURLProtocol.self]
        let session = URLSession(configuration: config)
        let transport = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:9")!,
            apiOrigin: URL(string: "http://127.0.0.1:9")!,
            apiKey: nil,
            session: session,
            allowLoopbackForTesting: true
        )
        Build28AdminPushURLProtocol.handler = { request in
            Issue.record("Unexpected network request without an account API key")
            return (HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data())
        }
        defer { Build28AdminPushURLProtocol.handler = nil }

        await #expect(throws: ZDRTransportError.self) {
            _ = try await transport.registerAdminPushDevice(token: "abc123", environment: "production", deviceName: nil)
        }
        await #expect(throws: ZDRTransportError.self) {
            _ = try await transport.unregisterAdminPushDevice(token: "abc123")
        }
    }
}
