import Foundation
import Testing
@testable import ZDRProtocol
import ZDRCrypto

// MARK: - Test Doubles

private final class UXFlagBox: @unchecked Sendable {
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

private final class UXCloudRegistry: @unchecked Sendable {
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

private final class UXCloudURLProtocol: URLProtocol, @unchecked Sendable {
    private static let registry = UXCloudRegistry()

    static func register(host: String, handler: @escaping UXCloudRegistry.Handler) {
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

private func uxOKResponse(url: URL, contentType: String = "application/json") -> HTTPURLResponse {
    HTTPURLResponse(
        url: url,
        statusCode: 200,
        httpVersion: "HTTP/1.1",
        headerFields: [
            "Content-Type": contentType,
            "X-Token-Retention": "zero",
            "X-ZDR-Provider": "zdr-test"
        ]
    )!
}

private func uxSSEData(replyText: String) -> Data {
    let escaped = replyText
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
    let sse = """
    data: {"id":"chatcmpl-ux","choices":[{"index":0,"delta":{"content":"\(escaped)"},"finish_reason":null}]}

    data: {"id":"chatcmpl-ux","choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}

    data: [DONE]

    """
    return Data(sse.utf8)
}

/// Minimal pairing-harness transport for draft-recovery tests.
private final class UXHarnessTransport: HarnessTransport, @unchecked Sendable {
    let mode: HarnessTransportMode = .remoteLAN(harnessID: "hns-ux", endpoint: "192.168.1.20:4195")
    let stateStream: AsyncStream<TransportConnectionState>
    let eventStream: AsyncThrowingStream<ServerEvent, Error>
    private let stateContinuation: AsyncStream<TransportConnectionState>.Continuation
    private let eventContinuation: AsyncThrowingStream<ServerEvent, Error>.Continuation
    private let lock = NSLock()
    private var failCreateSession = false

    init() {
        let (states, stateContinuation) = AsyncStream<TransportConnectionState>.makeStream()
        let (events, eventContinuation) = AsyncThrowingStream<ServerEvent, Error>.makeStream()
        self.stateStream = states
        self.eventStream = events
        self.stateContinuation = stateContinuation
        self.eventContinuation = eventContinuation
    }

    var shouldFailCreateSession: Bool {
        get { lock.withLock { failCreateSession } }
        set { lock.withLock { failCreateSession = newValue } }
    }

    func connect() async throws {
        stateContinuation.yield(.connected(serverVersion: "0.13.0", zdrEnforced: true))
    }

    func disconnect() async {
        stateContinuation.yield(.disconnected)
        stateContinuation.finish()
        eventContinuation.finish()
    }

    func send(_ command: ClientCommand, requestID: String) async throws -> ServerEvent {
        switch command {
        case .createSession:
            if shouldFailCreateSession {
                throw ZDRTransportError.notConnected
            }
            return .sessionCreated(header: SessionHeader(id: "session-ux-1", createdAt: 1_000, cwd: "/repo"))
        case .submitPrompt(let sessionID, _, _, _):
            return .durableEvent(
                sessionID: sessionID,
                event: SessionEvent(seq: 1, timeMs: 1_000, data: .turnEnd(turnID: "turn-ux-1", reason: .completed))
            )
        default:
            return .workbenchState(snapshot: WorkbenchState())
        }
    }

    func emitState(_ state: TransportConnectionState) {
        stateContinuation.yield(state)
    }
}

@MainActor
private func waitForHarnessConnectionState(
    _ coordinator: HarnessCoordinator,
    to expected: TransportConnectionState,
    timeoutSeconds: TimeInterval = 3.0
) async {
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    while coordinator.connectionState != expected && Date() < deadline {
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
}

// MARK: - Tests

@Suite("Chat Recovery and Cloud Sandbox Refresh")
struct ChatRecoveryAndSandboxRefreshTests {
    @Test("Chat failures map to calm retryable banners without raw status codes")
    @MainActor
    func chatFailuresMapToCalmRetryableBanners() throws {
        let suiteName = "sh.zdr.tests.iosux.map.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let coord = HarnessCoordinator(keychain: InMemoryKeychainStorage(), userDefaults: defaults)
        coord.activeTarget = .zdrCloud
        coord.messages = [
            ChatMessage(role: .user, text: "Summarize the release notes"),
            ChatMessage(role: .assistant, text: "Draft summary")
        ]

        for code in [502, 503, 504] {
            coord.handleTransportError(ZDRTransportError.serverError(statusCode: code), failedTurn: true)
            let banner = try #require(coord.bannerError)
            #expect(banner.kind == .general)
            #expect(banner.retryable)
            #expect(banner.recovery == .retryLastTurn)
            #expect(banner.message.contains("temporarily unavailable"))
            #expect(banner.message.contains("still here"))
            #expect(!banner.message.contains(String(code)))
        }

        coord.handleTransportError(ZDRTransportError.serverError(statusCode: 500), failedTurn: true)
        let serverBanner = try #require(coord.bannerError)
        #expect(serverBanner.kind == .general)
        #expect(serverBanner.recovery == .retryLastTurn)
        #expect(serverBanner.message.contains("couldn't finish"))
        #expect(!serverBanner.message.contains("500"))

        coord.handleTransportError(ZDRTransportError.serverError(statusCode: 400), failedTurn: true)
        let badRequest = try #require(coord.bannerError)
        #expect(badRequest.kind == .general)
        #expect(!badRequest.retryable)
        #expect(badRequest.recovery == .none)

        // A background refresh failure must not offer to replay an unrelated turn.
        coord.handleTransportError(ZDRTransportError.serverError(statusCode: 503), failedTurn: false)
        let background = try #require(coord.bannerError)
        #expect(background.kind == .general)
        #expect(background.retryable)
        #expect(background.recovery == .none)
    }

    @Test("Timeout, network, rate-limit, and fail-closed errors offer the right recovery")
    @MainActor
    func transportRecoveryMapping() throws {
        let suiteName = "sh.zdr.tests.iosux.recovery.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let coord = HarnessCoordinator(keychain: InMemoryKeychainStorage(), userDefaults: defaults)
        coord.activeTarget = .zdrCloud
        coord.messages = [ChatMessage(role: .user, text: "Still there?")]

        coord.handleTransportError(ZDRTransportError.timeout, failedTurn: true)
        let timeout = try #require(coord.bannerError)
        #expect(timeout.kind == .offline)
        #expect(timeout.recovery == .retryLastTurn)
        #expect(timeout.message.contains("timed out"))
        #expect(timeout.message.contains("still here"))

        coord.handleTransportError(ZDRTransportError.networkFailure("connection reset"), failedTurn: true)
        let network = try #require(coord.bannerError)
        #expect(network.kind == .offline)
        #expect(network.recovery == .retryLastTurn)
        #expect(network.message.contains("Couldn't reach ZDR.sh"))

        coord.handleTransportError(ZDRTransportError.rateLimited(retryAfterSeconds: 4), failedTurn: true)
        let rate = try #require(coord.bannerError)
        #expect(rate.kind == .rateLimited)
        #expect(rate.recovery == .retryLastTurn)
        #expect(rate.message.contains("4 seconds"))

        coord.handleTransportError(ZDRTransportError.zdrRouteUnavailable, failedTurn: true)
        let blocked = try #require(coord.bannerError)
        #expect(blocked.kind == .zdrBlocked)
        #expect(blocked.recovery == .retryLastTurn)
        #expect(blocked.retryable)

        // Harness turns reconnect first, then replay only after the explicit tap.
        coord.activeTarget = .pairedHarness(id: "hns-ux")
        coord.handleTransportError(ZDRTransportError.timeout, failedTurn: true)
        let harnessTurn = try #require(coord.bannerError)
        #expect(harnessTurn.kind == .offline)
        #expect(harnessTurn.recovery == .reconnectAndRetryLastTurn)
        #expect(harnessTurn.message.contains("offline"))

        coord.handleTransportError(ZDRTransportError.timeout, failedTurn: false)
        let harnessBackground = try #require(coord.bannerError)
        #expect(harnessBackground.kind == .offline)
        #expect(harnessBackground.recovery == .retryConnection)
    }

    @Test("Fail-closed ZDR policy errors are never automatically retryable")
    func failClosedPolicyErrorsStayManual() throws {
        let closed = ZDRCloudTransport.classifyChatError(
            statusCode: 503,
            body: "{\"error\":{\"code\":\"zdr_unavailable\",\"message\":\"No ZDR route\"}}",
            retryAfterHeader: "1",
            explicitlyNoRetry: false
        )
        #expect(closed.error == .zdrRouteUnavailable)
        #expect(closed.retryable == false)

        let upstream = ZDRCloudTransport.classifyChatError(
            statusCode: 503,
            body: "upstream busy",
            retryAfterHeader: nil,
            explicitlyNoRetry: false
        )
        #expect(upstream.error == .serverError(statusCode: 503))
        #expect(upstream.retryable == true)

        let clamped = ZDRCloudTransport.classifyChatError(
            statusCode: 502,
            body: "",
            retryAfterHeader: "120",
            explicitlyNoRetry: false
        )
        #expect(clamped.retryAfterSeconds == 5)

        let noRetry = ZDRCloudTransport.classifyChatError(
            statusCode: 504,
            body: "",
            retryAfterHeader: nil,
            explicitlyNoRetry: true
        )
        #expect(noRetry.error == .serverError(statusCode: 504))
        #expect(noRetry.retryable == false)
    }

    @Test("Harness offline preflight and failed session creation keep the draft, attachments, and photos")
    @MainActor
    func harnessDraftPreservation() async throws {
        let suiteName = "sh.zdr.tests.iosux.draft.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let coord = HarnessCoordinator(keychain: InMemoryKeychainStorage(), userDefaults: defaults)
        let transport = UXHarnessTransport()
        coord.activeTarget = .pairedHarness(id: "hns-ux")
        try await coord.attachAndConnect(
            transport: transport,
            pairedHarnessID: "hns-ux",
            hydrateStateOnConnect: false
        )

        let photo = AttachedPhotoItem(filename: "shot.jpg", jpegData: Data([0xFF, 0xD8, 0xFF, 0xE0]))
        coord.composerDraft = "Keep this prompt"
        coord.addAttachment(name: "Spec.md", textContent: "Spec content")
        coord.pendingPhotos = [photo]

        // Offline/reconnecting preflight: composer state is untouched and no
        // doomed user bubble is appended.
        transport.emitState(.reconnecting(attempt: 2))
        await waitForHarnessConnectionState(coord, to: .reconnecting(attempt: 2))
        #expect(coord.connectionState == .reconnecting(attempt: 2))
        await coord.sendDraft()
        #expect(coord.messages.isEmpty)
        #expect(coord.composerDraft == "Keep this prompt")
        #expect(coord.pendingAttachments == ["Spec.md"])
        #expect(coord.pendingAttachmentContents["Spec.md"] == "Spec content")
        #expect(coord.pendingPhotos.count == 1)
        let offlineBanner = try #require(coord.bannerError)
        #expect(offlineBanner.kind == .offline)
        #expect(offlineBanner.recovery == .retryConnection)

        // Reconnect clears the banner; a failed createSession after the draft was
        // consumed restores everything instead of dropping the prompt.
        transport.emitState(.connected(serverVersion: "0.13.0", zdrEnforced: true))
        await waitForHarnessConnectionState(coord, to: .connected(serverVersion: "0.13.0", zdrEnforced: true))
        let bannerDeadline = Date().addingTimeInterval(3.0)
        while coord.bannerError != nil && Date() < bannerDeadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coord.isHarnessConnected)
        #expect(coord.bannerError == nil)

        transport.shouldFailCreateSession = true
        await coord.sendDraft()
        #expect(coord.messages.isEmpty)
        #expect(coord.composerDraft == "Keep this prompt")
        #expect(coord.pendingAttachments == ["Spec.md"])
        #expect(coord.pendingAttachmentContents["Spec.md"] == "Spec content")
        #expect(coord.pendingPhotos.count == 1)
        let failedBanner = try #require(coord.bannerError)
        #expect(failedBanner.kind == .offline)
        #expect(failedBanner.recovery == .retryConnection)

        transport.shouldFailCreateSession = false
        await coord.sendDraft()
        #expect(coord.composerDraft.isEmpty)
        #expect(coord.messages.contains(where: { $0.role == .user && $0.text == "Keep this prompt" }))
    }

    @Test("Cloud sandbox list refresh preserves the cache and surfaces retryable failure copy")
    @MainActor
    func cloudSandboxListRefreshFailure() async throws {
        let hostID = "ios-ux-\(UUID().uuidString.lowercased()).test"
        let failMode = UXFlagBox(0)
        UXCloudURLProtocol.register(host: hostID) { request in
            let url = request.url!
            if url.path.contains("/v1/me") {
                return (uxOKResponse(url: url), Data("{\"email\":\"test@zdr.sh\",\"name\":\"Test\"}".utf8))
            }
            if url.path.contains("/v1/beta") {
                return (uxOKResponse(url: url), Data("{\"enabled\":true,\"member\":true,\"product\":true}".utf8))
            }
            if url.path.contains("/v1/boxes") {
                if failMode.value == 1 {
                    let response = HTTPURLResponse(
                        url: url,
                        statusCode: 503,
                        httpVersion: "HTTP/1.1",
                        headerFields: ["Content-Type": "application/json"]
                    )!
                    return (response, Data("{\"error\":\"overloaded\"}".utf8))
                }
                return (uxOKResponse(url: url), Data("[{\"id\":\"box-1\",\"name\":\"Dev box\",\"state\":\"running\"}]".utf8))
            }
            return (uxOKResponse(url: url), Data("{\"data\":[]}".utf8))
        }
        defer { UXCloudURLProtocol.unregister(host: hostID) }

        let session = ZDRURLSessionFactory.makeEphemeralTLS13Session(
            protocolClasses: [UXCloudURLProtocol.self]
        )
        let origin = URL(string: "https://\(hostID)")!
        let cloud = try ZDRCloudTransport(appOrigin: origin, apiOrigin: origin, session: session)
        let suiteName = "sh.zdr.tests.iosux.sandbox.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            cloudTransport: cloud
        )
        try await coord.signInWithAPIKey("zdr_test_session_key_1234567890")

        await coord.refreshCloudSandboxes()
        #expect(coord.cloudSandboxes.map(\.id) == ["box-1"])
        #expect(coord.cloudSandboxListError == nil)
        #expect(coord.hasLoadedCloudSandboxes)

        failMode.set(1)
        await coord.refreshCloudSandboxes()
        #expect(coord.cloudSandboxes.map(\.id) == ["box-1"], "last good list must stay visible")
        let listError = try #require(coord.cloudSandboxListError)
        #expect(listError.contains("temporarily unavailable"))
        #expect(!listError.contains("503"))
        #expect(coord.hasLoadedCloudSandboxes)
        #expect(coord.bannerError == nil, "sandbox list failures stay inside the sandbox section")

        failMode.set(0)
        await coord.refreshCloudSandboxes()
        #expect(coord.cloudSandboxListError == nil)
        #expect(coord.cloudSandboxes.map(\.id) == ["box-1"])

        coord.cloudAuthState = .signedOut
        await coord.refreshCloudSandboxes()
        #expect(coord.cloudSandboxListError == nil)
        #expect(!coord.hasLoadedCloudSandboxes)
        #expect(coord.cloudSandboxes.isEmpty)

        #expect(HarnessCoordinator.cloudSandboxListErrorMessage(for: ZDRTransportError.networkFailure("x"))
            .contains("Check your connection"))
        #expect(HarnessCoordinator.cloudSandboxListErrorMessage(for: ZDRTransportError.unauthorized)
            .contains("Sign in again"))
        #expect(HarnessCoordinator.cloudSandboxListErrorMessage(
            for: ZDRTransportError.commandRejected(code: "http_503", message: "overloaded")
        ).contains("temporarily unavailable"))
        #expect(HarnessCoordinator.cloudSandboxListErrorMessage(
            for: ZDRTransportError.rateLimited(retryAfterSeconds: 3)
        ).contains("3 seconds"))
    }

    @Test("Cloud chat 502 collapses after bounded retries, keeps the user turn, and retries without duplication")
    @MainActor
    func cloud502RecoversThroughManualRetry() async throws {
        let hostID = "ios-ux-chat-\(UUID().uuidString.lowercased()).test"
        let calls = UXFlagBox(0)
        UXCloudURLProtocol.register(host: hostID) { request in
            let url = request.url!
            if url.path.contains("/v1/chat/completions") {
                let call = calls.value + 1
                calls.set(call)
                if call <= 4 {
                    let response = HTTPURLResponse(
                        url: url,
                        statusCode: 502,
                        httpVersion: "HTTP/1.1",
                        headerFields: ["Content-Type": "application/json"]
                    )!
                    return (response, Data("{\"error\":\"bad gateway\"}".utf8))
                }
                return (uxOKResponse(url: url, contentType: "text/event-stream"), uxSSEData(replyText: "Recovered after the outage"))
            }
            if url.path.contains("/v1/me") {
                return (uxOKResponse(url: url), Data("{\"email\":\"test@zdr.sh\",\"name\":\"Test\"}".utf8))
            }
            return (uxOKResponse(url: url), Data("{\"data\":[]}".utf8))
        }
        defer { UXCloudURLProtocol.unregister(host: hostID) }

        let session = ZDRURLSessionFactory.makeEphemeralTLS13Session(
            protocolClasses: [UXCloudURLProtocol.self]
        )
        let origin = URL(string: "https://\(hostID)")!
        let cloud = try ZDRCloudTransport(appOrigin: origin, apiOrigin: origin, session: session)
        let suiteName = "sh.zdr.tests.iosux.chat.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            cloudTransport: cloud
        )
        try await coord.signInWithAPIKey("zdr_test_session_key_1234567890")
        coord.activeTarget = .zdrCloud

        coord.composerDraft = "Important question"
        await coord.sendDraft()
        let deadline = Date().addingTimeInterval(15.0)
        while coord.isGenerating && Date() < deadline {
            try await Task.sleep(nanoseconds: 15_000_000)
        }

        // One initial request plus three bounded transport retries.
        #expect(calls.value == 4)
        #expect(coord.messages.filter { $0.role == .user }.map(\.text) == ["Important question"])
        #expect(coord.messages.filter { $0.role == .assistant }.isEmpty)
        let banner = try #require(coord.bannerError)
        #expect(banner.kind == .general)
        #expect(banner.recovery == .retryLastTurn)
        #expect(banner.message.contains("temporarily unavailable"))
        #expect(!banner.message.contains("502"))

        await coord.retryLastTurn()
        let retryDeadline = Date().addingTimeInterval(15.0)
        while coord.isGenerating && Date() < retryDeadline {
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        #expect(calls.value == 5)
        #expect(coord.messages.filter { $0.role == .user }.count == 1, "retry must not duplicate the user bubble")
        #expect(coord.messages.last?.text == "Recovered after the outage")
        #expect(coord.bannerError == nil)
    }
}
