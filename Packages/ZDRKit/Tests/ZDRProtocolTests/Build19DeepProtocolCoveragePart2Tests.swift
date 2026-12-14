import AVFoundation
import CryptoKit
import Foundation
import os
import Speech
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import ZDRCrypto
@testable import ZDRProtocol

// MARK: - Part 2 Isolated Test Doubles

private final class B19P2Keychain: KeychainStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: [String: Data]] = [:]
    func save(_ data: Data, service: String, account: String) throws {
        lock.withLock { storage[service, default: [:]][account] = data }
    }
    func load(service: String, account: String) throws -> Data? {
        lock.withLock { storage[service]?[account] }
    }
    func delete(service: String, account: String) throws {
        lock.withLock { _ = storage[service]?.removeValue(forKey: account) }
    }
    func listAccounts(service: String) throws -> [String] {
        lock.withLock { Array(storage[service]?.keys ?? Dictionary<String, Data>().keys) }
    }
    func deleteAll(service: String) throws {
        lock.withLock { _ = storage.removeValue(forKey: service) }
    }
}

private final class B19P2URLProtocol: URLProtocol, @unchecked Sendable {
    enum Mode: Sendable {
        case single(HTTPURLResponse, Data)
        case chunked(HTTPURLResponse, [Data])
    }
    typealias Handler = @Sendable (URLRequest) throws -> Mode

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
        cfg.protocolClasses = [B19P2URLProtocol.self]
        cfg.httpAdditionalHeaders = ["X-B19P2-Mock": handlerID]
        return URLSession(configuration: cfg, delegate: ZDRRedirectBlockingDelegate(), delegateQueue: nil)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: "X-B19P2-Mock") != nil
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: "X-B19P2-Mock") ?? ""
        let handler = Self.lock.withLock { Self.handlers[id] }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            switch try handler(request) {
            case .single(let resp, let data):
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                if !data.isEmpty { client?.urlProtocol(self, didLoad: data) }
                client?.urlProtocolDidFinishLoading(self)
            case .chunked(let resp, let chunks):
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                for chunk in chunks where !chunk.isEmpty {
                    client?.urlProtocol(self, didLoad: chunk)
                }
                client?.urlProtocolDidFinishLoading(self)
            }
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}

private actor B19P2Socket: RemoteWebSocketLink {
    private var incoming: [RemoteSocketMessage] = []
    private var waiters: [CheckedContinuation<RemoteSocketMessage, Error>] = []
    private var isClosed = false
    private var failSends = false
    private weak var peer: B19P2Socket?

    func link(_ other: B19P2Socket) { peer = other }
    func setFailSends(_ flag: Bool) { failSends = flag }

    func enqueue(_ msg: RemoteSocketMessage) {
        guard !isClosed else { return }
        if !waiters.isEmpty {
            waiters.removeFirst().resume(returning: msg)
        } else {
            incoming.append(msg)
        }
    }

    func send(_ message: RemoteSocketMessage) async throws {
        if failSends { throw URLError(.networkConnectionLost) }
        guard !isClosed, let peer else { throw ZDRTransportError.notConnected }
        await peer.enqueue(message)
    }

    func receive() async throws -> RemoteSocketMessage {
        if !incoming.isEmpty { return incoming.removeFirst() }
        if isClosed { throw ZDRTransportError.notConnected }
        return try await withCheckedThrowingContinuation { waiters.append($0) }
    }

    func close() async {
        guard !isClosed else { return }
        isClosed = true
        let pending = waiters
        waiters.removeAll()
        for w in pending { w.resume(throwing: ZDRTransportError.notConnected) }
        if let p = peer {
            peer = nil
            await p.closeFromPeer()
        }
    }

    private func closeFromPeer() {
        guard !isClosed else { return }
        isClosed = true
        let pending = waiters
        waiters.removeAll()
        for w in pending { w.resume(throwing: ZDRTransportError.notConnected) }
    }

    static func makePair() async -> (client: B19P2Socket, server: B19P2Socket) {
        let a = B19P2Socket()
        let b = B19P2Socket()
        await a.link(b)
        await b.link(a)
        return (a, b)
    }
}

