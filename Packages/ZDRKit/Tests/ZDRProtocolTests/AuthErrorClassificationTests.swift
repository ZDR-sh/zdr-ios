import Foundation
import Testing
@testable import ZDRProtocol
import ZDRCrypto

// MARK: - Test Doubles

private final class AuthModeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Int

    init(_ value: Int = 0) {
        self.storage = value
    }

    func set(_ value: Int) {
        lock.withLock { storage = value }
    }

    var value: Int {
        lock.withLock { storage }
    }
}

private final class AuthMockRegistry: @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    private let lock = NSLock()
    private var handlers: [String: Handler] = [:]

    func register(host: String, handler: @escaping Handler) {
        lock.withLock { handlers[host] = handler }
    }

    func unregister(host: String) {
        _ = lock.withLock { handlers.removeValue(forKey: host) }
    }

    func handler(for host: String) -> Handler? {
        lock.withLock { handlers[host] }
    }
}

private final class AuthMockURLProtocol: URLProtocol, @unchecked Sendable {
    private static let registry = AuthMockRegistry()

    static func register(host: String, handler: @escaping AuthMockRegistry.Handler) {
        registry.register(host: host, handler: handler)
    }

    static func unregister(host: String) {
        registry.unregister(host: host)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return registry.handler(for: host) != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let host = request.url?.host,
              let handler = Self.registry.handler(for: host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty {
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func authResponse(
    _ url: URL,
    status: Int,
    body: String = "",
    headers: [String: String] = ["Content-Type": "application/json"]
) -> (HTTPURLResponse, Data) {
    let response = HTTPURLResponse(
        url: url,
        statusCode: status,
        httpVersion: "HTTP/1.1",
        headerFields: headers
    )!
    return (response, Data(body.utf8))
}

private let authSuspendedBody = #"{"error":{"code":"account_suspended","message":"This account is suspended."}}"#
private let authIPBlockedBody = #"{"error":{"code":"forbidden","message":"API key is not allowed from this IP address."}}"#
private let authInvalidKeyBody = #"{"error":{"code":"invalid_api_key","message":"Invalid API key."}}"#

private func authHTTPResponse(status: Int, headers: [String: String] = [:]) -> HTTPURLResponse {
    HTTPURLResponse(
        url: URL(string: "https://api.zdr.sh/v1/me")!,
        statusCode: status,
        httpVersion: "HTTP/1.1",
        headerFields: headers
    )!
}

// MARK: - Tests

@Suite("Truthful 401 vs 403 Auth Classification")
struct AuthErrorClassificationTests {
    @Test("403 keeps the server code and message; only 401 or explicit invalid-key codes are credentials")
    func serverErrorEnvelopeClassification() throws {
        func parse(_ status: Int, _ body: String) -> ZDRTransportError {
            ZDRCloudTransport.parseServerError(
                statusCode: status,
                data: Data(body.utf8),
                headers: authHTTPResponse(status: status)
            )
        }

        // The gateway's real error shape is nested under "error".
        #expect(parse(403, authSuspendedBody) == .commandRejected(
            code: "account_suspended",
            message: "This account is suspended."
        ))
        #expect(parse(403, authIPBlockedBody) == .commandRejected(
            code: "forbidden",
            message: "API key is not allowed from this IP address."
        ))
        #expect(parse(403, authSuspendedBody).localizedDescription == "This account is suspended.")
        #expect(!parse(403, authSuspendedBody).localizedDescription.lowercased().contains("key is invalid"))

        // Legacy flat envelopes remain supported.
        #expect(parse(403, #"{"error":"The workspace is suspended.","code":"workspace_suspended"}"#)
            == .commandRejected(code: "workspace_suspended", message: "The workspace is suspended."))
        #expect(parse(403, #"{"error":{"code":"forbidden","message":"Member is suspended."}}"#)
            == .commandRejected(code: "forbidden", message: "Member is suspended."))

        // Explicit invalid-key codes are credential failures even with 403.
        #expect(parse(403, authInvalidKeyBody) == .unauthorized)
        #expect(parse(403, #"{"error":"invalid_key"}"#) == .unauthorized)
        #expect(parse(403, #"{"error":{"code":"invalid_key"}}"#) == .unauthorized)

        // HTTP 401 remains the credential-failure signal.
        #expect(parse(401, authSuspendedBody) == .unauthorized)
        #expect(parse(401, "") == .unauthorized)

        // A bare 403 stays serverError so endpoint-specific fallbacks still work.
        #expect(parse(403, "") == .serverError(statusCode: 403))
        #expect(parse(403, "{}") == .serverError(statusCode: 403))
        #expect(parse(403, #"{"error":"forbidden"}"#)
            == .commandRejected(code: "http_403", message: "forbidden"))

        // Known codes without a server message fall back to calm copy.
        #expect(parse(403, #"{"error":{"code":"ip_not_allowed"}}"#)
            == .commandRejected(
                code: "ip_not_allowed",
                message: "This API key is not allowed from this IP address."
            ))
        #expect(parse(403, #"{"error":{"code":"account_suspended"}}"#)
            == .commandRejected(code: "account_suspended", message: "This account is suspended."))

        // Server messages are scrubbed before reaching the UI.
        let scrubbed = parse(403, #"{"error":{"code":"account_suspended","message":"Blocked sk-123456789012345678901234"}}"#)
        guard case .commandRejected(_, let message) = scrubbed else {
            Issue.record("Expected commandRejected")
            return
        }
        #expect(message.contains("[REDACTED:"))
        #expect(!message.contains("123456789012345678901234"))

        // 429 keeps its retry-after behavior.
        #expect(parse(429, "") == .rateLimited(retryAfterSeconds: 5))
    }

    @Test("Chat 401/403 classification does not turn a 403 refusal into an invalid key")
    func chatErrorClassification() throws {
        func classify(_ status: Int, _ body: String) -> (error: ZDRTransportError, retryable: Bool, retryAfterSeconds: Int?) {
            ZDRCloudTransport.classifyChatError(
                statusCode: status,
                body: body,
                retryAfterHeader: nil,
                explicitlyNoRetry: false
            )
        }

        let suspended = classify(403, authSuspendedBody)
        #expect(suspended.error == .commandRejected(
            code: "account_suspended",
            message: "This account is suspended."
        ))
        #expect(!suspended.retryable)

        let ipBlocked = classify(403, authIPBlockedBody)
        #expect(ipBlocked.error == .commandRejected(
            code: "forbidden",
            message: "API key is not allowed from this IP address."
        ))
        #expect(!ipBlocked.retryable)

        let invalidKey = classify(403, authInvalidKeyBody)
        #expect(invalidKey.error == .unauthorized)
        #expect(!invalidKey.retryable)

        let bare = classify(403, "")
        #expect(bare.error == .serverError(statusCode: 403))
        #expect(!bare.retryable)

        #expect(classify(401, authSuspendedBody).error == .unauthorized)
        // 5xx keep transient retryability untouched by this change.
        let upstream = classify(502, #"{"error":{"code":"bad_gateway","message":"Try later."}}"#)
        #expect(upstream.error == .serverError(statusCode: 502))
        #expect(upstream.retryable)
    }

    @Test("verifyAPIKey distinguishes 401, 403 suspension, IP refusal, and bare 403")
    @MainActor
    func verifyAPIKeyTruthfulClassification() async throws {
        let hostID = "auth-verify-\(UUID().uuidString.lowercased()).test"
        let mode = AuthModeBox(0)
        AuthMockURLProtocol.register(host: hostID) { request in
            let url = request.url!
            if url.path.contains("/v1/models") {
                switch mode.value {
                case 0:
                    return authResponse(url, status: 403, body: authSuspendedBody)
                case 1:
                    return authResponse(url, status: 401, body: #"{"error":"invalid API key"}"#)
                case 2:
                    return authResponse(url, status: 403, body: authIPBlockedBody)
                default:
                    return authResponse(url, status: 403)
                }
            }
            return authResponse(url, status: 200, body: #"{"data":[]}"#)
        }
        defer { AuthMockURLProtocol.unregister(host: hostID) }

        let session = ZDRURLSessionFactory.makeEphemeralTLS13Session(
            protocolClasses: [AuthMockURLProtocol.self]
        )
        let origin = URL(string: "https://\(hostID)")!
        let transport = try ZDRCloudTransport(appOrigin: origin, apiOrigin: origin, session: session)
        let suiteName = "sh.zdr.tests.auth.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            cloudTransport: transport
        )

        // 403 account_suspended: preserve the real reason, do not sign in.
        do {
            try await coord.signInWithAPIKey("zdr_test_account_key_1234567890")
            Issue.record("Expected suspended sign-in to fail")
        } catch let error as ZDRTransportError {
            #expect(error == .commandRejected(code: "account_suspended", message: "This account is suspended."))
        }
        #expect(coord.cloudAuthState == .signedOut)
        #expect(coord.cloudAuthError == "This account is suspended.")
        #expect(coord.cloudAuthError?.lowercased().contains("key is invalid") != true)

        // 401: this is the one that may say the key is invalid.
        mode.set(1)
        do {
            try await coord.signInWithAPIKey("zdr_test_account_key_1234567890")
            Issue.record("Expected 401 sign-in to fail")
        } catch let error as ZDRTransportError {
            #expect(error == .unauthorized)
        }
        #expect(coord.cloudAuthState == .signedOut)
        #expect(coord.cloudAuthError == ZDRTransportError.unauthorized.localizedDescription)

        // 403 IP refusal: keep the exact server reason.
        mode.set(2)
        do {
            try await coord.signInWithAPIKey("zdr_test_account_key_1234567890")
            Issue.record("Expected IP refusal to fail")
        } catch let error as ZDRTransportError {
            #expect(error == .commandRejected(
                code: "forbidden",
                message: "API key is not allowed from this IP address."
            ))
        }
        #expect(coord.cloudAuthError == "API key is not allowed from this IP address.")

        // Bare 403: permission refusal, still not an invalid-key message.
        mode.set(3)
        do {
            try await coord.signInWithAPIKey("zdr_test_account_key_1234567890")
            Issue.record("Expected bare 403 to fail")
        } catch let error as ZDRTransportError {
            if case .commandRejected(let code, _) = error {
                #expect(code == "forbidden")
            } else {
                Issue.record("Expected commandRejected, got \(error)")
            }
        }
        #expect(coord.cloudAuthError?.contains("doesn't have permission") == true)
        #expect(coord.cloudAuthError?.lowercased().contains("key is invalid") != true)
        #expect(coord.cloudAuthState == .signedOut)
    }

    @Test("A 403 account probe does not sign out or claim the key is invalid")
    @MainActor
    func accountProbe403DoesNotSignOut() async throws {
        let hostID = "auth-account-\(UUID().uuidString.lowercased()).test"
        let mode = AuthModeBox(0)
        AuthMockURLProtocol.register(host: hostID) { request in
            let url = request.url!
            let path = url.path
            if mode.value == 0 {
                if path.contains("/v1/models") {
                    return authResponse(url, status: 200, body: #"{"data":[]}"#)
                }
                if path.contains("/v1/me") {
                    return authResponse(url, status: 200, body: #"{"email":"test@zdr.sh","name":"Test"}"#)
                }
                return authResponse(url, status: 200, body: #"{"data":[]}"#)
            }
            // Suspended account: every authenticated probe gets the nested 403.
            if path.contains("/v1/models") || path.contains("/v1/me")
                || path.contains("/v1/usage") || path.contains("/v1/beta") {
                return authResponse(url, status: 403, body: authSuspendedBody)
            }
            return authResponse(url, status: 200, body: #"{"data":[]}"#)
        }
        defer { AuthMockURLProtocol.unregister(host: hostID) }

        let session = ZDRURLSessionFactory.makeEphemeralTLS13Session(
            protocolClasses: [AuthMockURLProtocol.self]
        )
        let origin = URL(string: "https://\(hostID)")!
        let transport = try ZDRCloudTransport(appOrigin: origin, apiOrigin: origin, session: session)
        let suiteName = "sh.zdr.tests.auth.account.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            cloudTransport: transport
        )

        try await coord.signInWithAPIKey("zdr_test_account_key_1234567890")
        #expect(coord.isCloudSignedIn)

        mode.set(1)
        do {
            _ = try await transport.fetchAccount()
            Issue.record("Expected 403 account probe")
        } catch let error as ZDRTransportError {
            #expect(error == .commandRejected(
                code: "account_suspended",
                message: "This account is suspended."
            ))
            #expect(error.localizedDescription == "This account is suspended.")
        }

        await coord.refreshAccountAndUsage()
        #expect(coord.isCloudSignedIn, "a 403 suspension is not an expired credential")
        #expect(coord.bannerError?.kind != .unauthorized)
        #expect(coord.cloudAuthError?.lowercased().contains("key is invalid") != true)
    }

    @Test("Policy refusals show the server's reason without offering a doomed retry")
    @MainActor
    func permissionRefusalBanner() throws {
        let suiteName = "sh.zdr.tests.auth.banner.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let coord = HarnessCoordinator(keychain: InMemoryKeychainStorage(), userDefaults: defaults)
        coord.activeTarget = .zdrCloud
        coord.messages = [ChatMessage(role: .user, text: "Hello")]

        coord.handleTransportError(
            ZDRTransportError.commandRejected(
                code: "account_suspended",
                message: "This account is suspended."
            ),
            failedTurn: true
        )
        let suspended = try #require(coord.bannerError)
        #expect(suspended.kind == .general)
        #expect(suspended.message == "This account is suspended.")
        #expect(suspended.recovery == .none)
        #expect(suspended.retryable, "keeps the Dismiss affordance")

        coord.handleTransportError(
            ZDRTransportError.commandRejected(
                code: "ip_not_allowed",
                message: "This API key is not allowed from this IP address."
            ),
            failedTurn: true
        )
        let ipRefused = try #require(coord.bannerError)
        #expect(ipRefused.message == "This API key is not allowed from this IP address.")
        #expect(ipRefused.recovery == .none)

        // An actual invalid-key result stays the dedicated sign-in banner.
        coord.handleTransportError(ZDRTransportError.unauthorized, failedTurn: true)
        let unauthorized = try #require(coord.bannerError)
        #expect(unauthorized.kind == .unauthorized)
        #expect(unauthorized.recovery == .none)
    }

    @Test("Device login polling keeps real 403 reasons and still recognizes a user denial")
    @MainActor
    func deviceLogin403Classification() async throws {
        let hostID = "auth-login-\(UUID().uuidString.lowercased()).test"
        let mode = AuthModeBox(0)
        AuthMockURLProtocol.register(host: hostID) { request in
            let url = request.url!
            if url.path.hasSuffix("/api/cli/device") {
                return authResponse(url, status: 403, body: authSuspendedBody)
            }
            if url.path.hasSuffix("/api/cli/device/token") {
                switch mode.value {
                case 0:
                    return authResponse(url, status: 403, body: authSuspendedBody)
                case 1:
                    return authResponse(url, status: 403, body: authIPBlockedBody)
                case 2:
                    return authResponse(url, status: 403, body: #"{"error":"access_denied"}"#)
                case 3:
                    return authResponse(url, status: 403, body: #"{"status":"denied"}"#)
                case 4:
                    return authResponse(url, status: 403, body: #"{"error":{"code":"access_denied"}}"#)
                default:
                    return authResponse(url, status: 403)
                }
            }
            return authResponse(url, status: 200, body: "{}")
        }
        defer { AuthMockURLProtocol.unregister(host: hostID) }

        let session = ZDRURLSessionFactory.makeEphemeralTLS13Session(
            protocolClasses: [AuthMockURLProtocol.self]
        )
        let origin = URL(string: "https://\(hostID)")!
        let transport = try ZDRCloudTransport(
            appOrigin: origin,
            apiOrigin: origin,
            session: session
        )

        // Starting a login with a suspended account preserves the reason.
        do {
            _ = try await transport.startDeviceLogin()
            Issue.record("Expected suspended device login")
        } catch let error as ZDRTransportError {
            #expect(error == .commandRejected(
                code: "account_suspended",
                message: "This account is suspended."
            ))
        }

        // 403 suspension / IP refusal are not a canceled browser sign-in.
        mode.set(0)
        do {
            _ = try await transport.pollDeviceLogin(deviceCode: "device-code")
            Issue.record("Expected suspended poll")
        } catch let error as ZDRTransportError {
            #expect(error == .commandRejected(
                code: "account_suspended",
                message: "This account is suspended."
            ))
        }
        mode.set(1)
        do {
            _ = try await transport.pollDeviceLogin(deviceCode: "device-code")
            Issue.record("Expected IP refusal poll")
        } catch let error as ZDRTransportError {
            #expect(error == .commandRejected(
                code: "forbidden",
                message: "API key is not allowed from this IP address."
            ))
        }

        // Explicit denial codes and bare 403 still mean the user declined.
        mode.set(2)
        #expect(try await transport.pollDeviceLogin(deviceCode: "device-code") == .denied)
        mode.set(3)
        #expect(try await transport.pollDeviceLogin(deviceCode: "device-code") == .denied)
        mode.set(4)
        #expect(try await transport.pollDeviceLogin(deviceCode: "device-code") == .denied)
        mode.set(5)
        #expect(try await transport.pollDeviceLogin(deviceCode: "device-code") == .denied)
    }
}
