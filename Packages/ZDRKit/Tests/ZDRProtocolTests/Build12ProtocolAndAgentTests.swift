import CryptoKit
import Foundation
import Network
import Testing
import ZDRCrypto
@testable import ZDRProtocol

// MARK: - Build 12 Mock Infrastructure

private final class Build12URLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]

    static func register(id: String, handler: @escaping Handler) {
        lock.lock()
        handlers[id] = handler
        lock.unlock()
    }

    static func unregister(id: String) {
        lock.lock()
        handlers.removeValue(forKey: id)
        lock.unlock()
    }

    static func makeSession(handlerID: String) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [Build12URLProtocol.self]
        cfg.httpAdditionalHeaders = ["X-Build12-Mock-ID": handlerID]
        return URLSession(configuration: cfg, delegate: ZDRRedirectBlockingDelegate(), delegateQueue: nil)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handlerID = request.value(forHTTPHeaderField: "X-Build12-Mock-ID") ?? ""
        Self.lock.lock()
        let handler = Self.handlers[handlerID]
        Self.lock.unlock()

        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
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

private func readRequestBody(_ request: URLRequest) -> Data {
    if let body = request.httpBody {
        return body
    }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    let bufSize = 4096
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufSize)
    defer { buffer.deallocate() }
    while stream.hasBytesAvailable {
        let read = stream.read(buffer, maxLength: bufSize)
        if read <= 0 { break }
        data.append(buffer, count: read)
    }
    return data
}

private final class Build12AtomicInt: @unchecked Sendable {
    private let lock = NSLock()
    private var val: Int
    init(_ initial: Int = 0) { self.val = initial }
    @discardableResult
    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        val += 1
        return val
    }
    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return val
    }
}

private final class Build12Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T
    init(_ initial: T) { self.storage = initial }
    var value: T {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
    func update(_ body: (inout T) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        body(&storage)
    }
}

private actor Build12MemorySocket: RemoteWebSocketLink {
    private weak var peer: Build12MemorySocket?
    private var queue: [RemoteSocketMessage] = []
    private var waiters: [CheckedContinuation<RemoteSocketMessage, Error>] = []
    private var closed = false

    static func makePair() async -> (Build12MemorySocket, Build12MemorySocket) {
        let a = Build12MemorySocket()
        let b = Build12MemorySocket()
        await a.attach(peer: b)
        await b.attach(peer: a)
        return (a, b)
    }

    private func attach(peer: Build12MemorySocket) {
        self.peer = peer
    }

    func send(_ message: RemoteSocketMessage) async throws {
        guard !closed, let peer else { throw ZDRTransportError.notConnected }
        await peer.deliver(message)
    }

    func receive() async throws -> RemoteSocketMessage {
        if !queue.isEmpty {
            return queue.removeFirst()
        }
        if closed {
            throw ZDRTransportError.notConnected
        }
        return try await withCheckedThrowingContinuation { cont in
            waiters.append(cont)
        }
    }

    func close() async {
        guard !closed else { return }
        closed = true
        let pending = waiters
        waiters.removeAll()
        for w in pending {
            w.resume(throwing: ZDRTransportError.notConnected)
        }
        if let peer {
            self.peer = nil
            await peer.close()
        }
    }

    private func deliver(_ message: RemoteSocketMessage) {
        guard !closed else { return }
        if !waiters.isEmpty {
            let w = waiters.removeFirst()
            w.resume(returning: message)
        } else {
            queue.append(message)
        }
    }
}

