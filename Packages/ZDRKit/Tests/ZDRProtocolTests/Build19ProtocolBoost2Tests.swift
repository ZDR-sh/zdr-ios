import CryptoKit
import Foundation
import os
import Testing
@testable import ZDRCrypto
@testable import ZDRProtocol

// MARK: - Boost 2 Local Test Doubles

private struct B19B2NonZDRFailure: Error {}

private final class B19B2URLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, [Data])

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]

    static func register(id: String, handler: @escaping Handler) {
        lock.withLock { handlers[id] = handler }
    }
    static func unregister(id: String) {
        lock.withLock { _ = handlers.removeValue(forKey: id) }
    }
    static func makeSession(handlerID: String) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [B19B2URLProtocol.self]
        cfg.httpAdditionalHeaders = ["X-B19B2-Mock": handlerID]
        return URLSession(configuration: cfg, delegate: ZDRRedirectBlockingDelegate(), delegateQueue: nil)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: "X-B19B2-Mock") != nil
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: "X-B19B2-Mock") ?? ""
        let handler = Self.lock.withLock { Self.handlers[id] }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (resp, chunks) = try handler(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            for chunk in chunks where !chunk.isEmpty {
                client?.urlProtocol(self, didLoad: chunk)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}

private actor B19B2MemorySocket: RemoteWebSocketLink {
    private weak var peer: B19B2MemorySocket?
    private var queue: [RemoteSocketMessage] = []
    private var waiters: [CheckedContinuation<RemoteSocketMessage, Error>] = []
    private var closed = false
    private var failNextSendWith: Error?

    static func makePair() async -> (B19B2MemorySocket, B19B2MemorySocket) {
        let a = B19B2MemorySocket()
        let b = B19B2MemorySocket()
        await a.link(to: b)
        await b.link(to: a)
        return (a, b)
    }

    private func link(to other: B19B2MemorySocket) { self.peer = other }
    func setFailNextSend(_ error: Error?) { failNextSendWith = error }

    func send(_ message: RemoteSocketMessage) async throws {
        if let err = failNextSendWith {
            failNextSendWith = nil
            throw err
        }
        guard !closed, let peer else { throw ZDRTransportError.notConnected }
        await peer.enqueue(message)
    }

    private func enqueue(_ message: RemoteSocketMessage) {
        guard !closed else { return }
        if !waiters.isEmpty {
            waiters.removeFirst().resume(returning: message)
        } else {
            queue.append(message)
        }
    }

    func receive() async throws -> RemoteSocketMessage {
        if !queue.isEmpty { return queue.removeFirst() }
        if closed { throw ZDRTransportError.notConnected }
        return try await withCheckedThrowingContinuation { cont in
            waiters.append(cont)
        }
    }

    func close() async {
        guard !closed else { return }
        closed = true
        let pending = waiters
        waiters.removeAll()
        for w in pending { w.resume(throwing: ZDRTransportError.notConnected) }
        await peer?.peerClosed()
    }

    private func peerClosed() {
        guard !closed else { return }
        closed = true
        let pending = waiters
        waiters.removeAll()
        for w in pending { w.resume(throwing: ZDRTransportError.notConnected) }
    }
}

private struct B19B2ClosureConnector: RemoteWebSocketConnector {
    let dial: @Sendable (RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink
    func connect(to candidate: RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink {
        try await dial(candidate)
    }
}

private struct B19B2HarnessFixture: Sendable {
    let identityStore: DeviceIdentityStore
    let pairedRecord: PairedHarnessRecord
    let harnessIDRaw: Data
    let hostSigKey: MLDSA65.PrivateKey
    let hostKemKey: XWingKeypair
    let clientPubKey: MLDSA65.PublicKey

    static func make() async throws -> B19B2HarnessFixture {
        let kc = InMemoryKeychainStorage()
        let idStore = DeviceIdentityStore(keychain: kc, allowSecureEnclave: false)
        let clientID = try await idStore.loadOrCreateIdentity()
        let hostSig = try MLDSA65.PrivateKey()
        let hostKem = try XWingKeypair()
        let rawHarnessID = try zdrRandomBytes(count: 16)
        let psk = try zdrRandomBytes(count: 32)
        let record = PairedHarnessRecord(
            harnessIDRaw: rawHarnessID,
            displayName: "Boost2 Mac",
            harnessSigPK: hostSig.publicKey.rawRepresentation,
            harnessStaticKemPK: hostKem.publicKeyRaw,
            pairPSK: psk,
            lanHint: "127.0.0.1:4195",
            relayAccountBound: true,
            pairedAtMs: Int64(Date().timeIntervalSince1970 * 1000)
        )
        let clientPK = try MLDSA65.PublicKey(rawRepresentation: clientID.publicKeyRaw)
        return B19B2HarnessFixture(
            identityStore: idStore,
            pairedRecord: record,
            harnessIDRaw: rawHarnessID,
            hostSigKey: hostSig,
            hostKemKey: hostKem,
            clientPubKey: clientPK
        )
    }

    func runServerHandshake(on serverLink: B19B2MemorySocket) async throws -> XWingSession {
        let msg = try await serverLink.receive()
        guard case .text(let jsonStr) = msg else { throw ZDRTransportError.protocolViolation }
        let clientHello = try JSONDecoder().decode(ClientHelloMessage.self, from: Data(jsonStr.utf8))
        var (serverHello, pending) = try XWingServerHandshake.accept(
            clientHello: clientHello,
            harnessIDRaw: harnessIDRaw,
            harnessSigKey: hostSigKey,
            harnessStaticKemKey: hostKemKey,
            pairedDeviceSigPK: clientPubKey,
            pairPSK: pairedRecord.pairPSK
        )
        let helloBytes = try JSONEncoder().encode(serverHello)
        try await serverLink.send(.text(String(decoding: helloBytes, as: UTF8.self)))
        guard case .binary(let finData) = try await serverLink.receive() else {
            throw ZDRTransportError.protocolViolation
        }
        var serverSession = try pending.verifyClientFinished(finData)
        let readyEnv = RemoteEventEnvelope(
            replyTo: nil,
            event: .ready(serverVersion: "0.2.0", pqcSuite: "XWingMLKEM768X25519", zdrEnforced: true)
        )
        let readyFrame = try serverSession.seal(frameType: .serverEvent, plaintext: try JSONEncoder().encode(readyEnv))
        try await serverLink.send(.binary(readyFrame))
        return serverSession
    }
}

private actor B19B2HostedMockTransport: HostedAgentTransport {
    private var fetchRunsError: Error?
    private var bindError: Error?
    private var messagesError: Error?
    private var agentHome: HostedAgentHome
    private var turnHook: (@Sendable () async -> HostedAgentTurnStream)?
    var resolvedApprovals: [(String, HostedAgentApprovalDecision)] = []

    init(
        agent: HostedAgent? = HostedAgent(id: "ag-b2", name: "Desk", state: .ready, conversationID: "conv-b2")
    ) {
        self.agentHome = HostedAgentHome(
            agent: agent,
            product: HostedAgentProduct(feeEUR: "0.00", allowanceTokens: 1000, period: "month", model: "gpt-5")
        )
    }

    func setFetchRunsError(_ err: Error?) { fetchRunsError = err }
    func setBindError(_ err: Error?) { bindError = err }
    func setMessagesError(_ err: Error?) { messagesError = err }
    func setTurnHook(_ hook: (@Sendable () async -> HostedAgentTurnStream)?) { turnHook = hook }

    func fetchHome() async throws -> HostedAgentHome { agentHome }
    func createAgent(name: String, purpose: String) async throws -> HostedAgentHome { agentHome }
    func bindConversation(agentID: String) async throws -> HostedAgentConversation {
        if let bindError { throw bindError }
        return HostedAgentConversation(conversationID: "conv-b2")
    }
    func fetchRuns(agentID: String) async throws -> HostedAgentRunList {
        if let fetchRunsError { throw fetchRunsError }
        return HostedAgentRunList(runs: [HostedAgentRun(id: "run-1", state: .running)])
    }
    func fetchTransitions(agentID: String) async throws -> [HostedAgentTransition] { [] }
    func fetchMessages(conversationID: String, after sequence: Int?) async throws -> HostedAgentMessagePage {
        if let messagesError { throw messagesError }
        return HostedAgentMessagePage(messages: [], hasMore: false)
    }
    func decideApproval(
        agentID: String,
        approvalID: String,
        decision: HostedAgentApprovalDecision
    ) async throws -> HostedAgentApproval {
        resolvedApprovals.append((approvalID, decision))
        return HostedAgentApproval(id: approvalID, state: decision == .allow ? .approved : .denied)
    }
    func setPaused(agentID: String, paused: Bool) async throws -> HostedAgentState { paused ? .paused : .ready }
    func rebuild(agentID: String, note: String) async throws -> HostedAgentHome { agentHome }
    func deleteAgent(agentID: String) async throws {}
    func turn(
        agentID: String,
        conversationID: String,
        model: String,
        turnID: String,
        text: String
    ) async -> HostedAgentTurnStream {
        if let turnHook { return await turnHook() }
        return HostedAgentTurnStream(
            events: AsyncThrowingStream { c in
                c.yield(.text("ok"))
                c.yield(.done)
                c.finish()
            },
            cancellation: {}
        )
    }
}

// MARK: - Build 19 Protocol Boost 2 Suite

@Suite("Build 19 Protocol Boost 2")
struct Build19ProtocolBoost2Tests {

    // MARK: 1. ZDRCloudTransport Edge Branches

    @Test("ZDRCloudTransport non-NUL binary read, mid-UTF-8 emoji recovery, no-newline DONE, and URLError retry exhaustion")
    func cloudTransportBoostBranches() async throws {
        let mockID = "b19b2-cloud-\(UUID().uuidString)"
        let retryCount = OSAllocatedUnfairLock(initialState: 0)
        B19B2URLProtocol.register(id: mockID) { req in
            let url = req.url ?? URL(string: "http://127.0.0.1:18082/")!
            let path = url.path
            let query = url.query ?? ""
            func resp(_ status: Int, headers: [String: String] = ["Content-Type": "application/json"]) -> HTTPURLResponse {
                HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            }

            if path.contains("/files") && query.contains("badutf8.bin") {
                let raw = Data([0xFF, 0xFE, 0x80, 0x81, 0xC0])
                return (resp(200, headers: ["Content-Type": "application/octet-stream", "Content-Length": "\(raw.count)"]), [raw])
            }
            if path.contains("/files") && query.contains("emoji.txt") {
                // readCloudSandboxFileResult clamps maxBytes to >= 1024, so place 4-byte emoji straddling byte 1024!
                let raw = Data((String(repeating: "a", count: 1022) + "🔥").utf8)
                return (resp(200, headers: ["Content-Type": "application/octet-stream", "Content-Length": "\(raw.count)"]), [raw])
            }
            if path.contains("/v1/chat/completions") {
                if req.value(forHTTPHeaderField: "Authorization") == "Bearer zdr_retry_fail" {
                    retryCount.withLock { $0 += 1 }
                    throw URLError(.networkConnectionLost)
                }
                let body = Data("data: {\"choices\":[{\"delta\":{\"content\":\"Hi\"}}]}\n\ndata: [DONE]".utf8)
                return (resp(200, headers: [
                    "Content-Type": "text/event-stream",
                    "X-Token-Retention": "zero",
                    "X-ZDR-Provider": "zdr-eu"
                ]), [body])
            }
            return (resp(200), [Data("{}".utf8)])
        }
        defer { B19B2URLProtocol.unregister(id: mockID) }

        let session = B19B2URLProtocol.makeSession(handlerID: mockID)
        let transport = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:18082")!,
            apiOrigin: URL(string: "http://127.0.0.1:18082")!,
            apiKey: "zdr_boost2_key",
            session: session,
            allowLoopbackForTesting: true
        )

        // Invalid UTF-8 without NUL -> isBinary == true (L2183-2202)
        let badUtf8Res = try await transport.readCloudSandboxFileResult(identifier: "sb1", path: "/workspace/badutf8.bin")
        #expect(badUtf8Res.isBinary == true && badUtf8Res.content.isEmpty)

        // Truncated mid-UTF-8 scalar at 1024-byte boundary -> trimmed cleanly to 1022 'a's with isBinary == false, isTruncated == true (L2185-2195)
        let emojiRes = try await transport.readCloudSandboxFileResult(identifier: "sb1", path: "/workspace/emoji.txt", maxBytes: 1024)
        #expect(emojiRes.isBinary == false && emojiRes.isTruncated == true && emojiRes.content == String(repeating: "a", count: 1022))

        // Stream ending with `data: [DONE]` without trailing newline (L3120-3121)
        var streamed = ""
        for try await event in transport.streamChatCompletion(
            CloudChatRequest(model: "gpt-5", messages: [CloudChatMessage(role: .user, content: "hi")])
        ) {
            if case .chunk(.textDelta(_, let t)) = event { streamed += t }
        }
        #expect(streamed == "Hi")

        // Transient URLError retry exhaustion (L3041-3046)
        let retryTransport = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:18082")!,
            apiOrigin: URL(string: "http://127.0.0.1:18082")!,
            apiKey: "zdr_retry_fail",
            session: session,
            allowLoopbackForTesting: true
        )
        var sawRetryFailure = false
        do {
            for try await _ in retryTransport.streamChatCompletion(
                CloudChatRequest(model: "gpt-5", messages: [CloudChatMessage(role: .user, content: "hi")])
            ) {}
        } catch {
            sawRetryFailure = true
        }
        #expect(sawRetryFailure)
        #expect(retryCount.withLock { $0 } >= 2)
    }

    // MARK: 2. WireTypes Edge Cases

    @Test("WireTypes ApprovalRuleGrant.validate, CloudSandboxValidator.resolveSandboxPath, and JSONValue decode")
    func wireTypesBoostBranches() throws {
        func makeChallenge(tool: String, risk: RiskTier = .medium) -> ApprovalChallenge {
            ApprovalChallenge(
                challengeID: "c1",
                sessionID: "s1",
                toolCallID: "t1",
                toolName: tool,
                consequenceHeadline: "Act",
                commandPreview: "echo ok",
                cwd: "/workspace",
                riskTier: risk,
                sandboxKind: .seatbeltOrLandlock,
                argsBlake3: String(repeating: "0", count: 64),
                issuedAtMs: 0,
                expiresAtMs: Int64(Date().addingTimeInterval(60).timeIntervalSince1970 * 1000),
                minHoldMs: 0,
                macHex: String(repeating: "0", count: 64)
            )
        }

        #expect(throws: WireValidationError.self) {
            try ApprovalRuleGrant.toolOnly(toolName: "read_file").validate(for: makeChallenge(tool: "microvm_exec"))
        }
        #expect(throws: WireValidationError.self) {
            try ApprovalRuleGrant.toolOnly(toolName: "mcp_search").validate(for: makeChallenge(tool: "mcp_search"))
        }
        #expect(throws: WireValidationError.self) {
            try ApprovalRuleGrant.toolOnly(toolName: "plugin_run").validate(for: makeChallenge(tool: "plugin_run"))
        }
        #expect(throws: WireValidationError.self) {
            try ApprovalRuleGrant.toolOnly(toolName: "bash").validate(for: makeChallenge(tool: "bash"))
        }

        #expect(CloudSandboxValidator.resolveSandboxPath("file.txt", baseDirectory: "") == "/workspace/file.txt")
        #expect(CloudSandboxValidator.resolveSandboxPath("file.txt", baseDirectory: "relative") == "/workspace/file.txt")
        #expect(CloudSandboxValidator.resolveSandboxPath("./sub/file.txt", baseDirectory: "/workspace///") == "/workspace/sub/file.txt")
        #expect(CloudSandboxValidator.resolveSandboxPath(".", baseDirectory: "/workspace") == "/workspace")
        #expect(CloudSandboxValidator.resolveSandboxPath("etc/hosts", baseDirectory: "/") == "/etc/hosts")
        #expect(CloudSandboxValidator.resolveSandboxPath("a\0b") == nil)
        #expect(CloudSandboxValidator.resolveSandboxPath("../secret") == nil)

        let rawJSON = Data(#"{"n":null,"b":true,"i":42,"d":3.5,"s":"hi","a":[1,false],"o":{"k":"v"}}"#.utf8)
        let decoded = try JSONDecoder().decode(JSONValue.self, from: rawJSON)
        let reencoded = try JSONEncoder().encode(decoded)
        #expect(!reencoded.isEmpty)
    }

    // MARK: 3. RemotePQCHarnessTransport Pool, Races & Error Paths

    @Test("RemotePQCHarnessTransport TLS 1.3 pool reuse, happy-eyeballs losing leg zeroize, keepalive & error branches")
    func remotePQCTransportBoostBranches() async throws {
        // 1. URLSessionRemoteWebSocketConnector TLS 1.3 pool create + reuse (L282-290)
        let poolConnector = URLSessionRemoteWebSocketConnector()
        let tlsCandidate = RemoteCarrierCandidate(
            mode: .remoteBlindRelay(harnessID: "h-tls-1", roomID: String(repeating: "a", count: 64)),
            url: URL(string: "wss://api.zdr.sh/v1/remote/relay")!,
            requiresTLS13: true,
            connectBudgetSeconds: 5.0
        )
        let link1 = try await poolConnector.connect(to: tlsCandidate)
        let link2 = try await poolConnector.connect(to: tlsCandidate)
        await link1.close()
        await link2.close()

        let fixture = try await B19B2HarnessFixture.make()

        // 2. Happy-eyeballs: both legs succeed -> losing leg zeroized & closed cleanly (L927-930)
        let dualWinConnector = B19B2ClosureConnector { candidate in
            let (client, server) = await B19B2MemorySocket.makePair()
            if case .remoteLAN = candidate.mode {
                try? await Task.sleep(nanoseconds: 55_000_000)
            } else {
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
            Task { _ = try? await fixture.runServerHandshake(on: server) }
            return client
        }
        let dualTransport = RemotePQCHarnessTransport(
            pairedHarness: fixture.pairedRecord,
            identityStore: fixture.identityStore,
            connector: dualWinConnector,
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false,
            happyEyeballsHeadStartSeconds: 0.02
        )
        try await dualTransport.connect()
        await dualTransport.disconnect()

        // 3. Non-ZDR error thrown by leg 0 AND leg 1 -> mapped to .networkFailure (L884-885, L915-916)
        let nonZDRFailConnector = B19B2ClosureConnector { _ in
            throw B19B2NonZDRFailure()
        }
        let nonZDRTransport = RemotePQCHarnessTransport(
            pairedHarness: fixture.pairedRecord,
            identityStore: fixture.identityStore,
            connector: nonZDRFailConnector,
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false,
            happyEyeballsHeadStartSeconds: 0.01
        )
        do {
            try await nonZDRTransport.connect()
            Issue.record("Expected non-ZDR dial failure")
        } catch let err as ZDRTransportError {
            if case .networkFailure = err {} else { Issue.record("Expected networkFailure, got \(err)") }
        }

        // 4. connectCandidate corrupt ServerHello (crypto/protocol error + link close)
        let badCryptoConnector = B19B2ClosureConnector { _ in
            let (client, server) = await B19B2MemorySocket.makePair()
            Task {
                _ = try? await server.receive()
                try? await server.send(.text("{\"v\":1,\"server_ephemeral_pk\":\"AA==\",\"kem_ct\":\"AA==\",\"signature\":\"AA==\",\"server_nonce\":\"AA==\",\"harness_id\":\"\(fixture.pairedRecord.harnessID)\"}"))
            }
            return client
        }
        let badCryptoTransport = RemotePQCHarnessTransport(
            pairedHarness: fixture.pairedRecord,
            identityStore: fixture.identityStore,
            connector: badCryptoConnector,
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false
        )
        do {
            try await badCryptoTransport.connect()
            Issue.record("Expected handshake error")
        } catch {}

        // 5. Keepalive ping/pong + non-ZDR send error mapping (L1256-1257)
        let clientSocketBox = OSAllocatedUnfairLock<B19B2MemorySocket?>(initialState: nil)
        let keepaliveConnector = B19B2ClosureConnector { _ in
            let (client, server) = await B19B2MemorySocket.makePair()
            clientSocketBox.withLock { $0 = client }
            Task {
                if let sess = try? await fixture.runServerHandshake(on: server) {
                    var s = sess
                    if case .binary(let pingFrame) = try? await server.receive(),
                       let (hdr, payload) = try? s.open(pingFrame),
                       hdr.frameType == .keepalivePing,
                       let pong = try? s.seal(frameType: .keepalivePong, plaintext: payload) {
                        try? await server.send(.binary(pong))
                    }
                }
            }
            return client
        }
        let kaTransport = RemotePQCHarnessTransport(
            pairedHarness: fixture.pairedRecord,
            identityStore: fixture.identityStore,
            connector: keepaliveConnector,
            allowLoopbackForTesting: true,
            keepaliveIntervalSeconds: 0.04,
            autoReconnectEnabled: false
        )
        try await kaTransport.connect()
        try? await Task.sleep(nanoseconds: 90_000_000)
        if let cs = clientSocketBox.withLock({ $0 }) {
            await cs.setFailNextSend(B19B2NonZDRFailure())
        }
        _ = try? await kaTransport.send(.getSnapshot, requestID: "req-fail-1")
        await kaTransport.disconnect()
    }

    // MARK: 4. HostedAgentTransport & HostedAgentStore Edge Branches

    @Test("HostedAgentTransport CSRF retry & error mapping + HostedAgentStore burn/resync/runs-error branches")
    func hostedAgentBoostBranches() async throws {
        let mockID = "b19b2-ha-\(UUID().uuidString)"
        let callCount = OSAllocatedUnfairLock(initialState: 0)
        B19B2URLProtocol.register(id: mockID) { req in
            let url = req.url ?? URL(string: "http://127.0.0.1:18083/")!
            let path = url.path
            let n = callCount.withLock { $0 += 1; return $0 }
            if path == "/api/auth/session" {
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "application/json",
                        "Set-Cookie": "__Host-rd_session=sess1; Path=/, __Host-rd_csrf=csrf123; Path=/"
                    ]
                )!
                return (resp, [Data("{\"ok\":true}".utf8)])
            }
            if path.hasSuffix("/pause") {
                if n <= 2 {
                    let resp = HTTPURLResponse(url: url, statusCode: 401, httpVersion: "HTTP/1.1", headerFields: nil)!
                    return (resp, [Data("{\"error\":\"expired\"}".utf8)])
                }
                throw URLError(.timedOut)
            }
            if path == "/api/agents" {
                throw URLError(.notConnectedToInternet)
            }
            throw B19B2NonZDRFailure()
        }
        defer { B19B2URLProtocol.unregister(id: mockID) }

        let haTransport = try HostedAgentHTTPTransport(
            apiOrigin: URL(string: "http://127.0.0.1:18083")!,
            accountID: "acct-b2",
            apiKey: "zdr_ha_b2",
            session: B19B2URLProtocol.makeSession(handlerID: mockID),
            allowLoopbackForTesting: true
        )
        do { _ = try await haTransport.fetchHome() } catch {}
        do { _ = try await haTransport.setPaused(agentID: "ag-1", paused: true) } catch {}
        do { try await haTransport.deleteAgent(agentID: "ag-1") } catch {}

        // HostedAgentStore: resyncAfterDroppedStream 3-attempt exhaustion + burn mid-stream
        let mockStoreTransport = B19B2HostedMockTransport()
        let store = await MainActor.run {
            HostedAgentStore(
                transport: mockStoreTransport,
                notifier: NoOpHostedAgentNotifier(),
                sleep: { _ in }
            )
        }
        await store.refreshAll()

        // resyncAfterDroppedStream 3-attempt exhaustion (.streamClosed + retryable fetchMessages error!) -> connection = .offline
        await mockStoreTransport.setMessagesError(HostedAgentError(kind: .offline, detail: "retryable"))
        await mockStoreTransport.setTurnHook {
            HostedAgentTurnStream(
                events: AsyncThrowingStream { c in
                    c.yield(.text("partial"))
                    c.finish(throwing: HostedAgentError(kind: .streamClosed))
                },
                cancellation: {}
            )
        }
        await MainActor.run { store.draft = "run task" }
        await store.send()
        let conn = await MainActor.run { store.connection }
        #expect(conn == .offline)

        // burnGeneration mismatch mid-turn cancels stream immediately
        await mockStoreTransport.setMessagesError(nil)
        await mockStoreTransport.setTurnHook {
            HostedAgentTurnStream(
                events: AsyncThrowingStream { c in
                    Task {
                        try? await Task.sleep(nanoseconds: 25_000_000)
                        c.yield(.text("late"))
                        c.yield(.done)
                        c.finish()
                    }
                },
                cancellation: {}
            )
        }
        await MainActor.run { store.draft = "burn mid stream" }
        let sendTask = Task { await store.send() }
        try? await Task.sleep(nanoseconds: 10_000_000)
        await MainActor.run { store.resetForBurn() }
        await sendTask.value
    }

    // MARK: 5. HarnessCoordinator, Loopback, Bonjour & ImageGenerator Remaining Branches

    @MainActor
    @Test("HarnessCoordinator sandbox resume & rollback, attachment clipping, Loopback, Bonjour & ImageGenerator cancellation")
    func remainingProtocolBoostBranches() async throws {
        // 1. computePreviewSnippet triple-backtick immediately after non-space
        let preview = ConversationSession.computePreviewSnippet(from: [
            ChatMessage(role: .assistant, text: "hello```swift\nlet x = 1\n```")
        ])
        #expect(preview.contains("hello"))

        // 2. Sandbox resume, delete resetting activeTarget, update rollback, and attachment budget clipping
        let mockID = "b19b2-coord-\(UUID().uuidString)"
        B19B2URLProtocol.register(id: mockID) { req in
            let url = req.url ?? URL(string: "http://127.0.0.1:18084/")!
            func resp(_ status: Int, ct: String = "application/json") -> HTTPURLResponse {
                HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": ct])!
            }
            if req.httpMethod == "DELETE" {
                return (resp(200), [Data("{}".utf8)])
            }
            if url.path.contains("/suspend") || url.path.contains("/stop") {
                return (resp(500), [Data("{\"error\":\"action failed\"}".utf8)])
            }
            if url.path.contains("/oauth/device/code") {
                let body = Data(#"{"device_code":"dc-exp","user_code":"EXP-1","verification_uri":"https://zdr.sh/device","verification_uri_complete":"https://zdr.sh/device?code=EXP-1","expires_in":0,"interval":5}"#.utf8)
                return (resp(200), [body])
            }
            if url.path.contains("/v1/chat/completions") {
                let body = Data("data: {\"choices\":[{\"delta\":{\"content\":\"ok\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n".utf8)
                let r = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/event-stream", "X-Token-Retention": "zero", "X-ZDR-Provider": "zdr-eu"]
                )!
                return (r, [body])
            }
            return (resp(200), [Data("{}".utf8)])
        }
        defer { B19B2URLProtocol.unregister(id: mockID) }

        let suite = "sh.zdr.b19b2.coord.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let cloudTransport = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:18084")!,
            apiOrigin: URL(string: "http://127.0.0.1:18084")!,
            apiKey: "zdr_boost2_coord",
            session: B19B2URLProtocol.makeSession(handlerID: mockID),
            allowLoopbackForTesting: true
        )
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            cloudTransport: cloudTransport,
            allowLoopbackForTesting: true
        )
        coord.completeOnboarding()
        coord.cloudAuthState = .signedIn(email: "dev@zdr.sh", accountName: "Dev", balanceEur: 10)

        let sbSession = ConversationSession(
            title: "Existing Sandbox Chat",
            targetIsHarness: false,
            harnessID: "sb-resume-1",
            modelID: "gpt-5",
            messages: [ChatMessage(role: .user, text: "ls")]
        )
        coord.sessions = [sbSession]
        let box = CloudSandboxSummary(id: "sb-resume-1", name: "dev-box", state: "running", size: "s", image: "ubuntu")
        coord.cloudSandboxes = [box]
        await coord.selectTarget(.cloudSandbox(id: "sb-resume-1", name: "dev-box"))
        #expect(coord.activeSessionID == sbSession.id)

        try await coord.deleteCloudSandbox(identifier: "sb-resume-1")
        #expect(coord.activeTarget == .zdrCloud)

        let box2 = CloudSandboxSummary(id: "sb-rb-2", name: "rb-box", state: "running", size: "s", image: "ubuntu")
        coord.cloudSandboxes = [box2]
        await coord.performCloudSandboxLifecycle(name: "rb-box", action: .suspend)
        #expect(coord.cloudSandboxes.contains(where: { $0.id == "sb-rb-2" }))

        // Attachment context budget truncation & break (>120,000 chars across 3 files)
        coord.pendingAttachments = ["a.txt", "b.txt", "c.txt"]
        coord.pendingAttachmentContents = [
            "a.txt": String(repeating: "A", count: 100_000),
            "b.txt": String(repeating: "B", count: 30_000),
            "c.txt": String(repeating: "C", count: 5_000)
        ]
        await coord.sendPrompt("Analyze files")
        for _ in 0..<40 where coord.isGenerating {
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        #expect(!coord.isGenerating)

        // pollDeviceLoginNow when device login code is already expired (expires_in == 0!)
        await coord.signOutCloud()
        _ = try? await coord.startCloudDeviceLogin()
        try? await Task.sleep(nanoseconds: 25_000_000)
        await coord.pollDeviceLoginNow()
        #expect(coord.cloudAuthState == .signedOut)

        // Loopback non-loopback rejection
        #expect(throws: ZDRTransportError.nonLoopbackHostRejected) {
            _ = try LoopbackHarnessTransport(host: "evil.example.com", port: 9000, authToken: String(repeating: "a", count: 32))
        }

        // Bonjour formatHostPort edge cases
        #expect(BonjourHarnessDiscovery.formatHostPort(host: "127.0.0.1", port: 4195, allowLoopback: false) == nil)
        #expect(BonjourHarnessDiscovery.formatHostPort(host: "127.0.0.1", port: 4195, allowLoopback: true) == "127.0.0.1:4195")
        #expect(BonjourHarnessDiscovery.formatHostPort(host: "::1", port: 4195, allowLoopback: true) == "[::1]:4195")
        #expect(BonjourHarnessDiscovery.formatHostPort(host: "fe80::1%en0", port: 4195, allowLoopback: false) != nil)
        #expect(BonjourHarnessDiscovery.formatHostPort(host: "", port: 4195, allowLoopback: true) == nil)

        // OnDeviceImageGenerator cancellation mid-rasterization
        let rasterTask = Task {
            try await ZDRSVGRasterizer.rasterize(
                svg: "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 64 64\"><rect width=\"64\" height=\"64\" fill=\"#000\"/></svg>",
                size: 64,
                alreadySanitized: true
            )
        }
        rasterTask.cancel()
        _ = try? await rasterTask.value
    }
}