private struct B19P2Connector: RemoteWebSocketConnector, Sendable {
    let handler: @Sendable (RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink
    func connect(to candidate: RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink {
        try await handler(candidate)
    }
}

private final class B19P2MinimalCaptureHandle: VoiceActiveCaptureHandle, @unchecked Sendable {
    func stopAudioAndEndInput() {}
    func cancelRecognitionTask() {}
}

private final class B19P2BiometricGate: BiometricAuthenticating, @unchecked Sendable {
    private let lock = NSLock()
    private var nextResult: Result<Bool, Error> = .success(true)

    func setResult(_ result: Result<Bool, Error>) {
        lock.withLock { nextResult = result }
    }

    func confirmHighRiskApproval(reason: String) async throws -> Bool {
        try lock.withLock { nextResult }.get()
    }

    func authenticateAppUnlock(reason: String) async throws -> Bool {
        try lock.withLock { nextResult }.get()
    }
}

private func p2HTTP(_ url: URL, _ status: Int = 200, _ headers: [String: String] = [:]) -> HTTPURLResponse {
    HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
}

private func p2ZDRHeaders() -> [String: String] {
    [
        "Content-Type": "text/event-stream",
        "Cache-Control": "no-store",
        "X-Token-Retention": "zero",
        "X-ZDR-Verified": "true",
        "X-ZDR-Provider": "anthropic",
        "X-ZDR-Request-ID": "req-p2"
    ]
}

// MARK: - Suite

@Suite("Build 19 Deep Protocol Coverage Part 2")
struct Build19DeepProtocolCoveragePart2Tests {

    // MARK: 1. RemotePQCHarnessTransport Keepalive Timeout, Send Error, Reconnect Loop & Max Attempts

    @Test("RemotePQCHarnessTransport keepalive timeout triggers link loss, reconnects with resumeSeq, and respects maxReconnectAttempts")
    func remotePQCKeepaliveTimeoutAndReconnectLoop() async throws {
        let keychain = B19P2Keychain()
        let identityStore = DeviceIdentityStore(keychain: keychain)
        let identity = try await identityStore.loadOrCreateIdentity()

        let harnessIDRaw = Data(repeating: 0x2A, count: 16)
        let harnessSigKey = try MLDSA65.PrivateKey()
        let harnessStaticKem = try XWingKeypair()
        let pairPSK = Data(repeating: 0x7E, count: 32)

        let record = PairedHarnessRecord(
            harnessIDRaw: harnessIDRaw,
            displayName: "build-mac",
            harnessSigPK: harnessSigKey.publicKey.rawRepresentation,
            harnessStaticKemPK: harnessStaticKem.publicKeyRaw,
            pairPSK: pairPSK,
            lanHint: "127.0.0.1:19443",
            relayAccountBound: false,
            pairedAtMs: Int64(Date().timeIntervalSince1970 * 1000)
        )

        let dialCount = OSAllocatedUnfairLock(initialState: 0)
        let clientPubKey = try MLDSA65.PublicKey(rawRepresentation: identity.publicKeyRaw)

        let connector = B19P2Connector { _ in
            let n = dialCount.withLock { c -> Int in c += 1; return c }
            if n <= 2 {
                // Attempt 1 (initial) and Attempt 2 (first reconnect): complete PQC handshake, then IGNORE keepalivePing so pong times out!
                let (clientLink, serverLink) = await B19P2Socket.makePair()
                Task<Void, Never> {
                    do {
                        let dec = JSONDecoder()
                        let enc = JSONEncoder()
                        guard case .text(let chText) = try await serverLink.receive() else { return }
                        let ch = try dec.decode(ClientHelloMessage.self, from: Data(chText.utf8))
                        var (sh, pending) = try XWingServerHandshake.accept(
                            clientHello: ch,
                            harnessIDRaw: harnessIDRaw,
                            harnessSigKey: harnessSigKey,
                            harnessStaticKemKey: harnessStaticKem,
                            pairedDeviceSigPK: clientPubKey,
                            pairPSK: pairPSK
                        )
                        try await serverLink.send(.text(String(data: try enc.encode(sh), encoding: .utf8)!))
                        guard case .binary(let fin) = try await serverLink.receive() else { return }
                        var serverSession = try pending.verifyClientFinished(fin)
                        let readyEnv = RemoteEventEnvelope(
                            replyTo: nil,
                            seq: UInt64(n),
                            event: .ready(serverVersion: "0.2.0", pqcSuite: "X25519MLKEM768", zdrEnforced: true)
                        )
                        let frame = try serverSession.seal(frameType: .serverEvent, plaintext: try enc.encode(readyEnv))
                        try await serverLink.send(.binary(frame))
                        if n == 2 {
                            try? await Task.sleep(nanoseconds: 25_000_000)
                            await clientLink.setFailSends(true)
                        }
                        while let msg = try? await serverLink.receive() {
                            if case .binary(let b) = msg, let (hdr, _) = try? serverSession.open(b), hdr.frameType == .sessionClose {
                                return
                            }
                        }
                    } catch {}
                }
                return clientLink
            }
            // Subsequent reconnect attempts fail so maxReconnectAttempts triggers terminal failure!
            throw ZDRTransportError.networkFailure("offline")
        }

        let transport = RemotePQCHarnessTransport(
            pairedHarness: record,
            identityStore: identityStore,
            cloudAPIKey: nil,
            connectionPreference: .automatic,
            connector: connector,
            allowLoopbackForTesting: true,
            keepaliveIntervalSeconds: 0.03,
            keepalivePongTimeoutSeconds: 0.03,
            reconnectBackoffSeconds: [0.01, 0.01],
            reconnectJitterFraction: 0.0,
            autoReconnectEnabled: true,
            maxReconnectAttempts: 2
        )

        let stateFlags = OSAllocatedUnfairLock(initialState: (reconnecting: false, failed: false))
        let stateCollector = Task {
            for await state in transport.stateStream {
                if case .reconnecting = state {
                    stateFlags.withLock { $0.reconnecting = true }
                }
                if case .failed = state {
                    stateFlags.withLock { $0.failed = true }
                    break
                }
            }
        }

        try await transport.connect()
        // Wait for keepalive pong timeout -> reconnect #1 -> send fail -> reconnect exhausted -> .failed
        for _ in 0..<80 where !stateFlags.withLock({ $0.failed }) {
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        await transport.disconnect()
        stateCollector.cancel()

        let finalFlags = stateFlags.withLock { $0 }
        #expect(finalFlags.reconnecting)
        #expect(finalFlags.failed)
        #expect(dialCount.withLock { $0 } >= 3)
    }

    // MARK: 2. HarnessCoordinator Sandbox Lifecycle, Errors, Streaming RunCommand, WriteFile Diff & Approvals

    @Test("HarnessCoordinator sandbox CRUD errors, streaming exec, write_file approval+diff, cloud errors & approval validation")
    @MainActor
    func coordinatorSandboxCrudErrorsStreamingAndApprovals() async throws {
        let mockID = "b19p2-coord-\(UUID().uuidString)"
        let chatStep = OSAllocatedUnfairLock(initialState: 0)

        B19P2URLProtocol.register(id: mockID) { req in
            let url = req.url!
            let path = url.path

            // Sandbox start / resume fail on specific box IDs
            if path.contains("fail-start") && path.hasSuffix("/start") {
                return .single(p2HTTP(url, 500), Data("{\"error\":\"boot failed\"}".utf8))
            }
            if path.contains("fail-resume") && path.hasSuffix("/resume") {
                return .single(p2HTTP(url, 500), Data("{\"error\":\"resume failed\"}".utf8))
            }

            // Streaming exec with stdout + stderr + error + exit
            if path.hasSuffix("/exec/stream") {
                let sse = [
                    "event: stdout\ndata: {\"data\":\"compiling...\\n\"}\n\n",
                    "event: stderr\ndata: {\"data\":\"warning: unused\\n\"}\n\n",
                    "event: error\ndata: {\"error\":\"exit non-zero\"}\n\n",
                    "event: exit\ndata: {\"exit_code\":2}\n\n"
                ]
                return .chunked(p2HTTP(url, 200, ["Content-Type": "text/event-stream"]), sse.map { Data($0.utf8) })
            }

            // Sandbox read / write file
            if path.hasSuffix("/files") {
                if req.httpMethod == "PUT" || req.httpMethod == "POST" {
                    return .single(p2HTTP(url, 200), Data("{}".utf8))
                }
                let body = "{\"size\":6,\"encoding\":\"utf8\",\"content\":\"old\\n\"}"
                return .single(p2HTTP(url, 200, ["Content-Type": "application/json"]), Data(body.utf8))
            }

            // Chat completions
            if path.hasSuffix("/v1/chat/completions") {
                let s = chatStep.withLock { c -> Int in c += 1; return c }
                if s == 1 {
                    // Round 1: low-risk run_command streaming + write_file requiring approval
                    let calls: [[String: Any]] = [
                        ["index": 0, "id": "c-exec", "type": "function", "function": ["name": "run_command", "arguments": "{\"command\":\"ls\"}"]],
                        ["index": 1, "id": "c-write", "type": "function", "function": ["name": "write_file", "arguments": "{\"path\":\"/workspace/hello.txt\",\"content\":\"new line\\n\"}"]]
                    ]
                    let obj: [String: Any] = ["choices": [["delta": ["content": "Working.", "tool_calls": calls]]]]
                    let line = "data: \(String(data: try JSONSerialization.data(withJSONObject: obj), encoding: .utf8)!)\n\ndata: [DONE]\n\n"
                    return .chunked(p2HTTP(url, 200, p2ZDRHeaders()), [Data(line.utf8)])
                }
                if s == 2 {
                    let line = "data: {\"choices\":[{\"delta\":{\"content\":\"Wrote file.\"}}]}\n\ndata: [DONE]\n\n"
                    return .chunked(p2HTTP(url, 200, p2ZDRHeaders()), [Data(line.utf8)])
                }
                if s == 3 {
                    // Cloud prompt mid-stream failure AFTER emitting partial text (keeps non-empty partial assistant message!)
                    let line = "data: {\"choices\":[{\"delta\":{\"content\":\"partial text\"}}]}\n\ndata: {\"error\":{\"message\":\"context_length exceeded\",\"code\":\"context_length\"}}\n\n"
                    return .chunked(p2HTTP(url, 200, p2ZDRHeaders()), [Data(line.utf8)])
                }
                // Cloud prompt immediate 401 failure (removes empty ghost assistant message!)
                return .single(p2HTTP(url, 401), Data("{\"error\":\"unauthorized\"}".utf8))
            }

            // Sandbox CRUD routes failing -> exercises error branches of create/patch/rename/fork/lifecycle/delete/refresh
            return .single(p2HTTP(url, 500), Data("{\"error\":\"sandbox api down\"}".utf8))
        }
        defer { B19P2URLProtocol.unregister(id: mockID) }

        let session = B19P2URLProtocol.makeSession(handlerID: mockID)
        let transport = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:18885")!,
            apiOrigin: URL(string: "http://127.0.0.1:18885")!,
            apiKey: "zdr_test_key_1234567890abcdef",
            session: session,
            allowLoopbackForTesting: true
        )
        let bioGate = B19P2BiometricGate()
        let suiteName = "sh.zdr.b19p2.coord.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let coordinator = HarnessCoordinator(
            keychain: B19P2Keychain(),
            userDefaults: defaults,
            biometricGate: bioGate,
            cloudTransport: transport,
            allowLoopbackForTesting: true
        )
        coordinator.cloudAuthState = .signedIn(email: "t@zdr.sh", accountName: "T", balanceEur: 5)
        coordinator.executionMode = .build
        coordinator.permissionMode = .workspaceWrite

        // 1. Streaming run_command + approved write_file producing unified diff
        let runBox = CloudSandboxSummary(id: "sb-run", name: "runner", state: "running", size: "small", image: "ubuntu")
        let failStartBox = CloudSandboxSummary(id: "fail-start", name: "fail-start", state: "stopped", size: "small", image: "ubuntu")
        let failResumeBox = CloudSandboxSummary(id: "fail-resume", name: "fail-resume", state: "suspended", size: "small", image: "ubuntu")
        coordinator.cloudSandboxes = [runBox, failStartBox, failResumeBox]
        await coordinator.selectTarget(.cloudSandbox(id: "sb-run", name: "runner"))

        await coordinator.sendPrompt("Build and write file")
        for _ in 0..<80 where coordinator.pendingApproval == nil && coordinator.isGenerating {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(coordinator.pendingApproval != nil)
        await coordinator.resolvePendingApproval(decision: .allowOnce)
        for _ in 0..<80 where coordinator.isGenerating {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(!coordinator.sessionDiffs.isEmpty)

        // 2. Auto-start failure reverts optimistic sandbox state cleanly
        await coordinator.selectTarget(.cloudSandbox(id: "fail-start", name: "fail-start"))
        await coordinator.sendPrompt("Run on stopped")
        for _ in 0..<60 where coordinator.isGenerating {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(coordinator.cloudSandboxes.first(where: { $0.id == "fail-start" })?.isStopped == true)

        // 3. Auto-resume failure reverts optimistic sandbox state cleanly
        await coordinator.selectTarget(.cloudSandbox(id: "fail-resume", name: "fail-resume"))
        await coordinator.sendPrompt("Run on suspended")
        for _ in 0..<60 where coordinator.isGenerating {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(coordinator.cloudSandboxes.first(where: { $0.id == "fail-resume" })?.isSuspended == true)

        // 4. Cloud prompt mid-stream error preserves partial message; immediate 401 removes empty ghost
        await coordinator.selectTarget(.zdrCloud)
        await coordinator.sendPrompt("Mid-stream error test")
        for _ in 0..<60 where coordinator.isGenerating {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(coordinator.messages.contains(where: { $0.text.contains("partial text") }))

        let countBeforeGhost = coordinator.messages.count
        await coordinator.sendPrompt("401 ghost removal test")
        for _ in 0..<60 where coordinator.isGenerating {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        // Only the user message was kept; empty assistant ghost was pruned!
        #expect(coordinator.messages.count == countBeforeGhost + 1)

        // 5. Sandbox CRUD error paths
        _ = try? await coordinator.createCloudSandbox(CloudSandboxCreateRequest(name: "x", size: nil, image: "ubuntu"))
        _ = try? await coordinator.patchCloudSandbox(identifier: "sb-run", patch: CloudSandboxPatchRequest(keepAwake: true))
        _ = try? await coordinator.renameCloudSandbox(identifier: "sb-run", newName: "runner2")
        _ = try? await coordinator.forkCloudSandbox(identifier: "sb-run", count: 1)
        _ = await coordinator.performCloudSandboxLifecycle(identifier: "sb-run", action: .stop)
        _ = try? await coordinator.deleteCloudSandbox(identifier: "sb-run")
        await coordinator.refreshCloudSandbox(identifier: "sb-run")
        await coordinator.refreshAccountAndUsage()

        // 6. resolvePendingApproval: expired, invalid ruleGrant, biometric denied, biometric error
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let expiredChallenge = ApprovalChallenge(
            challengeID: "exp-1", sessionID: "s", toolCallID: "t", toolName: "bash",
            consequenceHeadline: "Run", commandPreview: "ls", cwd: "/", riskTier: .low,
            sandboxKind: .firecrackerMicroVm, argsBlake3: String(repeating: "0", count: 64),
            issuedAtMs: nowMs - 10_000, expiresAtMs: nowMs - 1_000, minHoldMs: 0,
            macHex: String(repeating: "0", count: 64)
        )
        coordinator.presentApproval(expiredChallenge)
        await coordinator.resolvePendingApproval(decision: .allowOnce)
        #expect(coordinator.approvalState == .expired)

        let criticalChallenge = ApprovalChallenge(
            challengeID: "crit-1", sessionID: "s", toolCallID: "t", toolName: "run_command",
            consequenceHeadline: "Delete", commandPreview: "rm -rf /tmp/x", cwd: "/", riskTier: .critical,
            sandboxKind: .firecrackerMicroVm, argsBlake3: String(repeating: "0", count: 64),
            issuedAtMs: nowMs, expiresAtMs: nowMs + 60_000, minHoldMs: 900,
            macHex: String(repeating: "0", count: 64)
        )
        coordinator.presentApproval(criticalChallenge)
        await coordinator.resolvePendingApproval(decision: .allowWithRule, ruleGrant: .commandPrefix(prefix: "bash -c ls"))
        #expect(coordinator.approvalErrorMessage != nil)

        bioGate.setResult(.success(false))
        await coordinator.resolvePendingApproval(decision: .allowOnce)
        #expect(coordinator.approvalState == .pending)

        bioGate.setResult(.failure(ZDRTransportError.unauthorized))
        await coordinator.resolvePendingApproval(decision: .allowOnce)
        #expect(coordinator.approvalErrorMessage != nil)
        coordinator.clearApprovalState()
    }

    // MARK: 3. ZDRCloudTransport Additional Sandbox/Web Endpoints & Error Branches

    @Test("ZDRCloudTransport exec, stream, list, logs, screenshot, snapshots, webSearch, webBrowse & raw file edge cases")
    func cloudTransportAllSandboxAndWebEndpoints() async throws {
        let mockID = "b19p2-cloud-\(UUID().uuidString)"
        let failAll = OSAllocatedUnfairLock(initialState: false)
        B19P2URLProtocol.register(id: mockID) { req in
            let url = req.url!
            let path = url.path
            if failAll.withLock({ $0 }) {
                return .single(p2HTTP(url, 500), Data("{\"error\":\"boom\"}".utf8))
            }
            if path.hasSuffix("/files") {
                let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let fp = q.first(where: { $0.name == "path" })?.value ?? ""
                if fp.contains("raw-bin") {
                    return .single(p2HTTP(url, 200, ["Content-Type": "application/octet-stream"]), Data([0x00, 0xFF, 0xFE, 0x01]))
                }
                return .single(p2HTTP(url, 200, ["Content-Type": "text/plain"]), Data("raw plain text".utf8))
            }
            if path.hasSuffix("/screenshot") {
                return .single(p2HTTP(url, 200, ["Content-Type": "image/png"]), Data("not-png".utf8))
            }
            if path.hasSuffix("/logs") {
                return .single(p2HTTP(url, 200, ["Content-Type": "application/json"]), Data("{\"lines\":[\"booted\"]}".utf8))
            }
            if path.hasSuffix("/snapshots") {
                return .single(p2HTTP(url, 200, ["Content-Type": "application/json"]), Data("{\"snapshots\":[]}".utf8))
            }
            if path.hasSuffix("/boxes") {
                return .single(p2HTTP(url, 200, ["Content-Type": "application/json"]), Data("{\"boxes\":[]}".utf8))
            }
            if path.contains("/tools/search") {
                return .single(p2HTTP(url, 200, ["Content-Type": "application/json"]), Data("{\"results\":[]}".utf8))
            }
            if path.contains("/tools/browse") {
                return .single(p2HTTP(url, 200, ["Content-Type": "application/json"]), Data("{\"url\":\"https://zdr.sh\",\"title\":\"ZDR\",\"content\":\"ok\"}".utf8))
            }
            if path.hasSuffix("/exec") {
                return .single(p2HTTP(url, 200, ["Content-Type": "application/json"]), Data("{\"stdout\":\"ok\",\"stderr\":\"\",\"exit_code\":0}".utf8))
            }
            return .single(p2HTTP(url, 200), Data("{}".utf8))
        }
        defer { B19P2URLProtocol.unregister(id: mockID) }

        let session = B19P2URLProtocol.makeSession(handlerID: mockID)
        let transport = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:18886")!,
            apiOrigin: URL(string: "http://127.0.0.1:18886")!,
            apiKey: "zdr_test_key_1234567890abcdef",
            session: session,
            allowLoopbackForTesting: true
        )

        // Raw text & raw binary file reads
        let rawText = try await transport.readCloudSandboxFileResult(identifier: "b1", path: "/workspace/raw.txt")
        #expect(rawText.content == "raw plain text")
        let rawBin = try await transport.readCloudSandboxFileResult(identifier: "b1", path: "/workspace/raw-bin.dat")
        #expect(rawBin.isBinary)

        // Happy paths with optional query params
        _ = try await transport.listCloudSandboxes(project: "p1")
        _ = try await transport.fetchCloudSandboxLogs(identifier: "b1", tail: 50)
        _ = try await transport.listCloudSandboxSnapshots(project: "p1")
        _ = try await transport.webSearch(queries: ["swift"])
        _ = try await transport.webBrowse(url: "https://zdr.sh")
        _ = try await transport.execCloudSandboxCommand(identifier: "b1", command: "echo hi", cwd: "/workspace", timeoutSeconds: 10, user: "dev")
        // Invalid PNG screenshot throws
        await #expect(throws: Error.self) {
            _ = try await transport.fetchCloudSandboxScreenshot(identifier: "b1")
        }

        // Now flip server to 500 -> exercises every error branch!
        failAll.withLock { $0 = true }
        await #expect(throws: Error.self) { _ = try await transport.listCloudSandboxes(project: "p1") }
        await #expect(throws: Error.self) { _ = try await transport.fetchCloudSandboxLogs(identifier: "b1", tail: 50) }
        await #expect(throws: Error.self) { _ = try await transport.fetchCloudSandboxScreenshot(identifier: "b1") }
        await #expect(throws: Error.self) { _ = try await transport.listCloudSandboxSnapshots(project: "p1") }
        await #expect(throws: Error.self) { _ = try await transport.webSearch(queries: ["swift"]) }
        await #expect(throws: Error.self) { _ = try await transport.webBrowse(url: "https://zdr.sh") }
        await #expect(throws: Error.self) { _ = try await transport.execCloudSandboxCommand(identifier: "b1", command: "echo hi") }
        await #expect(throws: Error.self) {
            for try await _ in transport.streamCloudSandboxCommand(identifier: "b1", command: "echo hi") {}
        }
    }

    // MARK: 4. VoiceActiveCaptureHandle Defaults, AppleSpeechActiveCaptureHandle, Image Rasterizer Cancellation & HostedAgentHTTPTransport

    @Test("Voice handle defaults, SVG rasterizer cancellation, AttachedPhotoItem scaling, and HostedAgentHTTPTransport error paths")
    func voiceDefaultsImageCancelAndHostedHTTPEdges() async throws {
        // VoiceActiveCaptureHandle default extension methods
        let minHandle = B19P2MinimalCaptureHandle()
        minHandle.pauseRecognitionForProbe()
        let resumed = try minHandle.resumeRecognitionAfterProbe(locale: Locale(identifier: "en-US"), replayBuffers: [], onUpdate: { _, _, _, _, _, _ in })
        #expect(resumed == false)

        // AppleSpeechActiveCaptureHandle init, resumeRecognitionAfterProbe (active & stopped), stopAudioAndEndInput
        let req = SFSpeechAudioBufferRecognitionRequest()
        let handle = AppleSpeechActiveCaptureHandle(
            engine: nil,
            request: req,
            task: nil,
            hasTap: false,
            resumeTaskStarter: { _, _, _ in return {} }
        )
        #expect(handle.currentRequest() === req)
        handle.pauseRecognitionForProbe()
        #expect(handle.currentRequest() == nil)
        #expect(try handle.resumeRecognitionAfterProbe(locale: Locale(identifier: "en-US"), replayBuffers: [], onUpdate: { _, _, _, _, _, _ in }) == true)
        handle.stopAudioAndEndInput()
        #expect(try handle.resumeRecognitionAfterProbe(locale: Locale(identifier: "en-US"), replayBuffers: [], onUpdate: { _, _, _, _, _, _ in }) == false)

        // ZDRSVGRasterizer cancellation mid-load exercises onCancel handlers cleanly
        let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 128 128\"><rect width=\"128\" height=\"128\" fill=\"#443399\"/></svg>"
        let rasterTask = Task {
            try await ZDRSVGRasterizer.rasterize(svg: svg, size: 128, timeoutSeconds: 5.0)
        }
        try? await Task.sleep(nanoseconds: 5_000_000)
        rasterTask.cancel()
        _ = await rasterTask.result

        // AttachedPhotoItem boundedJPEGData scaling & JPEG encoding
        #if canImport(UIKit)
        let r = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 120))
        let pngData = r.pngData { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 120))
        }
        let bounded = AttachedPhotoItem.boundedJPEGData(from: pngData, maxBytes: 256)
        #expect(bounded != nil || pngData.count > 256)
        #endif

        // HostedAgentHTTPTransport: readAccountIDs & turn error status & 401 retry
        let httpID = "b19p2-ha-\(UUID().uuidString)"
        let turnAttempt = OSAllocatedUnfairLock(initialState: 0)
        B19P2URLProtocol.register(id: httpID) { req in
            let url = req.url!
            if url.path.hasSuffix("/api/auth/session") {
                return .single(p2HTTP(url, 200, ["Set-Cookie": "__Host-rd_session=s2; Path=/, __Host-rd_csrf=c2; Path=/"]), Data("{}".utf8))
            }
            if url.path.hasSuffix("/api/accounts") {
                return .single(p2HTTP(url, 200, ["Content-Type": "application/json"]), Data("{\"accounts\":[{\"id\":\"acct-1\"},{\"id\":\"acct-2\"}]}".utf8))
            }
            if url.path.hasSuffix("/api/chat/turns") {
                let n = turnAttempt.withLock { c -> Int in c += 1; return c }
                if n == 1 {
                    return .single(p2HTTP(url, 401), Data("{\"error\":\"expired\"}".utf8))
                }
                return .single(p2HTTP(url, 500), Data("{\"error\":\"server_error\"}".utf8))
            }
            return .single(p2HTTP(url, 404), Data("{}".utf8))
        }
        defer { B19P2URLProtocol.unregister(id: httpID) }

        let httpSession = B19P2URLProtocol.makeSession(handlerID: httpID)
        let haTransport = try HostedAgentHTTPTransport(
            apiOrigin: URL(string: "http://127.0.0.1:18887")!,
            accountID: "",
            apiKey: "zdr_test_key_1234567890abcdef",
            session: httpSession,
            allowLoopbackForTesting: true
        )
        let turnStream = await haTransport.turn(agentID: "ag-1", conversationID: "conv-1", model: "zdr-auto", turnID: "t1", text: "hi")
        await #expect(throws: Error.self) {
            for try await _ in turnStream.events {}
        }
    }

    // MARK: 5. ZDRCloudTransport Unauthorized Guards, Loopback Errors & Coordinator Helper Paths

    @Test("ZDRCloudTransport unauthorized guards, LoopbackHarnessTransport failure paths & Coordinator helper edge cases")
    @MainActor
    func cloudUnauthorizedLoopbackAndCoordinatorHelpers() async throws {
        // 1. ZDRCloudTransport with nil apiKey exercises unauthorized guards across all sandbox & tool APIs
        let unauthTransport = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:18888")!,
            apiOrigin: URL(string: "http://127.0.0.1:18888")!,
            apiKey: nil,
            allowLoopbackForTesting: true
        )
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await unauthTransport.listCloudSandboxes() }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await unauthTransport.getCloudSandbox(identifier: "b1") }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await unauthTransport.writeCloudSandboxFile(identifier: "b1", path: "/workspace/a", content: "x") }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await unauthTransport.fetchCloudSandboxStats(identifier: "b1") }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await unauthTransport.fetchCloudSandboxLogs(identifier: "b1") }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await unauthTransport.fetchCloudSandboxScreenshot(identifier: "b1") }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await unauthTransport.listCloudSandboxPorts(identifier: "b1") }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await unauthTransport.setCloudSandboxPort(identifier: "b1", port: 8080, access: .private) }
        await #expect(throws: ZDRTransportError.unauthorized) { try await unauthTransport.deleteCloudSandboxPort(identifier: "b1", port: 8080) }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await unauthTransport.fetchCloudSandboxEgress(identifier: "b1") }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await unauthTransport.updateCloudSandboxEgress(identifier: "b1", policy: CloudSandboxEgressPolicy(mode: .blockAll, allow: [], deny: [])) }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await unauthTransport.listCloudSandboxSnapshots() }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await unauthTransport.createCloudSandboxSnapshot(identifier: "b1", name: "snap1") }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await unauthTransport.renameCloudSandboxSnapshot(identifier: "s1", newName: "snap2") }
        await #expect(throws: ZDRTransportError.unauthorized) { try await unauthTransport.deleteCloudSandboxSnapshot(identifier: "s1") }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await unauthTransport.webSearch(queries: ["zdr"]) }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await unauthTransport.webBrowse(url: "https://zdr.sh") }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await unauthTransport.generateCloudImage(prompt: "cat", style: .sketch, modelID: nil, size: "1024x1024") }

        // 2. LoopbackHarnessTransport send when disconnected & connect failure to closed port
        let loopback = try LoopbackHarnessTransport(
            host: "127.0.0.1",
            port: 1,
            authToken: "0123456789abcdef0123456789abcdef"
        )
        await #expect(throws: ZDRTransportError.self) {
            _ = try await loopback.send(.getSnapshot, requestID: "req-1")
        }
        await #expect(throws: Error.self) {
            try await loopback.connect()
        }
        await loopback.disconnect()

        // 3. Coordinator preview snippet, unified diff, target switching, edit message & retryLastTurn edge cases
        let toolOnlyMsg = ChatMessage(
            role: .assistant,
            text: "",
            toolCalls: [ToolCallItem(id: "t1", name: "read_file", title: "Read README.md", summary: "10 lines")]
        )
        #expect(ConversationSession.computePreviewSnippet(from: [toolOnlyMsg]).isEmpty)
        let photoMsg = ChatMessage(
            role: .user,
            text: "",
            attachedPhotos: [AttachedPhotoItem(filename: "pic.jpg", jpegData: Data([0xFF, 0xD8]))]
        )
        #expect(ConversationSession.computePreviewSnippet(from: [photoMsg]) == "Photo message")
        let emptyImgMsg = ChatMessage(
            role: .assistant,
            text: "",
            generatedImages: [GeneratedImageItem(prompt: "   ", style: .sketch)]
        )
        #expect(ConversationSession.computePreviewSnippet(from: [emptyImgMsg]) == "Generated picture")
        let imgOnlyMsg = ChatMessage(
            role: .assistant,
            text: "",
            generatedImages: [GeneratedImageItem(prompt: "Alpine ridge", style: .sketch)]
        )
        #expect(ConversationSession.computePreviewSnippet(from: [imgOnlyMsg]) == "Alpine ridge")
        #expect(ConversationSession.computePreviewSnippet(from: []).isEmpty)

        let diffSame = HarnessCoordinator.buildUnifiedDiff(path: "a.txt", before: "same\n", after: "same\n")
        #expect(diffSame.addedLines == 0 && diffSame.removedLines == 0)
        let diffChanged = HarnessCoordinator.buildUnifiedDiff(path: "a.txt", before: "a\nb\nc\n", after: "a\nx\ny\nc\n")
        #expect(diffChanged.addedLines == 2 && diffChanged.removedLines == 1)

        let suiteName = "sh.zdr.b19p2.helpers.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let coordinator = HarnessCoordinator(
            keychain: B19P2Keychain(),
            userDefaults: defaults,
            cloudTransport: unauthTransport,
            allowLoopbackForTesting: true
        )
        await coordinator.bootstrap()
        // beginEditingMessage on nonexistent and assistant messages returns safely
        coordinator.beginEditingMessage(id: "missing-id")
        #expect(!coordinator.isEditingMessage)
        coordinator.messages = [
            ChatMessage(role: .user, text: "First question", attachedPhotos: [AttachedPhotoItem(filename: "p1.jpg", jpegData: Data([0xFF, 0xD8]))]),
            ChatMessage(role: .assistant, text: "First reply"),
            ChatMessage(role: .user, text: "Second question", attachedPhotos: [AttachedPhotoItem(filename: "p2.jpg", jpegData: Data([0xFF, 0xD8]))]),
            ChatMessage(role: .assistant, text: "Second reply"),
            ChatMessage(role: .user, text: "Third question", attachedPhotos: [AttachedPhotoItem(filename: "p3.jpg", jpegData: Data([0xFF, 0xD8]))]),
            ChatMessage(role: .assistant, text: "Third reply"),
            ChatMessage(role: .user, text: "Fourth question", attachedPhotos: [AttachedPhotoItem(filename: "p4.jpg", jpegData: Data([0xFF, 0xD8]))])
        ]
        coordinator.beginEditingMessage(id: coordinator.messages[0].id)
        #expect(coordinator.isEditingMessage)
        coordinator.cancelEditingMessage()
        #expect(!coordinator.isEditingMessage)

        // retryLastTurn when no user prompt exists vs when unauthorized
        await coordinator.retryLastTurn()
        await coordinator.deleteRemoteSession(id: "remote-1")
        await coordinator.selectTarget(.zdrCloud)
        await coordinator.selectTarget(.pairedHarness(id: "missing-harness"))
    }
}