private struct Build12ClosureConnector: RemoteWebSocketConnector, Sendable {
    let handler: @Sendable (RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink
    func connect(to candidate: RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink {
        try await handler(candidate)
    }
}

private actor Build12MockHarnessTransport: HarnessTransport {
    nonisolated let mode: HarnessTransportMode
    nonisolated let stateStream: AsyncStream<TransportConnectionState>
    nonisolated let eventStream: AsyncThrowingStream<ServerEvent, Error>

    private let stateCont: AsyncStream<TransportConnectionState>.Continuation
    private let eventCont: AsyncThrowingStream<ServerEvent, Error>.Continuation
    private var recordedCommands: [ClientCommand] = []
    private let responder: @Sendable (ClientCommand) async throws -> ServerEvent

    init(
        mode: HarnessTransportMode = .remoteLAN(harnessID: "hns-mock", endpoint: "192.168.1.42:47832"),
        responder: @escaping @Sendable (ClientCommand) async throws -> ServerEvent
    ) {
        self.mode = mode
        self.responder = responder
        let (s, sc) = AsyncStream<TransportConnectionState>.makeStream()
        let (e, ec) = AsyncThrowingStream<ServerEvent, Error>.makeStream()
        self.stateStream = s
        self.stateCont = sc
        self.eventStream = e
        self.eventCont = ec
    }

    func connect() async throws {
        stateCont.yield(.connected(serverVersion: "0.13.0", zdrEnforced: true))
    }

    func disconnect() async {
        stateCont.yield(.disconnected)
        stateCont.finish()
        eventCont.finish()
    }

    func send(_ command: ClientCommand, requestID: String) async throws -> ServerEvent {
        recordedCommands.append(command)
        return try await responder(command)
    }

    func commands() -> [ClientCommand] {
        recordedCommands
    }
}

private struct Build12MockBiometricGate: BiometricAuthenticating, Sendable {
    let result: Result<Bool, Error>
    let calls = Build12AtomicInt(0)
    func confirmHighRiskApproval(reason: String) async throws -> Bool {
        calls.increment()
        return try result.get()
    }
}

private struct Build12ServerFixture: Sendable {
    let harnessIDRaw: Data
    let harnessID: String
    let sigPriv: MLDSA65.PrivateKey
    let kemPriv: XWingKeypair
    let pairPSK: Data
    let identityStore: DeviceIdentityStore
    let clientIdentity: any DeviceSigningIdentity
    let pairedRecord: PairedHarnessRecord

    static func make(lanHint: String? = "192.168.1.42:47832", relayBound: Bool = true) async throws -> Build12ServerFixture {
        let keychain = InMemoryKeychainStorage()
        let idStore = DeviceIdentityStore(keychain: keychain)
        let clientID = try await idStore.loadOrCreateIdentity()
        let harnessIDRaw = Data(0x20..<0x30)
        let sigPriv = try MLDSA65.PrivateKey()
        let kemPriv = try XWingKeypair()
        let psk = try zdrRandomBytes(count: 32)
        let record = PairedHarnessRecord(
            harnessIDRaw: harnessIDRaw,
            displayName: "b12-mac",
            harnessSigPK: sigPriv.publicKey.rawRepresentation,
            harnessStaticKemPK: kemPriv.publicKeyRaw,
            pairPSK: psk,
            lanHint: lanHint,
            relayAccountBound: relayBound,
            pairedAtMs: 1_796_600_000_000
        )
        return Build12ServerFixture(
            harnessIDRaw: harnessIDRaw,
            harnessID: record.harnessID,
            sigPriv: sigPriv,
            kemPriv: kemPriv,
            pairPSK: psk,
            identityStore: idStore,
            clientIdentity: clientID,
            pairedRecord: record
        )
    }

    func performHandshake(
        on serverLink: any RemoteWebSocketLink,
        readySeq: UInt64? = nil
    ) async throws -> XWingSession {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        guard case .text(let helloStr) = try await serverLink.receive() else {
            throw ZDRTransportError.protocolViolation
        }
        let clientHello = try decoder.decode(ClientHelloMessage.self, from: Data(helloStr.utf8))
        var (serverHello, serverSess) = try XWingServerHandshake.accept(
            clientHello: clientHello,
            harnessIDRaw: harnessIDRaw,
            harnessSigKey: sigPriv,
            harnessStaticKemKey: kemPriv,
            pairedDeviceSigPK: try MLDSA65.PublicKey(rawRepresentation: clientIdentity.publicKeyRaw),
            pairPSK: pairPSK
        )
        let shJSON = String(decoding: try encoder.encode(serverHello), as: UTF8.self)
        try await serverLink.send(.text(shJSON))

        guard case .binary(let cfData) = try await serverLink.receive() else {
            throw ZDRTransportError.protocolViolation
        }
        var activeSess = try serverSess.verifyClientFinished(cfData)

        let readyEnv = RemoteEventEnvelope(
            replyTo: nil,
            seq: readySeq,
            event: .ready(serverVersion: "0.13.0", pqcSuite: "xwing", zdrEnforced: true)
        )
        let readyFrame = try activeSess.seal(frameType: .serverEvent, plaintext: try encoder.encode(readyEnv))
        try await serverLink.send(.binary(readyFrame))
        return activeSess
    }
}

// MARK: - Test Suite

@Suite("Build 12: Protocol Parity, Anonymous Relay, Bonjour, Cloud Sandboxes & Remote Agent")
struct Build12ProtocolAndAgentTests {

    // MARK: 1. WireTypes: TranscriptItem, ActiveTurnSnapshot, ClientCommand, H10 Rules, Cloud Types

    @Test("TranscriptItem decodes error, severity, seq, and resilient unknown fallback without crashing")
    func transcriptItemErrorAndUnknownFallback() throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()

        let v12ErrorJSON = """
        {"kind":"error","seq":42,"title":"Command blocked","text":"Policy denied write","ts_ms":1700000000000}
        """
        let decodedErr = try decoder.decode(TranscriptItem.self, from: Data(v12ErrorJSON.utf8))
        #expect(decodedErr == .notice(title: "Command blocked", text: "Policy denied write", tsMs: 1_700_000_000_000, severity: "error", seq: 42))
        #expect(decodedErr.seq == 42)

        let minimalErrJSON = """
        {"kind":"error","text":"Timeout"}
        """
        let decodedMinimal = try decoder.decode(TranscriptItem.self, from: Data(minimalErrJSON.utf8))
        #expect(decodedMinimal == .notice(title: "Error", text: "Timeout", tsMs: 0, severity: "error", seq: nil))

        let v13NoticeJSON = """
        {"kind":"notice","seq":43,"severity":"warning","title":"Rate limit","text":"Slowing down","ts_ms":1700000001000}
        """
        let decodedNotice = try decoder.decode(TranscriptItem.self, from: Data(v13NoticeJSON.utf8))
        #expect(decodedNotice == .notice(title: "Rate limit", text: "Slowing down", tsMs: 1_700_000_001_000, severity: "warning", seq: 43))
        let reencodedNotice = try decoder.decode(TranscriptItem.self, from: try encoder.encode(decodedNotice))
        #expect(reencodedNotice == decodedNotice)

        let futureUnknownJSON = """
        {"kind":"future-artifact-card","seq":99,"ts_ms":1700000002000,"extra":{"foo":"bar"}}
        """
        let decodedUnknown = try decoder.decode(TranscriptItem.self, from: Data(futureUnknownJSON.utf8))
        #expect(decodedUnknown == .unknown(kind: "future-artifact-card", tsMs: 1_700_000_002_000, seq: 99))
        #expect(decodedUnknown.seq == 99)
        let reencodedUnknown = try decoder.decode(TranscriptItem.self, from: try encoder.encode(decodedUnknown))
        #expect(reencodedUnknown == decodedUnknown)

        let userWithSeq = TranscriptItem.user(text: "Hi", attachments: ["a.swift"], tsMs: 10, seq: 1)
        let asstWithSeq = TranscriptItem.assistant(model: "m", reasoning: "r", text: "ok", tsMs: 20, seq: 2)
        let toolWithSeq = TranscriptItem.tool(
            callID: "c1", name: "read", arguments: .object(["path": .string("a.swift")]),
            sandbox: .readOnlyVfs, output: "out", isError: false, durationMs: 5, diff: nil, tsMs: 30, seq: 3
        )
        #expect(userWithSeq.seq == 1)
        #expect(asstWithSeq.seq == 2)
        #expect(toolWithSeq.seq == 3)
        for item in [userWithSeq, asstWithSeq, toolWithSeq] {
            #expect(try decoder.decode(TranscriptItem.self, from: try encoder.encode(item)) == item)
        }
    }

    @Test("RemoteEventEnvelope seq, ActiveSessionSnapshot activeTurn/lastEventSeq/lastTurnEndReason, and ClientCommand extensions")
    func envelopeSnapshotAndNewCommands() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        let envWithSeq = RemoteEventEnvelope(replyTo: "req-1", seq: 77, event: .workspaceFiles(files: ["Sources/App.swift"]))
        let decodedEnv = try decoder.decode(RemoteEventEnvelope.self, from: try encoder.encode(envWithSeq))
        #expect(decodedEnv == envWithSeq)
        #expect(decodedEnv.seq == 77)

        let envNoSeq = try decoder.decode(RemoteEventEnvelope.self, from: Data(#"{"event":{"kind":"workspace-files","files":[]}}"#.utf8))
        #expect(envNoSeq.seq == nil)

        // ActiveSessionSnapshot with active_turn, last_event_seq, and both string & tagged object last_turn_end_reason
        let activeJSON = """
        {
          "id": "session-b12",
          "title": "Mid-turn recovery",
          "cwd": "/repo",
          "model": "deepseek-v4.1-flash",
          "last_event_seq": 120,
          "last_turn_end_reason": {"kind": "aborted", "reason": "user canceled"},
          "active_turn": {
            "turn_id": "turn-9",
            "mode": "plan",
            "model": "glm-5.3",
            "text": "Partial answer",
            "reasoning": "Inspecting files",
            "status": "Analyzing",
            "started_at_ms": 1700000000000,
            "tool_calls": [
              {
                "call_id": "tc-1",
                "name": "read_file",
                "arguments": {"path": "Package.swift"},
                "sandbox": "read-only-vfs",
                "output": "swift-tools-version: 6.0",
                "is_running": false,
                "is_error": false,
                "duration_ms": 12
              }
            ]
          }
        }
        """
        let snap = try decoder.decode(ActiveSessionSnapshot.self, from: Data(activeJSON.utf8))
        #expect(snap.lastEventSeq == 120)
        #expect(snap.lastTurnEndReason == "aborted: user canceled")
        #expect(snap.activeTurn?.turnID == "turn-9")
        #expect(snap.activeTurn?.toolCalls.count == 1)
        #expect(snap.activeTurn?.toolCalls.first?.id == "tc-1")

        // Verify all tagged TurnEndReason shapes + string shape decode cleanly
        let reasonCases: [(String, String)] = [
            (#""completed""#, "completed"),
            (#"{"kind":"completed"}"#, "completed"),
            (#"{"kind":"blocked","reason":"policy"}"#, "blocked: policy"),
            (#"{"kind":"error","message":"timeout"}"#, "error: timeout"),
            (#"{"kind":"max-tokens"}"#, "max-tokens"),
            (#"{"kind":"interrupted"}"#, "interrupted"),
            (#"{"kind":"forked"}"#, "forked")
        ]
        for (rawReason, expected) in reasonCases {
            let json = #"{"id":"s1","title":"T","cwd":"/r","model":"m","last_turn_end_reason":\#(rawReason)}"#
            let decoded = try decoder.decode(ActiveSessionSnapshot.self, from: Data(json.utf8))
            #expect(decoded.lastTurnEndReason == expected)
        }

        // New ClientCommand cases round-trip + validateBounds
        let img = WireImageAttachment(mediaType: "image/jpeg", dataBase64: "AA==", filename: "shot.jpg")
        let validCommands: [ClientCommand] = [
            .editMessage(sessionID: "session-1", messageIndex: 0, newText: "Updated prompt"),
            .regenerateTurn(sessionID: "session-1"),
            .deleteSession(sessionID: "session-1"),
            .renameSession(sessionID: "session-1", title: "New title"),
            .resumeFromSeq(lastSeq: 42),
            .getGitDiff(sessionID: "session-1"),
            .submitPrompt(sessionID: "session-1", prompt: "Look", attachments: [], imageAttachments: [img])
        ]
        for cmd in validCommands {
            try cmd.validateBounds()
            let encoded = try encoder.encode(cmd)
            let decoded = try decoder.decode(ClientCommand.self, from: encoded)
            #expect(decoded == cmd)
        }

        // Verify submitPrompt omits `image_attachments` when nil or empty (v0.12.x compatibility!)
        let noImagesData = try encoder.encode(ClientCommand.submitPrompt(sessionID: "session-1", prompt: "Hi", attachments: []))
        let noImagesStr = String(decoding: noImagesData, as: UTF8.self)
        #expect(!noImagesStr.contains("image_attachments"))

        let emptyImagesData = try encoder.encode(ClientCommand.submitPrompt(sessionID: "session-1", prompt: "Hi", attachments: [], imageAttachments: []))
        #expect(!String(decoding: emptyImagesData, as: UTF8.self).contains("image_attachments"))

        let withImageData = try encoder.encode(ClientCommand.submitPrompt(sessionID: "session-1", prompt: "Hi", attachments: [], imageAttachments: [img]))
        #expect(String(decoding: withImageData, as: UTF8.self).contains("image_attachments"))

        // Bounds errors on new commands
        let invalidCommands: [ClientCommand] = [
            .editMessage(sessionID: "bad/id", messageIndex: 0, newText: "x"),
            .editMessage(sessionID: "session-1", messageIndex: -1, newText: "x"),
            .editMessage(sessionID: "session-1", messageIndex: 0, newText: "   "),
            .editMessage(sessionID: "session-1", messageIndex: 0, newText: String(repeating: "a", count: 256 * 1024 + 1)),
            .regenerateTurn(sessionID: "bad/id"),
            .deleteSession(sessionID: "bad/id"),
            .getGitDiff(sessionID: "bad/id"),
            .renameSession(sessionID: "bad/id", title: "ok"),
            .renameSession(sessionID: "session-1", title: "   "),
            .renameSession(sessionID: "session-1", title: String(repeating: "t", count: 300)),
            .submitPrompt(sessionID: "session-1", prompt: "hi", attachments: [], imageAttachments: Array(repeating: img, count: 33))
        ]
        for bad in invalidCommands {
            #expect(throws: WireValidationError.self) {
                try bad.validateBounds()
            }
        }
    }

    @Test("ApprovalRuleGrant H10 blocks mcpfs_invoke, mcp_/plugin_ toolOnly, and all shell/interpreter commandPrefix grants")
    func approvalRuleGrantH10Restrictions() throws {
        func makeChallenge(tool: String, command: String, risk: RiskTier = .low) -> ApprovalChallenge {
            ApprovalChallenge(
                challengeID: "appr-h10",
                sessionID: "session-1",
                toolCallID: "call-1",
                toolName: tool,
                consequenceHeadline: "Test action",
                commandPreview: command,
                cwd: "/repo",
                riskTier: risk,
                sandboxKind: .seatbeltOrLandlock,
                argsBlake3: "aaaa",
                issuedAtMs: 1000,
                expiresAtMs: 999_999_999_999,
                minHoldMs: 0,
                macHex: "bbbb"
            )
        }

        // Plugin & MCP toolOnly restrictions
        for blockedTool in ["mcpfs_invoke", "mcp_github_issue", "plugin_custom_exec", "shell", "exec", "bash", ""] {
            #expect(ApprovalRuleGrant.isForbiddenToolOnlyName(blockedTool))
            let challenge = makeChallenge(tool: blockedTool.isEmpty ? "read" : blockedTool, command: "run")
            #expect(throws: WireValidationError.self) {
                try ApprovalRuleGrant.toolOnly(toolName: blockedTool).validate(for: challenge)
            }
        }
        #expect(!makeChallenge(tool: "mcpfs_invoke", command: "x").allowsRuleGrant)
        #expect(!makeChallenge(tool: "mcp_slack", command: "x").allowsRuleGrant)
        #expect(!makeChallenge(tool: "plugin_foo", command: "x").allowsRuleGrant)
        #expect(makeChallenge(tool: "read", command: "x").allowsRuleGrant)

        // All 11 H10 shells/interpreters (including absolute paths and env wrappers) must be blocked
        let forbiddenInterpreters = [
            "bash -c echo",
            "/bin/sh script.sh",
            "zsh -c ls",
            "python app.py",
            "/usr/bin/python3 -c print(1)",
            "FOO=1 env -S node index.js",
            "ruby run.rb",
            "perl -e 1",
            "php artisan",
            "swift test",
            "osascript -e beep"
        ]
        for cmd in forbiddenInterpreters {
            let ch = makeChallenge(tool: "bash", command: cmd)
            #expect(throws: WireValidationError.self) {
                try ApprovalRuleGrant.commandPrefix(prefix: cmd).validate(for: ch)
            }
            #expect(ApprovalRuleGrant.suggestedSafeCommandPrefix(for: cmd) == nil)
        }

        // Safe non-interpreter build tools succeed
        let cargoChallenge = makeChallenge(tool: "bash", command: "cargo test --workspace")
        try ApprovalRuleGrant.commandPrefix(prefix: "cargo test").validate(for: cargoChallenge)
        #expect(ApprovalRuleGrant.suggestedSafeCommandPrefix(for: "cargo test --workspace") == "cargo test")
        #expect(ApprovalRuleGrant.suggestedSafeCommandPrefix(for: "git status") == "git status")
        #expect(ApprovalRuleGrant.suggestedSafeCommandPrefix(for: "ls") == nil)
        #expect(ApprovalRuleGrant.suggestedSafeCommandPrefix(for: "cargo test && rm -rf /") == nil)
    }

    @Test("Cloud Sandbox types, ZdrModelInfo capabilities, WorkspaceFileEntry, CloudToolCall, and SSE tool-call accumulation")
    func cloudSandboxTypesAndSSEToolCallAccumulation() throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()

        // CloudBetaStatus variations
        let b1 = try decoder.decode(CloudBetaStatus.self, from: Data(#"{"enabled":true}"#.utf8))
        #expect(b1.enabled)
        let b2 = try decoder.decode(CloudBetaStatus.self, from: Data(#"{"microvm":true}"#.utf8))
        #expect(b2.enabled && b2.microvm)
        let b3 = try decoder.decode(CloudBetaStatus.self, from: Data(#"{"features":["microvm-v1"]}"#.utf8))
        #expect(b3.enabled && b3.microvm)
        let b4 = try decoder.decode(CloudBetaStatus.self, from: try encoder.encode(b3))
        #expect(b4 == b3)

        // CloudSandboxSummary & LifecycleAction
        let sbJSON = #"{"name":"dev-eu","state":"running","image":"ubuntu","region":"eu","created_at":"2026-12-07"}"#
        let sb = try decoder.decode(CloudSandboxSummary.self, from: Data(sbJSON.utf8))
        #expect(sb.id == "dev-eu" && sb.isRunning && sb.displayStatus == "Running")
        #expect(try decoder.decode(CloudSandboxSummary.self, from: try encoder.encode(sb)) == sb)
        #expect(CloudSandboxSummary(id: "1", name: "a", status: "stopped").displayStatus == "Stopped")
        #expect(CloudSandboxSummary(id: "1", name: "a", status: "suspended").displayStatus == "Suspended")
        #expect(CloudSandboxSummary(id: "1", name: "a", status: "starting").displayStatus == "Starting")
        #expect(CloudSandboxSummary(id: "1", name: "a", status: "stopping").displayStatus == "Stopping")
        #expect(CloudSandboxSummary(id: "1", name: "a", status: "provisioning").displayStatus == "Provisioning")
        #expect(CloudSandboxSummary(id: "1", name: "a", status: "").displayStatus == "Unknown")
        #expect(CloudSandboxLifecycleAction.allCases.map(\.displayName) == ["Start", "Stop", "Suspend", "Resume"])

        // CloudSandboxExecResult, CloudWebSearchResult, CloudWebBrowseResult, WorkspaceFileEntry, CheckpointInfo
        let constructedExec = CloudSandboxExecResult(stdout: "out", stderr: "err", exitCode: 1, running: true, jobID: "j-0")
        #expect(constructedExec.jobID == "j-0" && constructedExec.running)
        let constructedSearch = CloudWebSearchResult(title: "T", url: "https://zdr.sh", snippet: "S")
        #expect(constructedSearch.url == "https://zdr.sh")
        let constructedBrowse = CloudWebBrowseResult(url: "https://zdr.sh", title: "T", content: "C", truncated: false)
        #expect(!constructedBrowse.truncated)

        let execRes = try decoder.decode(CloudSandboxExecResult.self, from: Data(#"{"stdout":"ok","stderr":"","exit_code":0,"running":false,"job":"j-1"}"#.utf8))
        #expect(execRes.jobID == "j-1")
        #expect(try decoder.decode(CloudSandboxExecResult.self, from: try encoder.encode(execRes)) == execRes)
        let searchRes = try decoder.decode(CloudWebSearchResult.self, from: Data(#"{"title":"Swift","url":"https://swift.org","snippet":"Docs"}"#.utf8))
        #expect(searchRes.title == "Swift")
        let browseRes = try decoder.decode(CloudWebBrowseResult.self, from: Data(#"{"url":"https://zdr.sh","title":"ZDR","content":"Hello","truncated":true}"#.utf8))
        #expect(browseRes.truncated)

        let dirEntry = WorkspaceFileEntry(path: "Sources/ZDRProtocol/")
        #expect(dirEntry.isDirectory && dirEntry.name == "ZDRProtocol" && dirEntry.id == "Sources/ZDRProtocol/")
        let fileEntry = WorkspaceFileEntry(path: "Package.swift", name: "Package.swift", isDirectory: false)
        #expect(!fileEntry.isDirectory && fileEntry.name == "Package.swift")
        let ck = CheckpointInfo(id: "chk-1", label: "Init", createdAtMs: 1234)
        #expect(ck.id == "chk-1")

        // ZdrModelInfo new fields
        let visionModel = ZdrModelInfo(
            id: "v1", displayName: "V1", seriesColorHex: "#fff",
            contextWindow: 128_000, maxOutputTokens: 8192, inputEurPer1m: 0.1, outputEurPer1m: 0.2,
            routeDescription: "Vision", inputModalities: ["text", "image"], supportsTools: true, reasoning: true
        )
        #expect(visionModel.supportsVisionInput && visionModel.supportsTools && visionModel.reasoning)
        #expect(try decoder.decode(ZdrModelInfo.self, from: try encoder.encode(visionModel)) == visionModel)

        // CloudToolCall + ZDRSSEParser accumulation + buildChatBody tool_calls
        var parser = ZDRSSEParser()
        let sse = """
        data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_abc","function":{"name":"run_command","arguments":"{\\"command\\":\\""}}]}}]}
        data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"ls -la\\"}"}}]}}]}
        data: [DONE]

        """
        let (chunks, done) = parser.ingest(Data(sse.utf8))
        #expect(done)
        #expect(chunks.count == 2)
        #expect(parser.accumulatedToolCalls.count == 1)
        let tc = try #require(parser.accumulatedToolCalls.first)
        #expect(tc.id == "call_abc")
        #expect(tc.name == "run_command")
        #expect(tc.parsedArguments.stringValue(forKey: "command") == "ls -la")
        #expect(CloudToolCall(id: "bad", name: "x", argumentsJSON: "not-json").parsedArguments == .object([:]))
        parser.resetToolCallAccumulator()
        #expect(parser.accumulatedToolCalls.isEmpty)

        // buildChatBody encodes assistant tool_calls cleanly
        let req = CloudChatRequest(
            model: "deepseek-v4.1-flash",
            messages: [
                CloudChatMessage(role: .user, content: "Check files"),
                CloudChatMessage(role: .assistant, content: "", toolCalls: [tc]),
                CloudChatMessage(role: .tool, content: "Package.swift", toolCallID: tc.id)
            ],
            tools: HarnessCoordinator.cloudSandboxToolDefinitions
        )
        let bodyData = try ZDRCloudTransport.buildChatBody(req)
        let bodyJSON = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let msgs = try #require(bodyJSON["messages"] as? [[String: Any]])
        let asstToolCalls = try #require(msgs[1]["tool_calls"] as? [[String: Any]])
        #expect((asstToolCalls.first?["id"] as? String) == "call_abc")
        #expect((msgs[2]["tool_call_id"] as? String) == "call_abc")
    }

    // MARK: 2. ZDRCloudTransport: /v1/cli/login fixes, fetchModels, image 404 skip, Cloud Sandbox & Tools endpoints

    @Test("ZDRCloudTransport fixes all 3 /v1/cli/login fallback bugs and decodes full /v1/models capabilities")
    func cloudTransportDeviceLoginFallbackAndModels() async throws {
        let handlerID = "b12-login-\(UUID().uuidString)"
        let capturedLoginClientName = Build12Box<String?>(nil)
        let verifyURLStyle = Build12AtomicInt(0) // 1 = already has ?code=, 2 = has ?src=ios, 3 = bare
        let pollStep = Build12AtomicInt(0)

        Build12URLProtocol.register(id: handlerID) { req in
            let url = req.url!
            let path = url.path
            func resp(_ status: Int, _ json: String) -> (HTTPURLResponse, Data) {
                (
                    HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!,
                    Data(json.utf8)
                )
            }
            if path == "/api/cli/device" || path == "/api/cli/device/token" {
                return resp(404, #"{"error":"not_found"}"#)
            }
            if path == "/v1/cli/login" {
                let bodyObj = try? JSONSerialization.jsonObject(with: readRequestBody(req)) as? [String: Any]
                capturedLoginClientName.update { $0 = bodyObj?["client_name"] as? String }
                let style = verifyURLStyle.increment()
                let verifyURL: String
                switch style {
                case 1: verifyURL = "https://zdr.sh/app/device?code=ABCD-1234"
                case 2: verifyURL = "https://zdr.sh/app/device?src=ios"
                default: verifyURL = "https://zdr.sh/app/device"
                }
                return resp(200, #"{"device_code":"dev-1","user_code":"ABCD-1234","verify_url":"\#(verifyURL)","expires_in":600,"interval_s":2}"#)
            }
            if path == "/v1/cli/tokens" {
                let step = pollStep.increment()
                if step == 1 {
                    return resp(400, #"{"error":"authorization_pending: waiting for user"}"#)
                } else if step == 2 {
                    return resp(400, #"{"error":"expired_token"}"#)
                }
                return resp(200, #"{"token":"zdr_native_key_1234567890"}"#)
            }
            if path == "/v1/models" {
                return resp(200, """
                {
                  "object": "list",
                  "data": [
                    {
                      "id": "zdr-vision-pro",
                      "display_name": "ZDR Vision Pro",
                      "context_window": 262144,
                      "max_output_tokens": 32768,
                      "input_modalities": ["text", "image"],
                      "output_modalities": ["text"],
                      "supports_tools": true,
                      "reasoning": true,
                      "supported_reasoning_efforts": ["low", "high"]
                    }
                  ]
                }
                """)
            }
            return resp(404, "{}")
        }
        defer { Build12URLProtocol.unregister(id: handlerID) }

        let transport = try ZDRCloudTransport(
            appOrigin: URL(string: "https://zdr.sh")!,
            apiOrigin: URL(string: "https://api.zdr.sh")!,
            apiKey: "zdr_test_key_0123456789",
            session: Build12URLProtocol.makeSession(handlerID: handlerID)
        )

        // Bug 1 & 2: sends client_name AND never double-appends ?code=
        let start1 = try await transport.startDeviceLogin(clientName: "ZDR iOS")
        #expect(capturedLoginClientName.value == "ZDR iOS")
        #expect(start1.verificationURIComplete == "https://zdr.sh/app/device?code=ABCD-1234")

        let start2 = try await transport.startDeviceLogin(clientName: "ZDR iOS")
        #expect(start2.verificationURIComplete == "https://zdr.sh/app/device?src=ios&code=ABCD-1234")

        let start3 = try await transport.startDeviceLogin(clientName: "ZDR iOS")
        #expect(start3.verificationURIComplete == "https://zdr.sh/app/device?code=ABCD-1234")

        // Bug 3: HTTP 400 authorization_pending -> .pending, real expired 400 -> .expired
        #expect(try await transport.pollDeviceLogin(deviceCode: "dev-1") == .pending)
        #expect(try await transport.pollDeviceLogin(deviceCode: "dev-1") == .expired)
        if case .approved(let key, _, _, _, _) = try await transport.pollDeviceLogin(deviceCode: "dev-1") {
            #expect(key == "zdr_native_key_1234567890")
        } else {
            Issue.record("Expected approved")
        }

        // fetchModels decodes display_name, input_modalities, supports_tools, reasoning
        let models = try await transport.fetchModels()
        let m = try #require(models.first)
        #expect(m.id == "zdr-vision-pro")
        #expect(m.displayName == "ZDR Vision Pro")
        #expect(m.supportsVisionInput)
        #expect(m.supportsTools)
        #expect(m.reasoning)
    }

    @Test("ZDRCloudImageGenerator skips /v1/images/generations completely when imageModelID is nil")
    func imageGeneratorSkipsUnservedEndpointWhenNoImageModel() async throws {
        let handlerID = "b12-img-\(UUID().uuidString)"
        let imagesEndpointHits = Build12AtomicInt(0)
        Build12URLProtocol.register(id: handlerID) { req in
            let url = req.url!
            if url.path == "/v1/images/generations" {
                imagesEndpointHits.increment()
                return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!, Data())
            }
            let svg = ##"<svg viewBox="0 0 1024 1024" xmlns="http://www.w3.org/2000/svg"><rect width="1024" height="1024" fill="#111"/></svg>"##
            let body: [String: Any] = ["choices": [["message": ["content": svg]]]]
            let data = try JSONSerialization.data(withJSONObject: body)
            let headers = ["Content-Type": "application/json", "X-Token-Retention": "zdr"]
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!, data)
        }
        defer { Build12URLProtocol.unregister(id: handlerID) }

        let transport = try ZDRCloudTransport(
            apiKey: "zdr_test_key_0123456789",
            session: Build12URLProtocol.makeSession(handlerID: handlerID)
        )
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00])
        let gen = ZDRCloudImageGenerator(
            transport: transport,
            modelSelectionProvider: { (chatModelID: "deepseek-v4.1-flash", imageModelID: nil) },
            svgRasterizer: { _, _ in fakePNG }
        )
        let result = try await gen.generatePNG(prompt: "A quiet library", style: .illustration)
        #expect(result == fakePNG)
        #expect(imagesEndpointHits.value == 0)
    }

    @Test("ZDRCloudTransport Cloud Sandbox & Platform Tools endpoints cover all success, auth, validation, and SSRF paths")
    func cloudSandboxAndWebToolsEndpoints() async throws {
        let handlerID = "b12-boxes-\(UUID().uuidString)"
        let listMode = Build12AtomicInt(0)
        let readMode = Build12AtomicInt(0)
        let searchMode = Build12AtomicInt(0)
        let betaMode = Build12AtomicInt(0)

        Build12URLProtocol.register(id: handlerID) { req in
            let url = req.url!
            let path = url.path
            func resp(_ status: Int, _ body: Data, contentType: String = "application/json") -> (HTTPURLResponse, Data) {
                (HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": contentType])!, body)
            }
            if path == "/v1/beta" {
                let m = betaMode.increment()
                if m == 1 { return resp(200, Data(#"{"enabled":true,"microvm":true,"features":["microvm"]}"#.utf8)) }
                if m == 2 { return resp(403, Data(#"{"error":"forbidden"}"#.utf8)) }
                return resp(500, Data())
            }
            if path == "/v1/boxes" {
                let m = listMode.increment()
                if m == 1 { return resp(200, Data(#"{"boxes":[{"id":"b1","name":"dev-eu","status":"running","image":"ubuntu","region":"eu"}]}"#.utf8)) }
                if m == 2 { return resp(200, Data(#"[{"id":"b2","name":"runner","status":"stopped"}]"#.utf8)) }
                if m == 3 { return resp(403, Data(#"{"error":"beta_required"}"#.utf8)) }
                return resp(200, Data("not-json".utf8))
            }
            if path == "/v1/boxes/dev-eu/start" || path == "/v1/boxes/dev-eu/stop" {
                return resp(200, Data("{}".utf8))
            }
            if path == "/v1/boxes/dev-eu/exec" {
                return resp(200, Data(#"{"stdout":"hello\n","stderr":"","exit_code":0,"running":false}"#.utf8))
            }
            if path == "/v1/boxes/dev-eu/files" {
                if req.httpMethod == "PUT" {
                    #expect(req.value(forHTTPHeaderField: "Content-Type") == "application/octet-stream")
                    return resp(200, Data("{}".utf8))
                }
                let m = readMode.increment()
                if m == 1 {
                    return resp(200, Data("raw file content".utf8), contentType: "text/plain")
                } else if m == 2 {
                    return resp(200, Data(#"{"content":"aGVsbG8gYmFzZTY0","encoding":"base64"}"#.utf8))
                } else if m == 3 {
                    return resp(200, Data(#"{"content":"json utf8 content","encoding":"utf-8"}"#.utf8))
                }
                return resp(404, Data())
            }
            if path == "/v1/tools/search" {
                let m = searchMode.increment()
                if m == 1 {
                    return resp(200, Data(#"{"results":[{"title":"ZDR","url":"https://zdr.sh","snippet":"Private AI"}]}"#.utf8))
                }
                return resp(200, Data(#"[{"title":"Direct","url":"https://zdr.sh","snippet":"Array"}]"#.utf8))
            }
            if path == "/v1/tools/browse" {
                return resp(200, Data(#"{"url":"https://zdr.sh","title":"ZDR","content":"Zero retention.","truncated":false}"#.utf8))
            }
            return resp(500, Data())
        }
        defer { Build12URLProtocol.unregister(id: handlerID) }

        let transport = try ZDRCloudTransport(
            apiKey: "zdr_test_key_0123456789",
            session: Build12URLProtocol.makeSession(handlerID: handlerID)
        )

        // Beta status
        #expect(try await transport.fetchBetaStatus().enabled == true)
        #expect(try await transport.fetchBetaStatus().enabled == false) // 403 -> disabled
        await #expect(throws: ZDRTransportError.self) { _ = try await transport.fetchBetaStatus() } // 500

        // List boxes (wrapped, direct array, 403 beta_required, malformed)
        let boxes1 = try await transport.listCloudSandboxes()
        #expect(boxes1.count == 1 && boxes1[0].name == "dev-eu")
        let boxes2 = try await transport.listCloudSandboxes()
        #expect(boxes2.count == 1 && boxes2[0].name == "runner")
        await #expect(throws: ZDRTransportError.self) { _ = try await transport.listCloudSandboxes() }
        await #expect(throws: ZDRTransportError.protocolViolation) { _ = try await transport.listCloudSandboxes() }

        // Lifecycle, exec, files, search, browse
        try await transport.performCloudSandboxAction(name: "dev-eu", action: .start)
        try await transport.performCloudSandboxAction(name: "dev-eu", action: .stop)
        await #expect(throws: ZDRTransportError.self) {
            try await transport.performCloudSandboxAction(name: "../evil", action: .start)
        }

        let execRes = try await transport.execCloudSandboxCommand(name: "dev-eu", command: "echo hello", timeoutSeconds: 30)
        #expect(execRes.stdout == "hello\n" && execRes.exitCode == 0)
        await #expect(throws: ZDRTransportError.self) {
            _ = try await transport.execCloudSandboxCommand(name: "dev-eu", command: "   ")
        }

        #expect(try await transport.readCloudSandboxFile(name: "dev-eu", path: "README.md") == "raw file content")
        #expect(try await transport.readCloudSandboxFile(name: "dev-eu", path: "b64.txt") == "hello base64")
        #expect(try await transport.readCloudSandboxFile(name: "dev-eu", path: "utf8.txt") == "json utf8 content")
        await #expect(throws: ZDRTransportError.self) {
            _ = try await transport.readCloudSandboxFile(name: "dev-eu", path: "missing.txt")
        }
        await #expect(throws: ZDRTransportError.self) {
            _ = try await transport.readCloudSandboxFile(name: "dev-eu", path: "")
        }

        try await transport.writeCloudSandboxFile(name: "dev-eu", path: "out.txt", content: "updated")
        await #expect(throws: ZDRTransportError.self) {
            try await transport.writeCloudSandboxFile(name: "dev-eu", path: "\0bad", content: "x")
        }

        let sr1 = try await transport.webSearch(queries: ["zdr swift", String(repeating: "q", count: 450)])
        #expect(sr1.first?.title == "ZDR")
        let sr2 = try await transport.webSearch(queries: ["direct"])
        #expect(sr2.first?.title == "Direct")
        await #expect(throws: ZDRTransportError.self) { _ = try await transport.webSearch(queries: ["   "]) }

        let page = try await transport.webBrowse(url: "https://zdr.sh")
        #expect(page.title == "ZDR")
        // SSRF blocked on webBrowse
        await #expect(throws: ZDRTransportError.insecureTransportBlocked) {
            _ = try await transport.webBrowse(url: "http://169.254.169.254/latest/meta-data/")
        }
        await #expect(throws: ZDRTransportError.insecureTransportBlocked) {
            _ = try await transport.webBrowse(url: "https://127.0.0.1/admin")
        }

        // Unauthenticated rejects all new endpoints with .unauthorized
        await transport.updateAPIKey(nil)
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await transport.fetchBetaStatus() }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await transport.listCloudSandboxes() }
        await #expect(throws: ZDRTransportError.unauthorized) { try await transport.performCloudSandboxAction(name: "dev-eu", action: .start) }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await transport.execCloudSandboxCommand(name: "dev-eu", command: "ls") }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await transport.readCloudSandboxFile(name: "dev-eu", path: "a") }
        await #expect(throws: ZDRTransportError.unauthorized) { try await transport.writeCloudSandboxFile(name: "dev-eu", path: "a", content: "b") }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await transport.webSearch(queries: ["a"]) }
        await #expect(throws: ZDRTransportError.unauthorized) { _ = try await transport.webBrowse(url: "https://zdr.sh") }
    }

    // MARK: 3. Bonjour Endpoint Resolution

    @Test("BonjourHarnessDiscovery resolves IPv4/IPv6/mapped LAN endpoints, validates local-only, and caches across updates")
    func bonjourEndpointResolution() async throws {
        // Pure formatHostPort tests
        let v4 = try #require(IPv4Address("192.168.1.42"))
        let port = try #require(NWEndpoint.Port(rawValue: 47832))
        #expect(BonjourHarnessDiscovery.formatHostPort(host: .ipv4(v4), port: port) == "192.168.1.42:47832")

        let publicV4 = try #require(IPv4Address("8.8.8.8"))
        #expect(BonjourHarnessDiscovery.formatHostPort(host: .ipv4(publicV4), port: port) == nil)

        let loopbackV4 = try #require(IPv4Address("127.0.0.1"))
        #expect(BonjourHarnessDiscovery.formatHostPort(host: .ipv4(loopbackV4), port: port, allowLoopback: false) == nil)
        #expect(BonjourHarnessDiscovery.formatHostPort(host: .ipv4(loopbackV4), port: port, allowLoopback: true) == "127.0.0.1:47832")

        // IPv4-mapped IPv6 unwraps cleanly to IPv4
        let mappedV6 = try #require(IPv6Address("::ffff:192.168.1.77"))
        #expect(BonjourHarnessDiscovery.formatHostPort(host: .ipv6(mappedV6), port: port) == "192.168.1.77:47832")

        // Pure IPv6 ULA formats bracketed
        let ulaV6 = try #require(IPv6Address("fd00::1234"))
        #expect(BonjourHarnessDiscovery.formatHostPort(host: .ipv6(ulaV6), port: port) == "[fd00::1234]:47832")

        // .name host strips scope & trailing dot
        #expect(BonjourHarnessDiscovery.formatHostPort(host: .name("192.168.1.90%en0.", nil), port: port) == "192.168.1.90:47832")

        // Direct .hostPort short-circuits in resolveEndpointViaNWConnection
        let directResolved = await BonjourHarnessDiscovery.resolveEndpointViaNWConnection(.hostPort(host: .ipv4(v4), port: port))
        #expect(directResolved == "192.168.1.42:47832")

        // Real NWConnection timeout & cancellation path on unroutable service
        let timedOut = await BonjourHarnessDiscovery.resolveEndpointViaNWConnection(
            .service(name: "nonexistent-b12-test", type: "_zdr-harness._tcp", domain: "local.", interface: nil),
            allowLoopback: true,
            timeoutSeconds: 0.2
        )
        #expect(timedOut == nil)

        // Real NWConnection .ready path against a local ephemeral TCP NWListener
        let listenerQueue = DispatchQueue(label: "sh.zdr.b12.nw-listener")
        let listener = try NWListener(using: .tcp)
        listener.newConnectionHandler = { conn in
            conn.start(queue: listenerQueue)
        }
        let listenerPort: UInt16? = await withCheckedContinuation { cont in
            let resumed = Build12AtomicInt(0)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if resumed.increment() == 1 {
                        cont.resume(returning: listener.port?.rawValue)
                    }
                case .failed, .cancelled:
                    if resumed.increment() == 1 {
                        cont.resume(returning: nil)
                    }
                default:
                    break
                }
            }
            listener.start(queue: listenerQueue)
        }
        if let lp = listenerPort, let nwPort = NWEndpoint.Port(rawValue: lp) {
            let liveResolved = await BonjourHarnessDiscovery.resolveEndpointViaNWConnection(
                .hostPort(host: .name("127.0.0.1", nil), port: nwPort),
                allowLoopback: true,
                timeoutSeconds: 1.0
            )
            #expect(liveResolved == "127.0.0.1:\(lp)")
        }
        listener.cancel()

        // Also exercise real NWConnection cancellation via Task.cancel()
        let cancelTask = Task {
            await BonjourHarnessDiscovery.resolveEndpointViaNWConnection(
                .service(name: "cancel-b12-test", type: "_zdr-harness._tcp", domain: "local.", interface: nil),
                allowLoopback: false,
                timeoutSeconds: 2.0
            )
        }
        try await Task.sleep(nanoseconds: 30_000_000)
        cancelTask.cancel()
        #expect(await cancelTask.value == nil)

        // Actor resolution lifecycle + rejection of spoofed public IP
        let resolverCalls = Build12AtomicInt(0)
        let discovery = BonjourHarnessDiscovery(endpointResolver: { endpoint in
            let n = resolverCalls.increment()
            if case .service(let name, _, _, _) = endpoint, name == "spoof-mac" {
                return "1.1.1.1:47832" // spoofed public IP -> must be rejected!
            }
            return n == 1 ? "192.168.1.55:47832" : "192.168.1.55:47832"
        })

        let validPeer = DiscoveredHarnessPeer(
            harnessID: "hns-11111111111111111111111111111111",
            harnessIDBase64URL: "AAAAAAAAAAAAAAAAAAAAAA",
            fingerprintPrefix8: "aabbccdd",
            kind: .cli,
            displayName: "studio-mac",
            serviceName: "studio-mac",
            endpointDescription: "studio-mac._zdr-harness._tcp",
            endpoint: .service(name: "studio-mac", type: "_zdr-harness._tcp", domain: "local.", interface: nil)
        )
        let spoofPeer = DiscoveredHarnessPeer(
            harnessID: "hns-22222222222222222222222222222222",
            harnessIDBase64URL: "BBBBBBBBBBBBBBBBBBBBBB",
            fingerprintPrefix8: "11223344",
            kind: .desktop,
            displayName: "spoof-mac",
            serviceName: "spoof-mac",
            endpointDescription: "spoof-mac._zdr-harness._tcp",
            endpoint: .service(name: "spoof-mac", type: "_zdr-harness._tcp", domain: "local.", interface: nil)
        )

        await discovery.replacePeers([validPeer, spoofPeer])
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            if await discovery.peer(forHarnessID: validPeer.harnessID)?.resolvedEndpoint != nil {
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        #expect(await discovery.peer(forHarnessID: validPeer.harnessID)?.resolvedEndpoint == "192.168.1.55:47832")
        #expect(await discovery.peer(forHarnessID: spoofPeer.harnessID)?.resolvedEndpoint == nil)

        // Cached endpoint persists across browse refresh without re-resolving
        let callsBeforeRefresh = resolverCalls.value
        await discovery.replacePeers([validPeer])
        #expect(await discovery.peer(forHarnessID: validPeer.harnessID)?.resolvedEndpoint == "192.168.1.55:47832")
        #expect(resolverCalls.value == callsBeforeRefresh)

        await discovery.stop()
        #expect(await discovery.currentPeers().isEmpty)
    }

    // MARK: 4. Anonymous Blind Relay, Loopback Auth Headers, and Gapless resumeFromSeq

    @Test("Anonymous Blind Relay works without cloudAPIKey on both RemotePQCHarnessTransport and RemotePairingClient, and Loopback sends Bearer + X-Zdr-Token")
    func anonymousRelayAndLoopbackHeaders() async throws {
        // Loopback WebSocket upgrade headers (H12)
        let token = String(repeating: "a", count: 40)
        let loopback = try LoopbackHarnessTransport(host: "127.0.0.1", port: 47832, authToken: token)
        let wsReq = try #require(await loopback.makeWebSocketRequest())
        #expect(wsReq.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)")
        #expect(wsReq.value(forHTTPHeaderField: "X-Zdr-Token") == token)
        #expect(wsReq.value(forHTTPHeaderField: "Origin") == nil)

        // RemotePQCHarnessTransport anonymous Blind Relay when cloudAPIKey == nil
        let fixture = try await Build12ServerFixture.make(lanHint: nil, relayBound: true)
        let anonTransport = RemotePQCHarnessTransport(
            pairedHarness: fixture.pairedRecord,
            identityStore: fixture.identityStore,
            cloudAPIKey: nil,
            connectionPreference: .relayOnly
        )
        let anonCandidates = await anonTransport.buildCarrierCandidates(deviceID: fixture.clientIdentity.deviceID)
        #expect(anonCandidates.count == 1)
        #expect(anonCandidates[0].bearerToken == nil)
        #expect(anonCandidates[0].requiresTLS13 == true)

        // Signed-in Blind Relay includes Bearer token
        let authedTransport = RemotePQCHarnessTransport(
            pairedHarness: fixture.pairedRecord,
            identityStore: fixture.identityStore,
            cloudAPIKey: "zdr_live_key_1234",
            connectionPreference: .relayOnly
        )
        let authedCandidates = await authedTransport.buildCarrierCandidates(deviceID: fixture.clientIdentity.deviceID)
        #expect(authedCandidates.count == 1)
        #expect(authedCandidates[0].bearerToken == "zdr_live_key_1234")

        // RemotePairingClient anonymous Blind Relay pairing (cloudAPIKey == nil, no LAN)
        let keychain = InMemoryKeychainStorage()
        let idStore = DeviceIdentityStore(keychain: keychain)
        let pairedStore = PairedHarnessStore(keychain: keychain)
        let hostSig = try MLDSA65.PrivateKey()
        let hostKem = try XWingKeypair()
        let hostIDRaw = Data(0x31..<0x41)
        let pairingToken = try zdrRandomBytes(count: 32)
        let relayRoom = try zdrRandomBytes(count: 16)
        let fp = PairingCrypto.computeFingerprint(
            harnessSigPK: hostSig.publicKey.rawRepresentation,
            harnessStaticKemPK: hostKem.publicKeyRaw
        )
        let expiresAt = Date().addingTimeInterval(180)
        let qrURI = try PairingQRParser.buildURI(
            harnessIDRaw: hostIDRaw,
            fingerprint: fp,
            pairingToken: pairingToken,
            expiresAtUnixSeconds: Int64(expiresAt.timeIntervalSince1970),
            lanEndpoint: nil,
            relayRoomID: relayRoom,
            displayName: "anon-relay-mac"
        )

        let seenCandidate = Build12Box<RemoteCarrierCandidate?>(nil)
        let (clientLink, serverLink) = await Build12MemorySocket.makePair()
        let pairClient = RemotePairingClient(
            identityStore: idStore,
            pairedStore: pairedStore,
            connector: Build12ClosureConnector { candidate in
                seenCandidate.update { $0 = candidate }
                return clientLink
            }
        )

        let serverTask = Task {
            let dec = JSONDecoder()
            let enc = JSONEncoder()
            guard case .text(let initStr) = try await serverLink.receive() else { throw ZDRTransportError.protocolViolation }
            let pairInit = try dec.decode(PairInitMessage.self, from: Data(initStr.utf8))
            var (resp, _, hostSession) = try PairingHarnessSession.respond(
                pairInit: pairInit,
                harnessIDRaw: hostIDRaw,
                harnessSigKey: hostSig,
                harnessStaticKemPK: hostKem.publicKeyRaw,
                expectedPairingToken: pairingToken,
                expiresAt: expiresAt
            )
            try await serverLink.send(.text(String(decoding: try enc.encode(resp), as: UTF8.self)))
            guard case .text(let confirmStr) = try await serverLink.receive() else { throw ZDRTransportError.protocolViolation }
            let confirm = try dec.decode(PairConfirmMessage.self, from: Data(confirmStr.utf8))
            let (complete, _) = try hostSession.acceptConfirm(confirm)
            try await serverLink.send(.text(String(decoding: try enc.encode(complete), as: UTF8.self)))
        }

        let pending = try await pairClient.beginPairing(qrURI: qrURI, deviceName: "iPhone", cloudAPIKey: nil)
        #expect(pending.connectionLabel == "Private relay")
        #expect(seenCandidate.value?.bearerToken == nil)
        #expect(seenCandidate.value?.requiresTLS13 == true)
        let saved = try await pairClient.confirmPairing()
        try await serverTask.value
        #expect(saved.displayName == "anon-relay-mac")
        #expect(saved.relayAccountBound == true)
    }

    @Test("RemotePQCHarnessTransport tracks envelope seq and sends resumeFromSeq on auto-reconnect with getState fallback")
    func gaplessResumeFromSeqAndFallback() async throws {
        // Subcase A: resumeFromSeq accepted; Subcase B: resumeFromSeq rejected -> falls back to getState
        for rejectResume in [false, true] {
            let fixture = try await Build12ServerFixture.make(lanHint: nil, relayBound: true)
            let connNum = Build12AtomicInt(0)
            let resumeSeqSeen = Build12Box<UInt64?>(nil)
            let getStateSeen = Build12AtomicInt(0)

            let connector = Build12ClosureConnector { _ in
                let idx = connNum.increment()
                let (cLink, sLink) = await Build12MemorySocket.makePair()
                Task {
                    do {
                        var sess = try await fixture.performHandshake(on: sLink, readySeq: idx == 1 ? 10 : nil)
                        let dec = JSONDecoder()
                        let enc = JSONEncoder()
                        if idx == 1 {
                            // Push a sequenced server event (seq 42), then drop link to force auto-reconnect
                            let evEnv = RemoteEventEnvelope(replyTo: nil, seq: 42, event: .workspaceFiles(files: ["A.swift"]))
                            let frame = try sess.seal(frameType: .serverEvent, plaintext: try enc.encode(evEnv))
                            try await sLink.send(.binary(frame))
                            try await Task.sleep(nanoseconds: 40_000_000)
                            await sLink.close()
                            return
                        }
                        while true {
                            guard case .binary(let raw) = try await sLink.receive() else { continue }
                            let (hdr, pt) = try sess.open(raw)
                            if hdr.frameType == .keepalivePing {
                                let pong = try sess.seal(frameType: .keepalivePong, plaintext: pt)
                                try await sLink.send(.binary(pong))
                            } else if hdr.frameType == .commandEnvelope {
                                let cmdEnv = try dec.decode(RemoteCommandEnvelope.self, from: pt)
                                switch cmdEnv.command {
                                case .resumeFromSeq(let lastSeq):
                                    resumeSeqSeen.update { $0 = lastSeq }
                                    let replyEv: ServerEvent = rejectResume
                                        ? .commandRejected(requestID: cmdEnv.requestID, code: "seq_expired", message: "Buffer rolled over")
                                        : .workspaceFiles(files: ["Replayed.swift"])
                                    let env = RemoteEventEnvelope(replyTo: cmdEnv.requestID, seq: 43, event: replyEv)
                                    let frame = try sess.seal(frameType: .serverEvent, plaintext: try enc.encode(env))
                                    try await sLink.send(.binary(frame))
                                case .getState:
                                    getStateSeen.increment()
                                    let wb = WorkbenchState(workspaceFiles: ["Fallback.swift"])
                                    let env = RemoteEventEnvelope(replyTo: cmdEnv.requestID, seq: 44, event: .workbenchState(snapshot: wb))
                                    let frame = try sess.seal(frameType: .serverEvent, plaintext: try enc.encode(env))
                                    try await sLink.send(.binary(frame))
                                default:
                                    break
                                }
                            }
                        }
                    } catch {}
                }
                return cLink
            }

            let transport = RemotePQCHarnessTransport(
                pairedHarness: fixture.pairedRecord,
                identityStore: fixture.identityStore,
                cloudAPIKey: nil,
                connectionPreference: .relayOnly,
                connector: connector,
                keepaliveIntervalSeconds: 2.0,
                keepalivePongTimeoutSeconds: 1.0,
                reconnectBackoffSeconds: [0.03, 0.05],
                reconnectJitterFraction: 0.0,
                autoReconnectEnabled: true
            )

            let receivedFiles = Build12Box<[String]>([])
            let listener = Task {
                do {
                    for try await ev in transport.eventStream {
                        if case .workspaceFiles(let files) = ev {
                            receivedFiles.update { $0.append(contentsOf: files) }
                        } else if case .workbenchState(let snap) = ev {
                            receivedFiles.update { $0.append(contentsOf: snap.workspaceFiles) }
                        }
                    }
                } catch {}
            }

            try await transport.connect()

            let deadline = Date().addingTimeInterval(3.0)
            while Date() < deadline {
                let targetFile = rejectResume ? "Fallback.swift" : "Replayed.swift"
                if receivedFiles.value.contains(targetFile) { break }
                try await Task.sleep(nanoseconds: 10_000_000)
            }

            #expect(resumeSeqSeen.value == 42)
            if rejectResume {
                #expect(getStateSeen.value >= 1)
                #expect(receivedFiles.value.contains("Fallback.swift"))
            } else {
                #expect(getStateSeen.value == 0)
                #expect(receivedFiles.value.contains("Replayed.swift"))
            }
            #expect(await transport.lastReceivedSequence() ?? 0 >= 43)

            listener.cancel()
            await transport.disconnect()
        }
    }

    // MARK: 5. HarnessCoordinator: Remote Agent State, Actions, C5, Model Switching, Edit/Regenerate, Image Forward

    @Test @MainActor
    func coordinatorRemoteAgentActionsHydrationAndGuards() async throws {
        let suite = "sh.zdr.b12.coord.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let keychain = InMemoryKeychainStorage()
        let coord = HarnessCoordinator(
            keychain: keychain,
            userDefaults: defaults,
            allowLoopbackForTesting: true
        )

        let mockDiff = FileDiffRecord(path: "Sources/A.swift", addedLines: 5, removedLines: 1, unifiedDiff: "+a", afterBlake3: "1234")
        let mockPlan = PlanDocument(
            title: "Ship Build 12",
            summary: "Complete remote agent control.",
            steps: [PlanStep(index: 1, title: "Wire state", files: ["A.swift"], verification: "Tests pass", completed: false)],
            estimatedTokens: 2000,
            estimatedCostEur: 0.01
        )
        let mockGoal = GoalState(id: "g1", title: "Green CI", criteria: ["0 warnings"], currentRound: 1, maxRounds: 5, status: .active, progressNotes: ["Started"])
        let mockRemoteSessions = [
            SessionSummaryView(id: "rem-1", title: "Session One", cwd: "/repo", model: "deepseek-v4.1-flash", activeInMemory: true),
            SessionSummaryView(id: "rem-2", title: "Session Two", cwd: "/repo", model: "glm-5.3", activeInMemory: false)
        ]

        let activeModelBox = Build12Box("deepseek-v4.1-flash")
        let includeActiveTurnBox = Build12Box(true)
        let transport = Build12MockHarnessTransport { cmd in
            switch cmd {
            case .setModel(_, let model, _):
                activeModelBox.update { $0 = model }
                return .extraMetadata(values: ["ok": "1"])
            case .getState:
                let activeTurn: ActiveTurnSnapshot? = includeActiveTurnBox.value
                    ? ActiveTurnSnapshot(
                        turnID: "turn-live",
                        mode: .plan,
                        model: "deepseek-v4.1-flash",
                        text: "Working on it",
                        reasoning: "Analyzing",
                        status: "Planning",
                        toolCalls: [ActiveTurnToolCallSnapshot(callID: "tc-live", name: "read_file", arguments: .object(["path": .string("A.swift")]), isRunning: true)]
                    )
                    : nil
                let active = ActiveSessionView(
                    id: "rem-1",
                    title: "Session One",
                    cwd: "/repo",
                    gitBranch: "main",
                    gitDirty: true,
                    model: activeModelBox.value,
                    effort: .high,
                    executionMode: .plan,
                    permissionMode: .readOnly,
                    transcript: [
                        .user(text: "Hello", attachments: [], tsMs: 1000, seq: 1),
                        .notice(title: "", text: "Transient host warning", tsMs: 1500, severity: "error", seq: 2),
                        .unknown(kind: "future-kind", tsMs: 1600, seq: 3)
                    ],
                    diffs: [mockDiff],
                    activePlan: mockPlan,
                    activeGoal: mockGoal,
                    todos: [TodoItem(id: "t1", content: "Check plan", status: .inProgress)],
                    activeTurn: activeTurn,
                    lastEventSeq: 20,
                    lastTurnEndReason: "completed"
                )
                return .workbenchState(
                    snapshot: WorkbenchState(
                        sessions: mockRemoteSessions,
                        activeSession: active,
                        workspaceFiles: ["Sources/A.swift", "Package.swift"],
                        checkpoints: [CheckpointInfo(id: "chk-1", label: "Baseline", createdAtMs: 1000)]
                    )
                )
            case .listWorkspaceFiles:
                return .workspaceFiles(files: ["Sources/B.swift"])
            default:
                return .extraMetadata(values: ["ok": "1"])
            }
        }

        let hid = "hns-0102030405060708090a0b0c0d0e0f10"
        coord.pairedHarnesses = [PairedHarnessStatus(id: hid, displayName: "mac-pro", isOnline: true)]
        coord.activeTarget = .pairedHarness(id: hid)
        try await coord.attachAndConnect(transport: transport, pairedHarnessID: hid)

        // Snapshot hydrated all agent state + mid-turn activeTurn recovery!
        #expect(coord.remoteSessions.count == 2)
        #expect(coord.activePlan?.title == "Ship Build 12")
        #expect(coord.activeGoal?.id == "g1")
        #expect(coord.todos.count == 1)
        #expect(coord.sessionDiffs.count == 1)
        #expect(coord.checkpoints.count == 1)
        #expect(coord.workspaceFiles.count == 2)
        #expect(coord.lastTurnEndReason == "completed")
        #expect(coord.isGenerating == true)
        #expect(coord.messages.last?.isStreaming == true)
        #expect(coord.messages.last?.text == "Working on it")
        // Empty-title error notice defaulted to "Error"
        #expect(coord.messages.contains(where: { $0.role == .notice && $0.noticeTitle == "Error" }))

        // Finish active turn via durable events & verify ALL event handlers
        includeActiveTurnBox.update { $0 = false }
        coord.handleServerEvent(.durableEvent(sessionID: "rem-1", event: SessionEvent(seq: 21, timeMs: 2000, data: .stepEnd(stepID: "st-1", usage: TokenUsage(outputTokens: 99), meta: ZdrResponseMeta(retention: "zdr")))))
        coord.handleServerEvent(.durableEvent(sessionID: "rem-1", event: SessionEvent(seq: 22, timeMs: 2100, data: .planUpdated(plan: mockPlan))))
        coord.handleServerEvent(.durableEvent(sessionID: "rem-1", event: SessionEvent(seq: 23, timeMs: 2200, data: .goalUpdated(goal: mockGoal))))
        coord.handleServerEvent(.durableEvent(sessionID: "rem-1", event: SessionEvent(seq: 24, timeMs: 2300, data: .todoUpdated(items: [TodoItem(id: "t1", content: "Done", status: .completed)]))))
        coord.handleServerEvent(.durableEvent(sessionID: "rem-1", event: SessionEvent(seq: 25, timeMs: 2400, data: .checkpointCreated(checkpointID: "chk-2", label: "After edit", filesCount: 2))))
        coord.handleServerEvent(.durableEvent(sessionID: "rem-1", event: SessionEvent(seq: 26, timeMs: 2500, data: .compactionApplied(prunedToolOutputs: 3, replacedRange: [1, 5], tokensBefore: 9000, tokensAfter: 4000))))
        coord.handleServerEvent(.durableEvent(sessionID: "rem-1", event: SessionEvent(seq: 27, timeMs: 2600, data: .securityEvent(alert: SecurityAlert(id: "sec-1", timestampMs: 2600, severity: .medium, category: "policy", summary: "Blocked write", remediation: "Use workspace dir.")))))
        coord.handleServerEvent(.durableEvent(sessionID: "rem-1", event: SessionEvent(seq: 28, timeMs: 2700, data: .toolCallCompleted(callID: "tc-diff", name: "edit", output: "ok", isError: false, durationMs: 50, diff: FileDiffRecord(path: "Sources/B.swift", addedLines: 2, removedLines: 0, unifiedDiff: "+b", afterBlake3: "5678")))))
        coord.handleServerEvent(.durableEvent(sessionID: "rem-1", event: SessionEvent(seq: 29, timeMs: 2800, data: .turnEnd(turnID: "turn-live", reason: .aborted(reason: "Stopped by user")))))
        coord.handleServerEvent(.durableEvent(sessionID: "rem-1", event: SessionEvent(seq: 30, timeMs: 2900, data: .turnEnd(turnID: "t2", reason: .blocked(reason: "Policy")))))
        coord.handleServerEvent(.durableEvent(sessionID: "rem-1", event: SessionEvent(seq: 31, timeMs: 3000, data: .turnEnd(turnID: "t3", reason: .error(message: "Model error")))))
        coord.handleServerEvent(.durableEvent(sessionID: "rem-1", event: SessionEvent(seq: 32, timeMs: 3100, data: .turnEnd(turnID: "t4", reason: .maxTokens))))
        coord.handleServerEvent(.durableEvent(sessionID: "rem-1", event: SessionEvent(seq: 33, timeMs: 3200, data: .turnEnd(turnID: "t5", reason: .interrupted))))
        coord.handleServerEvent(.durableEvent(sessionID: "rem-1", event: SessionEvent(seq: 34, timeMs: 3300, data: .turnEnd(turnID: "t6", reason: .forked))))
        coord.handleServerEvent(.microVmOutput(boxID: "box-1", exitCode: 0, stdout: "ok", stderr: ""))
        coord.handleServerEvent(.boostComparison(sessionID: "rem-1", winnerModel: "glm-5.3", candidates: []))
        coord.handleServerEvent(.auditVerified(entriesChecked: 12, headBlake3: "abcd", intact: true))
        coord.handleServerEvent(.auditVerified(entriesChecked: 12, headBlake3: "abcd", intact: false))

        #expect(coord.checkpoints.contains(where: { $0.id == "chk-2" }))
        #expect(coord.sessionDiffs.contains(where: { $0.path == "Sources/B.swift" }))
        #expect(coord.messages.contains(where: { $0.noticeTitle == "Context compacted" }))
        #expect(coord.messages.contains(where: { $0.noticeTitle == "Security alert" }))
        #expect(coord.messages.contains(where: { $0.noticeTitle == "Boost comparison" }))
        #expect(coord.messages.contains(where: { $0.noticeTitle == "Audit verified" }))
        #expect(coord.messages.contains(where: { $0.noticeTitle == "Audit warning" }))

        // Allow background refreshWorkbenchState tasks from .turnEnd events to settle before testing setModel/setPermissionMode.
        try await Task.sleep(nanoseconds: 60_000_000)

        // C5: remote .autoReview escalation blocked on pairedHarness
        await coord.setPermissionMode(.autoReview)
        #expect(coord.permissionMode == .readOnly)
        #expect(coord.bannerError != nil)
        coord.bannerError = nil
        await coord.setPermissionMode(.workspaceWrite)
        #expect(coord.permissionMode == .workspaceWrite)

        // Durable approvalRequested + approvalResolved while on pairedHarness updates per-harness badge
        let durableCh = ApprovalChallenge(
            challengeID: "appr-dur", sessionID: "rem-1", toolCallID: "tc-d", toolName: "bash",
            consequenceHeadline: "Check build", commandPreview: "cargo check", cwd: "/repo",
            riskTier: .low, sandboxKind: .seatbeltOrLandlock, argsBlake3: "00",
            issuedAtMs: 1000, expiresAtMs: Int64(Date().addingTimeInterval(300).timeIntervalSince1970 * 1000),
            minHoldMs: 0, macHex: "11"
        )
        coord.handleServerEvent(.durableEvent(sessionID: "rem-1", event: SessionEvent(seq: 35, timeMs: 3400, data: .approvalRequested(challenge: durableCh))))
        #expect(coord.pairedHarnesses.first(where: { $0.id == hid })?.hasPendingApproval == true)
        coord.handleServerEvent(.durableEvent(sessionID: "rem-1", event: SessionEvent(seq: 36, timeMs: 3500, data: .approvalResolved(challengeID: "appr-dur", approved: true, ruleSaved: nil))))
        #expect(coord.pairedHarnesses.first(where: { $0.id == hid })?.hasPendingApproval == false)
        try await Task.sleep(nanoseconds: 40_000_000)

        // selectModelForActiveTarget switches model WITHOUT disconnecting pairedHarness!
        await coord.selectModelForActiveTarget("glm-5.3")
        #expect(coord.activeTarget == .pairedHarness(id: hid))
        #expect(coord.selectedModelID == "glm-5.3")

        // Plan review, checkpoint rewind, workspace files, remote session open/rename/delete
        await coord.reviewActivePlan(decision: .requestChanges, feedback: "Add tests")
        #expect(coord.activePlan?.approved == false)
        await coord.reviewActivePlan(decision: .keepPlanning)
        #expect(coord.activePlan?.approved == nil)
        await coord.reviewActivePlan(decision: .approveAndBuild)
        #expect(coord.activePlan?.approved == true && coord.executionMode == .build)

        await coord.rewindToCheckpoint(id: "chk-1")
        await coord.requestWorkspaceFiles(query: "B.swift")
        #expect(coord.workspaceFiles.map(\.path) == ["Sources/B.swift"])

        await coord.openRemoteSession(mockRemoteSessions[1])
        await coord.renameRemoteSession(id: "rem-2", title: "Renamed Remote")
        #expect(coord.remoteSessions.first(where: { $0.id == "rem-2" })?.title == "Renamed Remote")
        await coord.deleteRemoteSession(id: "rem-2")
        #expect(!coord.remoteSessions.contains(where: { $0.id == "rem-2" }))

        // Forward imageAttachments + attachmentContents on submitPrompt, editMessage on edit, regenerateTurn on regenerate
        coord.activeHarnessSessionID = "rem-1"
        coord.isGenerating = false
        let photo = AttachedPhotoItem(filename: "screen.jpg", jpegData: Data([0xFF, 0xD8, 0xFF, 0xE0]))
        await coord.sendPrompt("Analyze screenshot", attachments: ["notes.txt"], attachmentContents: ["notes.txt": "line1"], photos: [photo])
        try await Task.sleep(nanoseconds: 60_000_000)

        coord.isGenerating = false
        coord.messages = [
            ChatMessage(id: "u1", role: .user, text: "Old prompt"),
            ChatMessage(id: "a1", role: .assistant, text: "Old answer")
        ]
        coord.beginEditingMessage(id: "u1")
        coord.composerDraft = "Edited prompt"
        await coord.sendDraft()
        let editDeadline = Date().addingTimeInterval(5.0)
        while coord.isGenerating && Date() < editDeadline {
            try await Task.sleep(nanoseconds: 15_000_000)
        }

        coord.isGenerating = false
        coord.messages = [
            ChatMessage(id: "u1", role: .user, text: "Edited prompt"),
            ChatMessage(id: "a1", role: .assistant, text: "Old answer")
        ]
        await coord.regenerateAssistantMessage(id: "a1")
        let regenDeadline = Date().addingTimeInterval(5.0)
        while coord.isGenerating && Date() < regenDeadline {
            try await Task.sleep(nanoseconds: 15_000_000)
        }

        let cmds = await transport.commands()
        #expect(cmds.contains(where: { if case .setModel(_, "glm-5.3", _) = $0 { return true }; return false }))
        #expect(cmds.contains(where: { if case .reviewPlan(_, .approveAndBuild, _) = $0 { return true }; return false }))
        #expect(cmds.contains(where: { if case .rewindCheckpoint(_, "chk-1") = $0 { return true }; return false }))
        #expect(cmds.contains(where: { if case .listWorkspaceFiles(_, "B.swift") = $0 { return true }; return false }))
        #expect(cmds.contains(where: { if case .renameSession("rem-2", "Renamed Remote") = $0 { return true }; return false }))
        #expect(cmds.contains(where: { if case .deleteSession("rem-2") = $0 { return true }; return false }))
        #expect(cmds.contains(where: { if case .submitPrompt(_, let p, _, let imgs) = $0 { return p.contains("line1") && imgs?.count == 1 }; return false }))
        #expect(cmds.contains(where: { if case .editMessage("rem-1", 0, "Edited prompt") = $0 { return true }; return false }))
        #expect(cmds.contains(where: { if case .regenerateTurn("rem-1") = $0 { return true }; return false }))

        // Preserve per-harness hasPendingApproval badge across target switches and restore on return!
        let pendingCh = ApprovalChallenge(
            challengeID: "appr-keep", sessionID: "rem-1", toolCallID: "tc-k", toolName: "bash",
            consequenceHeadline: "Run build", commandPreview: "cargo build", cwd: "/repo",
            riskTier: .low, sandboxKind: .seatbeltOrLandlock, argsBlake3: "00",
            issuedAtMs: 1000, expiresAtMs: Int64(Date().addingTimeInterval(300).timeIntervalSince1970 * 1000),
            minHoldMs: 0, macHex: "11"
        )
        coord.presentApproval(pendingCh)
        await coord.selectTarget(.zdrCloud)
        #expect(coord.pairedHarnesses.first(where: { $0.id == hid })?.hasPendingApproval == true)
        await coord.selectTarget(.pairedHarness(id: hid))
        #expect(coord.pendingApproval?.challengeID == "appr-keep")
        #expect(coord.isApprovalMinimized == true)
    }

    // MARK: 6. Resilient Device Login Polling, pollDeviceLoginNow, cloudAuthError & Account Balance Fallback

    @Test @MainActor
    func coordinatorResilientDeviceLoginAndBalanceFallback() async throws {
        let handlerID = "b12-auth-\(UUID().uuidString)"
        let pollAttempts = Build12AtomicInt(0)
        Build12URLProtocol.register(id: handlerID) { req in
            let url = req.url!
            func resp(_ status: Int, _ json: String) -> (HTTPURLResponse, Data) {
                (HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!, Data(json.utf8))
            }
            switch url.path {
            case "/api/cli/device":
                return resp(200, #"{"device_code":"dev-resilient","user_code":"ZXCV-9876","verification_uri":"https://zdr.sh/app/device","verification_uri_complete":"https://zdr.sh/app/device?code=ZXCV-9876","expires_in":300,"interval":0}"#)
            case "/api/cli/device/token":
                let n = pollAttempts.increment()
                if n == 1 {
                    throw URLError(.networkConnectionLost) // transient blip #1
                }
                if n == 2 {
                    return resp(503, #"{"error":"unavailable"}"#) // transient blip #2
                }
                return resp(200, #"{"api_key":"zdr_resilient_key_0123456789","account_name":"alessandro","base_url":"https://api.zdr.sh"}"#)
            case "/v1/me":
                // Non-owner key: balance_micros == 0 -> must fall back to /v1/usage!
                return resp(200, #"{"email":"dev@zdr.sh","slug":"dev","name":"Dev","balance_micros":0,"spent_micros":0}"#)
            case "/v1/usage":
                return resp(200, #"{"balance_eur":"18.75","today":{"spend_eur":"0.12","tokens":1000,"requests":5}}"#)
            case "/v1/models":
                return resp(200, #"{"data":[]}"#)
            case "/v1/beta":
                return resp(200, #"{"enabled":true,"microvm":true}"#)
            case "/v1/boxes":
                return resp(200, #"{"boxes":[{"id":"box-1","name":"dev-sandbox-eu","status":"running"}]}"#)
            case "/v1/boxes/dev-sandbox-eu/stop":
                return resp(200, "{}")
            default:
                return resp(200, "{}")
            }
        }
        defer { Build12URLProtocol.unregister(id: handlerID) }

        let cloud = try ZDRCloudTransport(session: Build12URLProtocol.makeSession(handlerID: handlerID))
        let suite = "sh.zdr.b12.auth.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            cloudTransport: cloud
        )
        coord.deviceLoginMinPollIntervalSeconds = 0.01

        _ = try await coord.startCloudDeviceLogin()
        await coord.waitForDeviceLoginIdleForTesting()

        // Survived 2 transient errors and signed in!
        #expect(coord.isCloudSignedIn)
        #expect(coord.cloudAuthError == nil)
        // Populated balance from /v1/usage fallback when /v1/me balance_micros == 0!
        #expect(coord.accountBalanceEur == 18.75)
        #expect(coord.cloudBetaEnabled == true)
        #expect(coord.cloudSandboxes.count == 1)

        // refreshAccountAndUsage & performCloudSandboxLifecycle
        await coord.refreshAccountAndUsage()
        #expect(coord.accountBalanceEur == 18.75)
        await coord.performCloudSandboxLifecycle(name: "dev-sandbox-eu", action: .stop)

        // pollDeviceLoginNow immediate poll & cancelCloudDeviceLogin(errorMessage:)
        await coord.signOutCloud()
        #expect(coord.accountBalanceEur == nil && coord.cloudSandboxes.isEmpty && !coord.cloudBetaEnabled)
        _ = try await coord.startCloudDeviceLogin()
        await coord.pollDeviceLoginNow()
        #expect(coord.isCloudSignedIn)

        await coord.signOutCloud()
        _ = try await coord.startCloudDeviceLogin()
        coord.cancelCloudDeviceLogin(errorMessage: "Sign-in was canceled in browser.")
        #expect(coord.cloudAuthState == .signedOut)
        #expect(coord.cloudAuthError == "Sign-in was canceled in browser.")
    }

    // MARK: 7. Cloud Sandbox Tool-Calling Agent Loop (ApprovalSheetView + Face ID + Tools)

    @Test @MainActor
    func cloudSandboxAgentLoopWithApprovalAndTools() async throws {
        let handlerID = "b12-agent-\(UUID().uuidString)"
        let chatRound = Build12AtomicInt(0)
        let execCalls = Build12AtomicInt(0)
        let writeCalls = Build12AtomicInt(0)

        Build12URLProtocol.register(id: handlerID) { req in
            let url = req.url!
            if url.path == "/v1/chat/completions" {
                let round = chatRound.increment()
                let sse: String
                if round == 1 {
                    // Round 1: call read_file, web_search, web_browse, run_command (high-risk!), and write_file (denied!)
                    sse = """
                    data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"tc_read","function":{"name":"read_file","arguments":"{\\"path\\":\\"Cargo.toml\\"}"}}]}}]}
                    data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"id":"tc_search","function":{"name":"web_search","arguments":"{\\"queries\\":[\\"rust 2024\\"]}"}}]}}]}
                    data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":2,"id":"tc_browse","function":{"name":"web_browse","arguments":"{\\"url\\":\\"https://zdr.sh\\"}"}}]}}]}
                    data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":3,"id":"tc_exec","function":{"name":"run_command","arguments":"{\\"command\\":\\"rm -rf /tmp/cache && echo ok\\"}"}}]}}]}
                    data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":4,"id":"tc_write","function":{"name":"write_file","arguments":"{\\"path\\":\\".env\\",\\"content\\":\\"SECRET=1\\"}"}}]}}]}
                    data: {"choices":[{"index":0,"finish_reason":"tool_calls"}]}
                    data: [DONE]

                    """
                } else {
                    sse = """
                    data: {"choices":[{"index":0,"delta":{"content":"Sandbox inspection finished cleanly."}}]}
                    data: {"choices":[{"index":0,"finish_reason":"stop"}]}
                    data: [DONE]

                    """
                }
                let headers = [
                    "Content-Type": "text/event-stream",
                    "Cache-Control": "no-store",
                    "X-Token-Retention": "zdr"
                ]
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!, Data(sse.utf8))
            }
            if url.path == "/v1/boxes/box-1/files" || url.path == "/v1/boxes/dev-sandbox-eu/files" {
                if req.httpMethod == "PUT" {
                    writeCalls.increment()
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data("{}".utf8))
                }
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/plain"])!, Data("[package]\nname = \"app\"".utf8))
            }
            if url.path == "/v1/boxes/box-1/exec/stream" || url.path == "/v1/boxes/dev-sandbox-eu/exec/stream" {
                execCalls.increment()
                let sse = "event: stdout\ndata: {\"stream\":\"stdout\",\"data\":\"ok\\n\"}\n\nevent: exit\ndata: {\"exit_code\":0,\"timed_out\":false,\"duration_ms\":42}\n\n"
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/event-stream"])!, Data(sse.utf8))
            }
            if url.path == "/v1/boxes/box-1/exec" || url.path == "/v1/boxes/dev-sandbox-eu/exec" {
                execCalls.increment()
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!, Data(#"{"stdout":"ok\n","stderr":"","exit_code":0}"#.utf8))
            }
            if url.path == "/v1/tools/search" {
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!, Data(#"{"results":[{"title":"Rust","url":"https://rust-lang.org","snippet":"Edition 2024"}]}"#.utf8))
            }
            if url.path == "/v1/tools/browse" {
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!, Data(#"{"url":"https://zdr.sh","title":"ZDR","content":"Docs","truncated":false}"#.utf8))
            }
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data("{}".utf8))
        }
        defer { Build12URLProtocol.unregister(id: handlerID) }

        let cloud = try ZDRCloudTransport(
            apiKey: "zdr_sandbox_key_0123456789",
            session: Build12URLProtocol.makeSession(handlerID: handlerID)
        )
        let bioGate = Build12MockBiometricGate(result: .success(true))
        let suite = "sh.zdr.b12.sandbox.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            biometricGate: bioGate,
            cloudTransport: cloud
        )
        coord.cloudAuthState = .signedIn(email: "dev@zdr.sh", accountName: "dev", balanceEur: 10.0)
        coord.cloudBetaEnabled = true
        coord.cloudSandboxes = [CloudSandboxSummary(id: "box-1", name: "dev-sandbox-eu", status: "running")]

        await coord.selectTarget(.cloudSandbox(id: "box-1", name: "dev-sandbox-eu"))
        #expect(!coord.activeTarget.isHarness)
        #expect(coord.activeTarget.isCloudSandbox)
        #expect(coord.activeTarget.isAgentTarget)
        #expect(coord.targetDisplayName == "dev-sandbox-eu")
        #expect(coord.targetSubtitle == "Cloud sandbox · Running")
        #expect(coord.starterPrompts.count == 4)

        // Start sandbox prompt (will pause at ApprovalChallenge #1 for high-risk run_command, then #2 for write_file!)
        await coord.sendPrompt("Inspect sandbox and clean cache")

        // Wait for Approval #1 (`run_command`, high risk -> requires Face ID!)
        var deadline = Date().addingTimeInterval(30.0)
        while Date() < deadline && coord.pendingApproval == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let approval1 = try #require(coord.pendingApproval)
        #expect(approval1.toolName == "run_command")
        #expect(approval1.riskTier == .high)
        #expect(approval1.sandboxKind == .firecrackerMicroVm)
        await coord.resolvePendingApproval(decision: .allowOnce)
        #expect(bioGate.calls.value == 1)

        // Wait for Approval #2 (`write_file` to `.env`, high risk -> deny it!)
        deadline = Date().addingTimeInterval(30.0)
        while Date() < deadline {
            if let ch = coord.pendingApproval, ch.challengeID != approval1.challengeID {
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let approval2 = try #require(coord.pendingApproval)
        #expect(approval2.toolName == "write_file")
        #expect(approval2.riskTier == .high)
        await coord.resolvePendingApproval(decision: .deny)

        // Wait for final round response
        deadline = Date().addingTimeInterval(30.0)
        while Date() < deadline && coord.isGenerating {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        #expect(execCalls.value == 1)
        #expect(writeCalls.value == 0) // Denied write_file was never executed!
        #expect(coord.messages.contains(where: { $0.role == .assistant && $0.text.contains("Sandbox inspection finished cleanly.") }))
        let toolNames = coord.messages.flatMap(\.toolCalls).map(\.name)
        #expect(toolNames.contains("read_file"))
        #expect(toolNames.contains("web_search"))
        #expect(toolNames.contains("web_browse"))
        #expect(toolNames.contains("run_command"))
        #expect(toolNames.contains("write_file"))
    }

    @Test @MainActor
    func cloudSandboxEdgeBranchesAndCoordinatorErrorPaths() async throws {
        // 1. Risk classifiers
        #expect(HarnessCoordinator.classifySandboxCommandRisk("ls -la") == .low)
        #expect(HarnessCoordinator.classifySandboxCommandRisk("cargo test") == .medium)
        #expect(HarnessCoordinator.classifySandboxCommandRisk("sudo rm -rf /tmp/x") == .high)
        #expect(HarnessCoordinator.classifySandboxWriteRisk("README.md") == .medium)
        #expect(HarnessCoordinator.classifySandboxWriteRisk("/etc/hosts") == .high)

        let handlerID = "b12-edge-\(UUID().uuidString)"
        let modeBox = Build12AtomicInt(0) // 1 = tool errors + approved write_file, 2 = chat 500 error
        Build12URLProtocol.register(id: handlerID) { req in
            let url = req.url!
            if url.path == "/v1/chat/completions" {
                let m = modeBox.increment()
                if m == 1 {
                    let sse = """
                    data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"t_w","function":{"name":"write_file","arguments":"{\\"path\\":\\"notes.txt\\",\\"content\\":\\"ok\\"}"}}]}}]}
                    data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"id":"t_empty_cmd","function":{"name":"run_command","arguments":"{}"}}]}}]}
                    data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":2,"id":"t_empty_rd","function":{"name":"read_file","arguments":"{}"}}]}}]}
                    data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":3,"id":"t_empty_wr","function":{"name":"write_file","arguments":"{}"}}]}}]}
                    data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":4,"id":"t_empty_sr","function":{"name":"web_search","arguments":"{}"}}]}}]}
                    data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":5,"id":"t_sr_single","function":{"name":"web_search","arguments":"{\\"query\\":\\"swift\\"}"}}]}}]}
                    data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":6,"id":"t_empty_br","function":{"name":"web_browse","arguments":"{}"}}]}}]}
                    data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":7,"id":"t_unknown","function":{"name":"unknown_tool","arguments":"{}"}}]}}]}
                    data: {"choices":[{"index":0,"finish_reason":"tool_calls"}]}
                    data: [DONE]

                    """
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/event-stream", "Cache-Control": "no-store", "X-Token-Retention": "zdr"])!, Data(sse.utf8))
                } else if m == 2 {
                    let sse = "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"Done edge round.\"}}]}\ndata: [DONE]\n\n"
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/event-stream", "Cache-Control": "no-store", "X-Token-Retention": "zdr"])!, Data(sse.utf8))
                }
                return (HTTPURLResponse(url: url, statusCode: 500, httpVersion: "HTTP/1.1", headerFields: nil)!, Data("err".utf8))
            }
            if (url.path == "/v1/boxes/b1/files" || url.path == "/v1/boxes/dev-eu/files") && req.httpMethod == "PUT" {
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data("{}".utf8))
            }
            if url.path == "/v1/tools/search" {
                return (HTTPURLResponse(url: url, statusCode: 500, httpVersion: "HTTP/1.1", headerFields: nil)!, Data())
            }
            if url.path == "/v1/beta" {
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!, Data(#"{"enabled":false}"#.utf8))
            }
            if url.path == "/api/cli/device" {
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!, Data(#"{"device_code":"dev-err","user_code":"ERR1-2222","verification_uri":"https://zdr.sh/app/device","verification_uri_complete":"https://zdr.sh/app/device?code=ERR1-2222","expires_in":300,"interval":60}"#.utf8))
            }
            if url.path == "/api/cli/device/token" {
                return (HTTPURLResponse(url: url, statusCode: 401, httpVersion: "HTTP/1.1", headerFields: nil)!, Data())
            }
            return (HTTPURLResponse(url: url, statusCode: 500, httpVersion: "HTTP/1.1", headerFields: nil)!, Data())
        }
        defer { Build12URLProtocol.unregister(id: handlerID) }

        let cloud = try ZDRCloudTransport(
            apiKey: "zdr_edge_key_0123456789",
            session: Build12URLProtocol.makeSession(handlerID: handlerID)
        )
        let suite = "sh.zdr.b12.edge.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            cloudTransport: cloud
        )

        // Signed-out guard on cloudSandbox
        await coord.selectTarget(.cloudSandbox(id: "b1", name: "dev-eu"))
        await coord.sendPrompt("Test signed out")
        #expect(coord.bannerError?.kind == .unauthorized)

        // Sign in and run edge round with attachments + approved write_file + missing args + unknown tool
        coord.cloudAuthState = .signedIn(email: "e@zdr.sh", accountName: "e", balanceEur: 5.0)
        await coord.sendPrompt("Run edge tools", attachments: ["a.txt"], attachmentContents: ["a.txt": "hello"])
        var deadline = Date().addingTimeInterval(30.0)
        while Date() < deadline && coord.pendingApproval == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coord.pendingApproval?.toolName == "write_file")
        await coord.resolvePendingApproval(decision: .allowOnce)

        deadline = Date().addingTimeInterval(30.0)
        while Date() < deadline && coord.isGenerating {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coord.messages.contains(where: { $0.text.contains("Done edge round.") }))

        // Stream 500 error on regenerate + retryLastTurn (user-tail) + retryConnection + lifecycle error + openSession switching to sandbox
        await coord.regenerateAssistantMessage()
        deadline = Date().addingTimeInterval(30.0)
        while Date() < deadline && coord.isGenerating {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coord.bannerError != nil)

        // retryLastTurn when last message is .user on .cloudSandbox
        coord.messages = [ChatMessage(role: .user, text: "Retry sandbox turn")]
        await coord.retryLastTurn()
        deadline = Date().addingTimeInterval(30.0)
        while Date() < deadline && coord.isGenerating {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        await coord.retryConnection()
        #expect(coord.cloudBetaEnabled == false && coord.cloudSandboxes.isEmpty)
        await coord.performCloudSandboxLifecycle(name: "dev-eu", action: .resume)

        // Switching to cloud and back via openSession restores .cloudSandbox target
        let sandboxSession = try #require(coord.sessions.first)
        await coord.selectTarget(.zdrCloud)
        coord.openSession(sandboxSession)
        #expect(coord.activeTarget.isCloudSandbox)

        // pollDeviceLoginNow non-transient error (401 -> unauthorized -> cloudAuthError)
        coord.cloudAuthState = .signedOut
        _ = try await coord.startCloudDeviceLogin()
        await coord.pollDeviceLoginNow()
        #expect(coord.cloudAuthState == .signedOut)
        #expect(coord.cloudAuthError != nil)

        // regenerateAssistantMessage on pairedHarness when activeHarnessSessionID == nil falls back to sendHarnessPrompt
        coord.activeTarget = .pairedHarness(id: "hns-nosess")
        coord.activeHarnessSessionID = nil
        coord.messages = [
            ChatMessage(id: "u-f", role: .user, text: "Try again"),
            ChatMessage(id: "a-f", role: .assistant, text: "Old")
        ]
        await coord.regenerateAssistantMessage(id: "a-f")

        // Remote agent failing transport error paths
        let failingTransport = Build12MockHarnessTransport { _ in
            throw ZDRTransportError.serverError(statusCode: 500)
        }
        coord.activeTarget = .pairedHarness(id: "hns-fail")
        coord.activeHarnessSessionID = "s-fail"
        try await coord.attachAndConnect(transport: failingTransport, pairedHarnessID: "hns-fail", hydrateStateOnConnect: false)
        await coord.selectModelForActiveTarget("glm-5.3")
        await coord.reviewActivePlan(decision: .approveAndBuild)
        await coord.rewindToCheckpoint(id: "chk-1")
        await coord.requestWorkspaceFiles(query: "a")
        await coord.openRemoteSession(SessionSummaryView(id: "s-fail", title: "T", cwd: "/", model: "m"))
        await coord.renameRemoteSession(id: "s-fail", title: "New")
        await coord.deleteRemoteSession(id: "s-fail")
        #expect(coord.bannerError != nil)

        // Empty-session WorkbenchState clears agent state
        coord.handleServerEvent(.workbenchState(snapshot: WorkbenchState(sessions: [], activeSession: nil)))
        #expect(coord.activePlan == nil && coord.todos.isEmpty && coord.sessionDiffs.isEmpty)

        // submitPairingURI looks up resolved Bonjour endpoint from discoveredPeers
        let hostSig = try MLDSA65.PrivateKey()
        let hostKem = try XWingKeypair()
        let hidRaw = Data(0x41..<0x51)
        let hidStr = "hns-" + hidRaw.map { String(format: "%02x", $0) }.joined()
        let fp = PairingCrypto.computeFingerprint(
            harnessSigPK: hostSig.publicKey.rawRepresentation,
            harnessStaticKemPK: hostKem.publicKeyRaw
        )
        let discoveryQR = try PairingQRParser.buildURI(
            harnessIDRaw: hidRaw,
            fingerprint: fp,
            pairingToken: try zdrRandomBytes(count: 32),
            expiresAtUnixSeconds: Int64(Date().addingTimeInterval(120).timeIntervalSince1970),
            lanEndpoint: nil,
            relayRoomID: nil,
            displayName: "bonjour-mac"
        )
        coord.discoveredPeers = [
            DiscoveredHarnessPeer(
                harnessID: hidStr,
                harnessIDBase64URL: "AAAAAAAAAAAAAAAAAAAAAA",
                fingerprintPrefix8: "aabbccdd",
                kind: .cli,
                displayName: "bonjour-mac",
                serviceName: "bonjour-mac",
                endpointDescription: "bonjour-mac",
                resolvedEndpoint: "127.0.0.1:47832"
            )
        ]
        #expect(await coord.resolvedBonjourEndpoint(forHarnessID: hidStr) == "127.0.0.1:47832")
        // Exercise submitPairingURI lookup path cleanly (fails fast against closed port or mock)
        let failingPairCoord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            wsConnector: Build12ClosureConnector { candidate in
                #expect(candidate.url.absoluteString.contains("127.0.0.1:47832"))
                throw ZDRTransportError.timeout
            },
            allowLoopbackForTesting: true
        )
        failingPairCoord.discoveredPeers = coord.discoveredPeers
        await failingPairCoord.submitPairingURI(discoveryQR)
        if case .failed = failingPairCoord.pairingState {} else {
            Issue.record("Expected pairing failure after Bonjour candidate was attempted")
        }
    }

    // MARK: 8. Deterministic QA Scenes & Copy Hygiene Compliance

    @Test @MainActor
    func newQAScenesAndCopyHygiene() {
        let bannedTokens = [
            "x25519", "ml-dsa", "ml-kem", "chacha", "blake3", "pqc",
            "post-quantum", "fips 204", "cnsa", "shirudo", "dsh", "dgx spark", "pico v2",
            "—", "→"
        ]

        for scene in ZDRQAScene.allCases {
            let suite = "sh.zdr.b12.qa.\(scene.rawValue).\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }

            let coord = HarnessCoordinator(
                keychain: InMemoryKeychainStorage(),
                userDefaults: defaults,
                allowLoopbackForTesting: true
            )
            coord.applyQAScene(scene)

            var allStrings = [
                coord.targetDisplayName,
                coord.targetSubtitle,
                coord.composerPlaceholder,
                coord.activeModelDisplayName
            ] + coord.starterPrompts
            if let v = coord.activeStatusVerb { allStrings.append(v) }
            if let b = coord.bannerError?.message { allStrings.append(b) }
            if let p = coord.activePlan {
                allStrings.append(p.title)
                allStrings.append(p.summary)
                allStrings.append(contentsOf: p.steps.map(\.title))
            }
            allStrings.append(contentsOf: coord.todos.map(\.content))
            for m in coord.messages {
                allStrings.append(m.text)
                if let r = m.reasoning { allStrings.append(r) }
                for t in m.toolCalls {
                    allStrings.append(t.title)
                    allStrings.append(t.summary)
                }
            }

            for text in allStrings {
                let low = text.lowercased()
                for banned in bannedTokens {
                    #expect(!low.contains(banned), "Forbidden token '\(banned)' in QA scene \(scene.rawValue): \(text)")
                }
            }

            if scene == .canvasAgentPlan {
                #expect(coord.activePlan != nil)
                #expect(coord.activePlan?.approved == nil)
                #expect(coord.todos.count == 4)
                #expect(coord.activeGitDirty == true)
                #expect(coord.sessionDiffs.count == 2)
                #expect(coord.checkpoints.count == 2)
                #expect(coord.remoteSessions.count == 3)
                #expect(coord.workspaceFiles.count == 5)
            } else if scene == .cloudSandbox {
                #expect(coord.activeTarget.isCloudSandbox)
                #expect(coord.targetDisplayName == "dev-sandbox-eu")
                #expect(coord.cloudBetaEnabled == true)
                #expect(coord.cloudSandboxes.count == 3)
                #expect(coord.cloudSandboxes.contains(where: { $0.isSuspended }))
                #expect(coord.messages.flatMap(\.toolCalls).count == 2)
            } else if scene == .harnessSwitcher || scene == .sessionDrawer {
                #expect(coord.remoteSessions.count == 3)
                #expect(coord.cloudSandboxes.count == 3)
                #expect(coord.cloudBetaEnabled == true)
            }
        }
    }
}
