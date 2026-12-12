import AVFoundation
import CryptoKit
import Foundation
import Network
import Speech
import Testing
@testable import ZDRProtocol
import ZDRCrypto

// MARK: - Test Doubles for Deep Branch Coverage

private final class DeepHTTPRegistry: @unchecked Sendable {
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

private final class DeepHTTPURLProtocol: URLProtocol, @unchecked Sendable {
    private static let registry = DeepHTTPRegistry()

    static func register(host: String, handler: @escaping DeepHTTPRegistry.Handler) {
        registry.register(host: host, handler: handler)
    }

    static func unregister(host: String) {
        registry.unregister(host: host)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return registry.handler(for: host) != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let host = request.url?.host, let handler = Self.registry.handler(for: host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        do {
            let (resp, data) = try handler(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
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

private actor DeepMemorySocket: RemoteWebSocketLink {
    private var incoming: [RemoteSocketMessage] = []
    private var waiters: [CheckedContinuation<RemoteSocketMessage, Error>] = []
    private var closed = false
    private weak var peer: DeepMemorySocket?

    func link(_ other: DeepMemorySocket) { self.peer = other }

    func enqueue(_ msg: RemoteSocketMessage) {
        guard !closed else { return }
        if !waiters.isEmpty {
            waiters.removeFirst().resume(returning: msg)
        } else {
            incoming.append(msg)
        }
    }

    func send(_ message: RemoteSocketMessage) async throws {
        guard !closed, let peer else { throw ZDRTransportError.notConnected }
        await peer.enqueue(message)
    }

    func receive() async throws -> RemoteSocketMessage {
        if !incoming.isEmpty { return incoming.removeFirst() }
        if closed { throw ZDRTransportError.notConnected }
        return try await withCheckedThrowingContinuation { waiters.append($0) }
    }

    func close() async {
        guard !closed else { return }
        closed = true
        let pending = waiters
        waiters.removeAll()
        for w in pending { w.resume(throwing: ZDRTransportError.notConnected) }
    }
}

private final class DeepConnector: RemoteWebSocketConnector, @unchecked Sendable {
    let handler: @Sendable (RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink
    init(_ handler: @escaping @Sendable (RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink) {
        self.handler = handler
    }
    func connect(to candidate: RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink {
        try await handler(candidate)
    }
}

private final class DeepPathMonitor: RemoteNetworkPathMonitoring, @unchecked Sendable {
    let pathStream: AsyncStream<RemoteNetworkPathSnapshot>
    private let cont: AsyncStream<RemoteNetworkPathSnapshot>.Continuation
    init() {
        let (s, c) = AsyncStream<RemoteNetworkPathSnapshot>.makeStream()
        self.pathStream = s
        self.cont = c
    }
    func start() {}
    func stop() { cont.finish() }
    func yield(_ snapshot: RemoteNetworkPathSnapshot) { cont.yield(snapshot) }
}

private final class DeepBiometricGate: BiometricAuthenticating, @unchecked Sendable {
    let result: Result<Bool, Error>
    init(_ result: Result<Bool, Error>) { self.result = result }
    func confirmHighRiskApproval(reason: String) async throws -> Bool {
        _ = reason
        return try result.get()
    }
}

private final class DeepHarnessTransport: HarnessTransport, @unchecked Sendable {
    let mode: HarnessTransportMode
    let stateStream: AsyncStream<TransportConnectionState>
    let eventStream: AsyncThrowingStream<ServerEvent, Error>
    private let stateCont: AsyncStream<TransportConnectionState>.Continuation
    private let eventCont: AsyncThrowingStream<ServerEvent, Error>.Continuation
    private let lock = NSLock()
    var sendHandler: (@Sendable (ClientCommand, String) throws -> ServerEvent)?

    init(mode: HarnessTransportMode = .remoteLAN(harnessID: "hns-deep", endpoint: "192.168.1.44:4195")) {
        self.mode = mode
        let (sStream, sCont) = AsyncStream<TransportConnectionState>.makeStream()
        let (eStream, eCont) = AsyncThrowingStream<ServerEvent, Error>.makeStream()
        self.stateStream = sStream
        self.stateCont = sCont
        self.eventStream = eStream
        self.eventCont = eCont
    }

    func connect() async throws {
        stateCont.yield(.connected(serverVersion: "0.1.0", zdrEnforced: true))
    }

    func disconnect() async {
        stateCont.yield(.disconnected)
        stateCont.finish()
        eventCont.finish()
    }

    func send(_ command: ClientCommand, requestID: String) async throws -> ServerEvent {
        if let h = lock.withLock({ sendHandler }) {
            return try h(command, requestID)
        }
        return .workbenchState(snapshot: WorkbenchState())
    }

    func emitState(_ s: TransportConnectionState) { stateCont.yield(s) }
    func emitEvent(_ e: ServerEvent) { eventCont.yield(e) }
    func failEvents(_ err: Error) { eventCont.finish(throwing: err) }
}

private final class DeepVoiceEngine: ZDRVoiceDictationEngine, @unchecked Sendable {
    let isOnDeviceRecognitionAvailable = true
    private let lock = NSLock()
    var cancelCount = 0
    var stopCount = 0

    func startDictation(locale: Locale) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        _ = locale
        return AsyncThrowingStream { cont in
            cont.yield(.started)
            cont.yield(.partialTranscript("dictated text"))
        }
    }

    func stopDictation() async { lock.withLock { stopCount += 1 } }
    func cancelDictation() async { lock.withLock { cancelCount += 1 } }
    var cancels: Int { lock.withLock { cancelCount } }
}

private final class DeepImageGen: OnDeviceImageGenerating, @unchecked Sendable {
    let handler: @Sendable (String, ZDRImageStyle) async throws -> Data
    init(_ handler: @escaping @Sendable (String, ZDRImageStyle) async throws -> Data) { self.handler = handler }
    func generatePNG(prompt: String, style: ZDRImageStyle) async throws -> Data {
        try await handler(prompt, style)
    }
}

private final class DeepCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func next() -> Int { lock.withLock { n += 1; return n } }
}

// MARK: - Minimal PQC Harness Server Helper for RemotePQC Branch Tests

private struct DeepMockHarness {
    let harnessIDRaw: Data
    let harnessID: String
    let sigPriv: MLDSA65.PrivateKey
    let kemPriv: XWingKeypair
    let pairPSK: Data
    let record: PairedHarnessRecord

    init(lanHint: String? = "127.0.0.1:4195") throws {
        self.harnessIDRaw = Data(0x40..<0x50)
        self.harnessID = "hns-" + ZDRHex.encode(harnessIDRaw)
        self.sigPriv = try MLDSA65.PrivateKey()
        self.kemPriv = try XWingKeypair()
        self.pairPSK = Data(repeating: 0x77, count: 32)
        self.record = PairedHarnessRecord(
            harnessIDRaw: harnessIDRaw,
            displayName: "deep-mac",
            harnessSigPK: sigPriv.publicKey.rawRepresentation,
            harnessStaticKemPK: kemPriv.publicKeyRaw,
            pairPSK: pairPSK,
            lanHint: lanHint,
            relayAccountBound: true,
            pairedAtMs: 1_796_598_000_000
        )
    }

    func acceptHandshake(
        on serverSocket: DeepMemorySocket,
        clientDeviceID: String,
        clientSigPK: Data,
        readyEvent: ServerEvent = .ready(serverVersion: "0.1.0", pqcSuite: "xwing", zdrEnforced: true),
        corruptReadyAsText: Bool = false,
        wrongReadyFrameType: Bool = false
    ) async throws -> XWingSession {
        _ = clientDeviceID
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        let helloMsg = try await serverSocket.receive()
        let helloData: Data
        switch helloMsg {
        case .text(let s): helloData = Data(s.utf8)
        case .binary(let d): helloData = d
        }
        let clientHello = try decoder.decode(ClientHelloMessage.self, from: helloData)
        let clientPubKey = try MLDSA65.PublicKey(rawRepresentation: clientSigPK)
        var (serverHello, pendingSession) = try XWingServerHandshake.accept(
            clientHello: clientHello,
            harnessIDRaw: harnessIDRaw,
            harnessSigKey: sigPriv,
            harnessStaticKemKey: kemPriv,
            pairedDeviceSigPK: clientPubKey,
            pairPSK: pairPSK
        )
        let shJSON = String(data: try encoder.encode(serverHello), encoding: .utf8)!
        try await serverSocket.send(.text(shJSON))

        let finishedMsg = try await serverSocket.receive()
        guard case .binary(let finData) = finishedMsg else {
            throw ZDRTransportError.protocolViolation
        }
        var session = try pendingSession.verifyClientFinished(finData)

        if corruptReadyAsText {
            try await serverSocket.send(.text("not-binary"))
            return session
        }
        if wrongReadyFrameType {
            let pong = try session.seal(frameType: .keepalivePong, plaintext: Data())
            try await serverSocket.send(.binary(pong))
            return session
        }

        let readyPayload = try encoder.encode(RemoteEventEnvelope(replyTo: nil, event: readyEvent))
        let readyFrame = try session.seal(frameType: .serverEvent, plaintext: readyPayload)
        try await serverSocket.send(.binary(readyFrame))
        return session
    }
}

// MARK: - Minimal Local TCP HTTP + WebSocket Server for Loopback Error Branches

private final class MiniLoopbackWSServer: @unchecked Sendable {
    enum Behavior: Sendable {
        case sendNonReadyFirstEvent
        case sendUnverifiedZDRReady
        case sendBinaryInvalidJSON
        case sendBinaryReadyThenDrop
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "sh.zdr.tests.mini-ws")
    private let behavior: Behavior
    private(set) var port: UInt16 = 0

    init(behavior: Behavior) throws {
        self.behavior = behavior
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: 0)
        let l = try NWListener(using: params)
        self.listener = l

        final class PortBox: @unchecked Sendable { var port: UInt16 = 0 }
        let sema = DispatchSemaphore(value: 0)
        let box = PortBox()
        l.stateUpdateHandler = { state in
            if case .ready = state {
                box.port = l.port?.rawValue ?? 0
                sema.signal()
            } else if case .failed = state {
                sema.signal()
            }
        }
        l.newConnectionHandler = { [weak self] conn in
            self?.handle(conn)
        }
        l.start(queue: queue)
        sema.wait()
        guard box.port > 0 else {
            throw ZDRTransportError.serverHealthCheckFailed
        }
        self.port = box.port
    }

    func stop() { listener.cancel() }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self, let data, let reqStr = String(data: data, encoding: .utf8) else {
                conn.cancel()
                return
            }
            let firstLine = reqStr.split(separator: "\r\n").first.map(String.init) ?? ""
            if firstLine.contains("/v1/daemon/health") {
                let body = "{\"status\":\"ok\",\"version\":\"0.1.0\",\"zdr_enforced\":true}"
                let resp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
                return
            }
            if firstLine.contains("/v1/daemon/events") {
                var wsKey = ""
                for line in reqStr.split(separator: "\r\n") {
                    if line.lowercased().hasPrefix("sec-websocket-key:") {
                        wsKey = line.dropFirst("sec-websocket-key:".count).trimmingCharacters(in: .whitespaces)
                    }
                }
                let accept = Data(Insecure.SHA1.hash(data: Data((wsKey + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
                let upgrade = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"

                let payload: Data
                let opcode: UInt8
                switch self.behavior {
                case .sendNonReadyFirstEvent:
                    opcode = 0x81 // text
                    payload = Data("{\"kind\":\"workspace-files\",\"files\":[]}".utf8)
                case .sendUnverifiedZDRReady:
                    opcode = 0x81
                    payload = Data("{\"kind\":\"ready\",\"server_version\":\"0.1.0\",\"pqc_suite\":\"xwing\",\"zdr_enforced\":false}".utf8)
                case .sendBinaryInvalidJSON:
                    opcode = 0x82 // binary
                    payload = Data("not-valid-json".utf8)
                case .sendBinaryReadyThenDrop:
                    opcode = 0x82 // binary
                    payload = Data("{\"kind\":\"ready\",\"server_version\":\"0.1.0\",\"pqc_suite\":\"xwing\",\"zdr_enforced\":true}".utf8)
                }

                var frame = Data([opcode])
                if payload.count < 126 {
                    frame.append(UInt8(payload.count))
                } else {
                    frame.append(126)
                    frame.append(UInt8((payload.count >> 8) & 0xFF))
                    frame.append(UInt8(payload.count & 0xFF))
                }
                frame.append(payload)

                var combined = Data(upgrade.utf8)
                combined.append(frame)
                conn.send(content: combined, completion: .contentProcessed { _ in
                    if self.behavior == .sendBinaryReadyThenDrop {
                        self.queue.asyncAfter(deadline: .now() + 0.03) {
                            conn.cancel()
                        }
                    }
                })
                return
            }
            conn.cancel()
        }
    }
}

// MARK: - Deep Branch Coverage Suite

@Suite("Deep Branch Coverage: Coordinator, RemotePQC, Loopback, Cloud & Voice")
struct DeepBranchCoverageTests {

    @Test("HarnessCoordinator device login polling covers pending, slowDown, approved, denied, expired, keyLimit, and errors")
    @MainActor
    func coordinatorDeviceLoginPollingAllBranches() async throws {
        let outcomes: [(String, [Int], CloudAuthState?)] = [
            ("approved", [428, 429, 200], nil),
            ("denied", [403], .signedOut),
            ("expired", [400], .signedOut),
            ("keylimit", [409], .signedOut),
            ("error", [500], .signedOut)
        ]

        for (label, pollCodes, expectedFinal) in outcomes {
            let host = "dl-\(label)-\(UUID().uuidString.lowercased()).test"
            defer { DeepHTTPURLProtocol.unregister(host: host) }
            let counter = DeepCounter()

            DeepHTTPURLProtocol.register(host: host) { req in
                let url = req.url!
                if url.path.hasSuffix("/api/cli/device") {
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                    let body = """
                    {"device_code":"dc-1","user_code":"ABCD-1234","verification_uri":"https://zdr.sh/app/device","verification_uri_complete":"https://zdr.sh/app/device?code=ABCD-1234","expires_in":60,"interval":0}
                    """
                    return (resp, Data(body.utf8))
                }
                if url.path.hasSuffix("/api/cli/device/token") {
                    let idx = min(counter.next() - 1, pollCodes.count - 1)
                    let code = pollCodes[idx]
                    let resp = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: ["Retry-After": "0"])!
                    let body = "{\"api_key\":\"zdr_approved_key_0123456789abcdef\",\"account_name\":\"Alex\"}"
                    return (resp, Data(body.utf8))
                }
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                if url.path.hasSuffix("/v1/me") {
                    return (resp, Data("{\"email\":\"alex@zdr.sh\",\"name\":\"Alex\",\"balance_micros\":5000000}".utf8))
                }
                return (resp, Data("{\"data\":[{\"id\":\"glm-5.3\",\"name\":\"GLM 5.3\",\"context_length\":1048576,\"max_output_tokens\":131072}]}".utf8))
            }

            let session = ZDRURLSessionFactory.makeEphemeralTLS13Session(protocolClasses: [DeepHTTPURLProtocol.self])
            let origin = URL(string: "https://\(host)")!
            let cloud = try ZDRCloudTransport(appOrigin: origin, apiOrigin: origin, session: session)
            let suiteName = "sh.zdr.tests.dl.\(label).\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suiteName)!
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let coord = HarnessCoordinator(
                keychain: InMemoryKeychainStorage(),
                userDefaults: defaults,
                cloudTransport: cloud
            )
            coord.deviceLoginMinPollIntervalSeconds = 0.01
            let url = try await coord.startCloudDeviceLogin()
            #expect(url.host == "zdr.sh")
            await coord.waitForDeviceLoginIdleForTesting()

            if label == "approved" {
                #expect(coord.isCloudSignedIn == true)
            } else {
                #expect(coord.cloudAuthState == expectedFinal)
                #expect(coord.bannerError != nil)
            }
        }
    }

    @Test("HarnessCoordinator covers sendHarnessPrompt, harness session switching, active burn, attachments, image errors, approvals, and error mapping")
    @MainActor
    func coordinatorHarnessAndErrorBranches() async throws {
        let keychain = InMemoryKeychainStorage()
        let suiteName = "sh.zdr.tests.deep.coord.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let vaultDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-deep-vault-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: vaultDir)
        }

        let voice = DeepVoiceEngine()
        let imgGen = DeepImageGen { prompt, _ in
            if prompt == "generic-err" {
                throw NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Boom sk-123456789012345678901234"])
            }
            if prompt == "cancel-inside" {
                throw CancellationError()
            }
            return OnDeviceImageGenerator.makeSampleArchitecturalLandscapePNG(size: 64)
        }

        // Cloud mock for attachmentContents & mid-stream error
        let host = "deep-cloud-\(UUID().uuidString.lowercased()).test"
        defer { DeepHTTPURLProtocol.unregister(host: host) }
        DeepHTTPURLProtocol.register(host: host) { req in
            let url = req.url!
            if url.path.contains("/v1/chat/completions") {
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/event-stream", "X-Token-Retention": "zdr"]
                )!
                return (resp, Data("data: {\"choices\":[{\"delta\":{\"content\":\"Attached ok\"}}]}\n\ndata: [DONE]\n\n".utf8))
            }
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            if url.path.contains("/v1/me") {
                return (resp, Data("{\"email\":\"deep@zdr.sh\",\"name\":\"Deep\"}".utf8))
            }
            return (resp, Data("{\"data\":[]}".utf8))
        }
        let cloudSession = ZDRURLSessionFactory.makeEphemeralTLS13Session(protocolClasses: [DeepHTTPURLProtocol.self])
        let cloud = try ZDRCloudTransport(appOrigin: URL(string: "https://\(host)")!, apiOrigin: URL(string: "https://\(host)")!, session: cloudSession)

        let coord = HarnessCoordinator(
            keychain: keychain,
            userDefaults: defaults,
            biometricGate: DeepBiometricGate(.success(false)),
            cloudTransport: cloud,
            vaultDirectoryURL: vaultDir,
            imageGenerator: imgGen,
            voiceDictationEngine: voice
        )

        // Signed-out cloud prompt sets unauthorized bannerError
        await coord.sendPrompt("Hello signed out")
        #expect(coord.bannerError?.kind == .unauthorized)

        // Empty /image slash command & empty generateImage
        await coord.sendPrompt("/image")
        #expect(coord.bannerError?.message == ZDRImageGenerationError.emptyPrompt.localizedDescription)
        await coord.generateImage(prompt: "   ")
        #expect(coord.bannerError?.message == ZDRImageGenerationError.emptyPrompt.localizedDescription)

        // Non-ZDR error & CancellationError in image generation
        await coord.generateImage(prompt: "generic-err", style: .illustration)
        let imgErrDeadline = Date().addingTimeInterval(15.0)
        while coord.isGenerating && Date() < imgErrDeadline { try? await Task.sleep(nanoseconds: 10_000_000) }
        #expect(!coord.isGenerating)
        #expect(coord.messages.last?.generatedImages.first?.errorMessage?.contains("[REDACTED:") == true)

        await coord.generateImage(prompt: "cancel-inside", style: .sketch)
        let imgCancelDeadline = Date().addingTimeInterval(15.0)
        while coord.isGenerating && Date() < imgCancelDeadline { try? await Task.sleep(nanoseconds: 10_000_000) }
        #expect(!coord.isGenerating)
        #expect(coord.messages.last?.generatedImages.first?.errorMessage == ZDRImageGenerationError.cancelled.localizedDescription)

        // Sign in and send draft with attachmentContents while dictating -> stops dictation & sends!
        try await coord.signInWithAPIKey("zdr_deep_test_key_0123456789abcdef")
        coord.toggleVoiceDictation()
        let dictDeadline = Date().addingTimeInterval(10.0)
        while coord.composerDraft.isEmpty && Date() < dictDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        coord.addAttachment(name: "Notes.md", textContent: "Hello attachment")
        await coord.sendDraft()
        let draftDeadline = Date().addingTimeInterval(15.0)
        while coord.isGenerating && Date() < draftDeadline { try? await Task.sleep(nanoseconds: 10_000_000) }
        #expect(!coord.isGenerating)
        #expect(coord.messages.last?.text == "Attached ok")

        // cancelVoiceDictation while active
        coord.toggleVoiceDictation()
        try await Task.sleep(nanoseconds: 20_000_000)
        coord.cancelVoiceDictation()
        let cancelDeadline = Date().addingTimeInterval(5.0)
        while voice.cancels < 1 && Date() < cancelDeadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(voice.cancels >= 1)

        // All handleTransportError branches
        coord.handleTransportError(ZDRTransportError.unauthorized); #expect(coord.bannerError?.kind == .unauthorized)
        coord.handleTransportError(ZDRTransportError.zdrRouteUnavailable); #expect(coord.bannerError?.kind == .zdrBlocked)
        coord.handleTransportError(ZDRTransportError.insufficientBalance); #expect(coord.bannerError?.kind == .insufficientBalance)
        coord.handleTransportError(ZDRTransportError.rateLimited(retryAfterSeconds: 2)); #expect(coord.bannerError?.kind == .rateLimited)
        coord.handleTransportError(ZDRTransportError.timeout); #expect(coord.bannerError?.kind == .offline)
        coord.handleTransportError(ZDRTransportError.serverError(statusCode: 500)); #expect(coord.bannerError?.kind == .general)
        coord.handleTransportError(NSError(domain: "x", code: 1, userInfo: [NSLocalizedDescriptionKey: "Key sk-123456789012345678901234"]))
        #expect(coord.bannerError?.message.contains("[REDACTED:") == true)

        // Harness target: offline sendPrompt, connected sendHarnessPrompt (createSession + submitPrompt + regenerate + retry), command errors, active burn
        coord.activeTarget = .loopback(port: 4195, token: String(repeating: "a", count: 40))
        await coord.sendPrompt("Offline prompt")
        #expect(coord.bannerError?.kind == .offline)

        let transport = DeepHarnessTransport()
        let failCommands = LockedBool(false)
        transport.sendHandler = { cmd, _ in
            if failCommands.get() {
                throw ZDRTransportError.serverError(statusCode: 500)
            }
            switch cmd {
            case .createSession:
                return .sessionCreated(header: SessionHeader(id: "session-h-new", createdAt: 1000, cwd: "/repo"))
            case .submitPrompt:
                return .durableEvent(sessionID: "session-h-new", event: SessionEvent(seq: 1, timeMs: 1000, data: .turnEnd(turnID: "t1", reason: .completed)))
            default:
                return .workbenchState(snapshot: WorkbenchState(
                    activeSession: ActiveSessionView(
                        id: "session-h-new",
                        title: "Harness",
                        cwd: "/repo",
                        model: "deepseek-v4.1-flash",
                        transcript: [
                            .user(text: "Build", attachments: [], tsMs: 1000),
                            .assistant(model: "deepseek-v4.1-flash", reasoning: nil, text: "Built.", tsMs: 2000)
                        ]
                    )
                ))
            }
        }
        try await coord.attachAndConnect(transport: transport, pairedHarnessID: nil, hydrateStateOnConnect: false)
        coord.activeHarnessSessionID = nil
        await coord.sendPrompt("Run build")
        let harnessSendDeadline = Date().addingTimeInterval(15.0)
        while coord.isGenerating && Date() < harnessSendDeadline { try? await Task.sleep(nanoseconds: 10_000_000) }
        #expect(!coord.isGenerating)
        #expect(coord.activeHarnessSessionID == "session-h-new")

        // Regenerate & retry on harness target
        await coord.regenerateAssistantMessage()
        let regenDeadline = Date().addingTimeInterval(15.0)
        while coord.isGenerating && Date() < regenDeadline { try? await Task.sleep(nanoseconds: 10_000_000) }
        #expect(!coord.isGenerating)
        coord.messages.append(ChatMessage(role: .user, text: "Retry me"))
        await coord.retryLastTurn()
        let retryDeadline = Date().addingTimeInterval(15.0)
        while coord.isGenerating && Date() < retryDeadline { try? await Task.sleep(nanoseconds: 10_000_000) }
        #expect(!coord.isGenerating)

        // Biometric decline & transport failure in resolvePendingApproval + deny decision
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let highChallenge = ApprovalChallenge(
            challengeID: "appr-h", sessionID: "session-h-new", toolCallID: "c1", toolName: "bash",
            consequenceHeadline: "Clean", commandPreview: "rm -rf build", cwd: "/repo",
            riskTier: .high, sandboxKind: .seatbeltOrLandlock, argsBlake3: "aa",
            issuedAtMs: nowMs, expiresAtMs: nowMs + 60_000, minHoldMs: 900, macHex: "bb"
        )
        coord.presentApproval(highChallenge)
        await coord.resolvePendingApproval(decision: .allowOnce) // biometric returns false
        #expect(coord.approvalState == .pending)
        await coord.resolvePendingApproval(decision: .deny) // deny bypasses biometrics
        #expect(coord.approvalState == .denied)

        // Command error catch branches
        failCommands.set(true)
        await coord.setReasoningEffort(.low)
        await coord.setExecutionMode(.plan)
        await coord.setPermissionMode(.readOnly)
        await coord.selectModel("glm-5.3")
        coord.presentApproval(highChallenge)
        await coord.resolvePendingApproval(decision: .deny) // transport send throws
        #expect(coord.approvalErrorMessage != nil)
        coord.clearApprovalState()

        // State stream events & eventStream failure
        transport.emitState(.reconnecting(attempt: 1))
        transport.emitState(.failed(.timeout))
        transport.emitState(.disconnected)
        transport.failEvents(ZDRTransportError.networkFailure("dropped"))
        try await Task.sleep(nanoseconds: 20_000_000)

        // Active session burn while dictating on harness target + openSession re-selecting active session
        coord.activeSheet = .sessionDrawer
        if let active = coord.sessions.first(where: { $0.id == coord.activeSessionID }) {
            coord.openSession(active)
            #expect(coord.activeSheet == nil)
        }
        coord.toggleVoiceDictation()
        try await Task.sleep(nanoseconds: 15_000_000)
        await coord.burnSession(id: coord.activeSessionID)
        #expect(coord.messages.isEmpty)
        #expect(coord.activeHarnessSessionID == nil)

        // Open cloud session while currently on harness target -> disconnects harness cleanly
        let cloudSessionRec = ConversationSession(id: "s-cloud-back", title: "Cloud", targetName: "ZDR Cloud", targetIsHarness: false)
        coord.sessions.append(cloudSessionRec)
        coord.openSession(cloudSessionRec)
        #expect(coord.activeTarget == .zdrCloud)
    }

    @Test("HarnessCoordinator covers paired harness reload, Bonjour peer reconciliation, live PQC connect/resume/revoke, and pairing confirm")
    @MainActor
    func coordinatorPairedHarnessAndPairingLifecycle() async throws {
        let keychain = InMemoryKeychainStorage()
        let identityStore = DeviceIdentityStore(keychain: keychain)
        let pairedStore = PairedHarnessStore(keychain: keychain)
        let identity = try await identityStore.loadOrCreateIdentity()
        let mockHarness = try DeepMockHarness()
        try await pairedStore.save(mockHarness.record)

        let pathMonitor = DeepPathMonitor()
        let connector = DeepConnector { _ in
            let client = DeepMemorySocket()
            let server = DeepMemorySocket()
            await client.link(server)
            await server.link(client)
            _ = Task<Void, Never> {
                do {
                    var sess = try await mockHarness.acceptHandshake(
                        on: server,
                        clientDeviceID: identity.deviceID,
                        clientSigPK: identity.publicKeyRaw
                    )
                    let enc = JSONEncoder()
                    let dec = JSONDecoder()
                    while true {
                        let msg = try await server.receive()
                        guard case .binary(let frame) = msg else { continue }
                        let (hdr, pt) = try sess.open(frame)
                        if hdr.frameType == .commandEnvelope {
                            let cmd = try dec.decode(RemoteCommandEnvelope.self, from: pt)
                            let ev = ServerEvent.workbenchState(snapshot: WorkbenchState(
                                activeSession: ActiveSessionView(id: "session-pqc-1", title: "Remote", cwd: "/repo", gitBranch: "main", model: "deepseek-v4.1-flash")
                            ))
                            let replyPayload = try enc.encode(RemoteEventEnvelope(replyTo: cmd.requestID, event: ev))
                            let replyFrame = try sess.seal(frameType: .serverEvent, plaintext: replyPayload)
                            try await server.send(.binary(replyFrame))
                        } else if hdr.frameType == .revokePairing || hdr.frameType == .sessionClose {
                            await server.close()
                            return
                        }
                    }
                } catch {}
            }
            return client
        }

        let suiteName = "sh.zdr.tests.deep.paired.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let coord = HarnessCoordinator(
            keychain: keychain,
            userDefaults: defaults,
            wsConnector: connector,
            networkPathMonitor: pathMonitor,
            allowLoopbackForTesting: true
        )

        // Reload paired harnesses + reconcile discovered Bonjour peers
        await coord.reloadPairedHarnesses()
        #expect(coord.pairedHarnesses.count == 1)
        let peer = DiscoveredHarnessPeer(
            harnessID: mockHarness.harnessID,
            harnessIDBase64URL: "a",
            fingerprintPrefix8: "01020304",
            kind: .desktop,
            displayName: "deep-mac",
            serviceName: "deep-mac",
            endpointDescription: "127.0.0.1:4195"
        )
        coord.discoveredPeers = [peer]
        coord.reconcileDiscoveredPeers([peer])
        #expect(coord.pairedHarnesses.first?.isOnline == true)
        await coord.reloadPairedHarnesses() // merges existing online status

        // Connect paired harness via selectTarget -> full PQC handshake + getState hydration!
        await coord.selectTarget(.pairedHarness(id: mockHarness.harnessID))
        #expect(coord.isHarnessConnected == true)
        #expect(coord.activeWorkspaceCwd == "/repo")

        // Deliver a network path snapshot while connected to RemotePQCHarnessTransport
        pathMonitor.yield(RemoteNetworkPathSnapshot(isSatisfied: true, usesWiFi: true))

        // Open a harness session record to exercise resumeHarnessSession
        let hSession = ConversationSession(
            id: "session-pqc-2",
            title: "Second Remote",
            targetName: "deep-mac",
            targetIsHarness: true,
            harnessID: mockHarness.harnessID
        )
        coord.sessions.append(hSession)
        coord.openSession(hSession)
        try await Task.sleep(nanoseconds: 40_000_000)

        // Switching connection preference while connected triggers reconnect
        coord.setConnectionPreference(.relayOnly, forHarnessID: mockHarness.harnessID)
        try await Task.sleep(nanoseconds: 30_000_000)

        // Revoking active paired harness sends RevokePairing and returns to Cloud
        await coord.revokePairedHarness(id: mockHarness.harnessID)
        #expect(coord.pairedHarnesses.isEmpty)
        #expect(coord.activeTarget == .zdrCloud)

        // confirmPendingPairing failure path (verifying state without active socket)
        coord.pairingState = .verifying(PendingPairingVerification(
            harnessID: "hns-1", displayName: "Mac", verificationCode: "123 456",
            connectionLabel: "Direct", expiresAt: Date().addingTimeInterval(60)
        ))
        await coord.confirmPendingPairing()
        if case .failed = coord.pairingState {} else { Issue.record("Expected failed confirmPendingPairing") }
    }

    @Test("RemotePQCHarnessTransport covers peer rekeyRequest, peer ping, commandRejected, push dedup, sessionClose, invalid revoke, handshake rejections, and backoff exhaustion")
    func remotePQCProtocolFrameMatrix() async throws {
        let keychain = InMemoryKeychainStorage()
        let identityStore = DeviceIdentityStore(keychain: keychain)
        let identity = try await identityStore.loadOrCreateIdentity()
        let mockHarness = try DeepMockHarness()

        // 1. Handshake failure variants: text ready frame, wrong frameType, non-ready event, zdrEnforced=false
        for variant in 0..<4 {
            let transport = RemotePQCHarnessTransport(
                pairedHarness: mockHarness.record,
                identityStore: identityStore,
                connector: DeepConnector { _ in
                    let client = DeepMemorySocket()
                    let server = DeepMemorySocket()
                    await client.link(server)
                    await server.link(client)
                    Task {
                        switch variant {
                        case 0:
                            _ = try? await mockHarness.acceptHandshake(on: server, clientDeviceID: identity.deviceID, clientSigPK: identity.publicKeyRaw, corruptReadyAsText: true)
                        case 1:
                            _ = try? await mockHarness.acceptHandshake(on: server, clientDeviceID: identity.deviceID, clientSigPK: identity.publicKeyRaw, wrongReadyFrameType: true)
                        case 2:
                            _ = try? await mockHarness.acceptHandshake(on: server, clientDeviceID: identity.deviceID, clientSigPK: identity.publicKeyRaw, readyEvent: .workspaceFiles(files: []))
                        default:
                            _ = try? await mockHarness.acceptHandshake(on: server, clientDeviceID: identity.deviceID, clientSigPK: identity.publicKeyRaw, readyEvent: .ready(serverVersion: "0.1.0", pqcSuite: "xwing", zdrEnforced: false))
                        }
                    }
                    return client
                },
                allowLoopbackForTesting: true,
                autoReconnectEnabled: false
            )
            do {
                try await transport.connect()
                Issue.record("Expected handshake rejection for variant \(variant)")
            } catch let e as ZDRTransportError {
                if variant == 3 {
                    #expect(e == .zdrRetentionUnverified)
                } else {
                    #expect(e == .protocolViolation)
                }
            }
            await transport.disconnect()
        }

        // 2. Active session frame matrix: peer rekeyRequest, peer keepalivePing, commandRejected reply, push durable event, text frame ignore, sessionClose -> jittered reconnect -> wakeReconnectWaiter -> maxReconnectAttempts exhaustion
        let serverBox = LockedBox<DeepMemorySocket>()
        let serverSessionBox = LockedBox<XWingSession>()
        let dialCounter = DeepCounter()

        let transport = RemotePQCHarnessTransport(
            pairedHarness: mockHarness.record,
            identityStore: identityStore,
            connector: DeepConnector { _ in
                let attempt = dialCounter.next()
                if attempt > 1 {
                    throw ZDRTransportError.networkFailure("offline")
                }
                let client = DeepMemorySocket()
                let server = DeepMemorySocket()
                await client.link(server)
                await server.link(client)
                serverBox.set(server)
                Task<Void, Never> {
                    if let sess = try? await mockHarness.acceptHandshake(
                        on: server,
                        clientDeviceID: identity.deviceID,
                        clientSigPK: identity.publicKeyRaw
                    ) {
                        serverSessionBox.set(sess)
                    }
                }
                return client
            },
            allowLoopbackForTesting: true,
            keepaliveIntervalSeconds: 60,
            keepalivePongTimeoutSeconds: 2,
            reconnectBackoffSeconds: [0.05, 0.05],
            reconnectJitterFraction: 0.15,
            autoReconnectEnabled: true,
            maxReconnectAttempts: 2,
            happyEyeballsHeadStartSeconds: 30.0
        )

        try await transport.connect()
        while serverSessionBox.get() == nil {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let server = try #require(serverBox.get())
        var serverSess = try #require(serverSessionBox.get())

        // Non-binary text message in receive loop is ignored safely
        try await server.send(.text("ignored-keepalive-text"))

        // Peer-initiated keepalivePing -> client echoes keepalivePong
        let pingFrame = try serverSess.seal(frameType: .keepalivePing, plaintext: Data([1, 2, 3, 4]))
        try await server.send(.binary(pingFrame))
        if case .binary(let pongRaw) = try await server.receive() {
            let (hdr, pt) = try serverSess.open(pongRaw)
            #expect(hdr.frameType == .keepalivePong)
            #expect(pt == Data([1, 2, 3, 4]))
        }

        // Peer-initiated rekeyRequest -> client sends rekeyResponse & advances epoch
        let rekeyReqFrame = try serverSess.initiateRekey()
        try await server.send(.binary(rekeyReqFrame))
        if case .binary(let rekeyRespRaw) = try await server.receive() {
            let (hdr, pt) = try serverSess.open(rekeyRespRaw)
            #expect(hdr.frameType == .rekeyResponse)
            try serverSess.handleRekeyResponse(pt)
        }

        // Pushed ServerEvent (replyTo: nil) + durable dedup check
        let pushPayload = try JSONEncoder().encode(RemoteEventEnvelope(
            replyTo: nil,
            event: .durableEvent(sessionID: "s1", event: SessionEvent(seq: 1, timeMs: 1, data: .sessionTitleChanged(title: "Pushed")))
        ))
        try await server.send(.binary(try serverSess.seal(frameType: .serverEvent, plaintext: pushPayload)))

        // send() receiving commandRejected throws .commandRejected
        let sendTask = Task<ServerEvent, Error> {
            try await transport.send(.ping, requestID: "req-rej-1")
        }
        if case .binary(let cmdFrame) = try await server.receive() {
            _ = try serverSess.open(cmdFrame)
            let rejPayload = try JSONEncoder().encode(RemoteEventEnvelope(
                replyTo: "req-rej-1",
                event: .commandRejected(requestID: "req-rej-1", code: "denied", message: "No")
            ))
            try await server.send(.binary(try serverSess.seal(frameType: .serverEvent, plaintext: rejPayload)))
        }
        do {
            _ = try await sendTask.value
            Issue.record("Expected commandRejected")
        } catch let e as ZDRTransportError {
            #expect(e == .commandRejected(code: "denied", message: "No"))
        }

        // Direct checks of mapCryptoError, isTerminalError, and shouldForwardEvent dedup eviction
        #expect(await transport.mapCryptoError(.frameTooLarge) == .frameTooLarge)
        #expect(await transport.mapCryptoError(.deviceRevoked) == .peerRevoked)
        #expect(await transport.mapCryptoError(.invalidSignature) == .handshakeFailed)
        #expect(await transport.mapCryptoError(.authenticationFailed) == .handshakeFailed)
        #expect(await transport.mapCryptoError(.fingerprintMismatch) == .handshakeFailed)
        #expect(await transport.mapCryptoError(.handshakeClockSkew) == .handshakeFailed)
        #expect(await transport.mapCryptoError(.replayDetected) == .protocolViolation)
        #expect(RemotePQCHarnessTransport.isTerminalError(.peerRevoked))
        #expect(!RemotePQCHarnessTransport.isTerminalError(.timeout))
        #expect(await transport.shouldForwardEvent(.workspaceFiles(files: [])))
        for seq in UInt64(10)...4107 {
            _ = await transport.shouldForwardEvent(.durableEvent(sessionID: "dedup", event: SessionEvent(seq: seq, timeMs: 1, data: .unknown(eventType: "x"))))
        }
        #expect(!(await transport.shouldForwardEvent(.durableEvent(sessionID: "dedup", event: SessionEvent(seq: 4100, timeMs: 1, data: .unknown(eventType: "x"))))))

        // Network path change: initial baseline -> unsatisfied triggers link loss -> satisfied wakes reconnect -> maxReconnectAttempts exhausts cleanly
        await transport.handleNetworkPathChange(RemoteNetworkPathSnapshot(isSatisfied: true, usesWiFi: true))
        await transport.handleNetworkPathChange(RemoteNetworkPathSnapshot(isSatisfied: false))
        try await Task.sleep(nanoseconds: 25_000_000)
        await transport.handleNetworkPathChange(RemoteNetworkPathSnapshot(isSatisfied: true, usesCellular: true))
        try await Task.sleep(nanoseconds: 200_000_000)
        await transport.disconnect()

        // 3. Invalid revokePairing signature & unexpected clientFinished frame trigger link loss (.protocolViolation)
        for badFrameMode in 0..<2 {
            let bServerBox = LockedBox<DeepMemorySocket>()
            let bSessBox = LockedBox<XWingSession>()
            let badTransport = RemotePQCHarnessTransport(
                pairedHarness: mockHarness.record,
                identityStore: identityStore,
                connector: DeepConnector { _ in
                    let c = DeepMemorySocket()
                    let s = DeepMemorySocket()
                    await c.link(s); await s.link(c)
                    bServerBox.set(s)
                    Task<Void, Never> {
                        if let sess = try? await mockHarness.acceptHandshake(on: s, clientDeviceID: identity.deviceID, clientSigPK: identity.publicKeyRaw) {
                            bSessBox.set(sess)
                        }
                    }
                    return c
                },
                allowLoopbackForTesting: true,
                autoReconnectEnabled: false
            )
            try await badTransport.connect()
            while bSessBox.get() == nil { try await Task.sleep(nanoseconds: 5_000_000) }
            let s = try #require(bServerBox.get())
            var sess = try #require(bSessBox.get())
            if badFrameMode == 0 {
                let forgedJSON = Data("{\"harness_id\":\"wrong\",\"device_id\":\"wrong\",\"revoked_at_ms\":1,\"sig\":\"AAAA\"}".utf8)
                let frame = try sess.seal(frameType: .revokePairing, plaintext: forgedJSON)
                try await s.send(.binary(frame))
            } else {
                let frame = try sess.seal(frameType: .clientFinished, plaintext: Data())
                try await s.send(.binary(frame))
            }
            try await Task.sleep(nanoseconds: 30_000_000)
            await badTransport.disconnect()
        }

        // URLSessionRemoteWebSocketLink mapTaskError coverage
        let ephem = ZDRURLSessionFactory.makeLocalEphemeralSession()
        let wsTask = ephem.webSocketTask(with: URL(string: "ws://127.0.0.1:1/ws")!)
        let link = URLSessionRemoteWebSocketLink(task: wsTask, session: ephem, ownsSession: true)
        #expect(link.mapTaskError(URLError(.timedOut)) == .timeout)
        if case .networkFailure = link.mapTaskError(URLError(.cannotConnectToHost)) {} else { Issue.record("Expected networkFailure") }
        await link.close()
    }

    @Test("LoopbackHarnessTransport WebSocket handshake error paths, ZDRCloudTransport tail flush/errors, and live voice backend fail-closed")
    func loopbackWSCloudTailAndLiveVoiceBackend() async throws {
        let validToken = String(repeating: "z", count: 40)

        // 1. Loopback WS error behaviors via real local NWListener
        for behavior in [
            MiniLoopbackWSServer.Behavior.sendNonReadyFirstEvent,
            .sendUnverifiedZDRReady,
            .sendBinaryInvalidJSON,
            .sendBinaryReadyThenDrop
        ] {
            let srv = try MiniLoopbackWSServer(behavior: behavior)
            defer { srv.stop() }
            let transport = try LoopbackHarnessTransport(host: "127.0.0.1", port: srv.port, authToken: validToken)
            do {
                try await transport.connect()
                #expect(behavior == .sendBinaryReadyThenDrop)
                try await Task.sleep(nanoseconds: 80_000_000)
            } catch let e as ZDRTransportError {
                switch behavior {
                case .sendNonReadyFirstEvent, .sendBinaryInvalidJSON:
                    #expect(e == .protocolViolation)
                case .sendUnverifiedZDRReady:
                    #expect(e == .zdrRetentionUnverified)
                case .sendBinaryReadyThenDrop:
                    Issue.record("Unexpected error: \(e)")
                }
            }
            await transport.disconnect()
        }

        // 2. ZDRCloudTransport primary 200 device login, SSE tail flush (no trailing newline), and network error fallback in fetchModels
        let host = "tail-cloud-\(UUID().uuidString.lowercased()).test"
        defer { DeepHTTPURLProtocol.unregister(host: host) }
        DeepHTTPURLProtocol.register(host: host) { req in
            let url = req.url!
            if url.path.hasSuffix("/api/cli/device") {
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                let body = """
                {"device_code":"d1","user_code":"WXYZ-5678","verification_uri":"https://zdr.sh/app/device","verification_uri_complete":"https://zdr.sh/app/device?code=WXYZ-5678","expires_in":300,"interval":3}
                """
                return (resp, Data(body.utf8))
            }
            if url.path.hasSuffix("/v1/models") {
                throw URLError(.notConnectedToInternet)
            }
            let resp = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/event-stream", "X-Token-Retention": "zero"]
            )!
            // No trailing newline -> exercises tail chunkBuffer + parser.flush()!
            return (resp, Data("data: {\"choices\":[{\"delta\":{\"content\":\"NoNewlineTail\"},\"finish_reason\":\"stop\"}]}".utf8))
        }
        let session = ZDRURLSessionFactory.makeEphemeralTLS13Session(protocolClasses: [DeepHTTPURLProtocol.self])
        let origin = URL(string: "https://\(host)")!
        let cloud = try ZDRCloudTransport(appOrigin: origin, apiOrigin: origin, apiKey: "zdr_tail_key_0123456789", session: session)
        let start = try await cloud.startDeviceLogin()
        #expect(start.userCode == "WXYZ-5678")
        #expect(try await cloud.fetchModels() == ZDRModelCatalog.builtinModels)

        var text = ""
        for try await ev in cloud.streamChatCompletion(CloudChatRequest(messages: [CloudChatMessage(role: .user, content: "hi")])) {
            if case .chunk(.textDelta(_, let d)) = ev { text.append(d) }
        }
        #expect(text == "NoNewlineTail")

        // SSE parser skips invalid UTF-8 bytes cleanly
        var sseParser = ZDRSSEParser()
        let (invalidChunks, _) = sseParser.ingest(Data([0xFF, 0xFE, 0x0A]))
        #expect(invalidChunks.isEmpty)

        // 3. Live AppleSpeechVoiceDictationBackend fail-closed check in Simulator + audio buffer / recognition update callbacks + safe idle teardown
        let liveBackend = AppleSpeechVoiceDictationBackend()
        let avail = liveBackend.isOnDeviceAvailable(locale: Locale(identifier: "en_US"))
        if !avail {
            await #expect(throws: ZDRVoiceDictationError.onDeviceRecognitionUnavailable) {
                try await liveBackend.startCapture(
                    locale: Locale(identifier: "en_US"),
                    callbacks: VoiceDictationCallbacks(
                        onStarted: {}, onAudioLevel: { _ in }, onPartial: { _ in },
                        onFinal: { _ in }, onError: { _ in }, onFinished: {}
                    )
                )
            }
        }

        // Exercise handleAudioBuffer (level throttling) & handleRecognitionUpdate (partial, final, cancelled, error)
        let emittedLevels = LockedBox<[Double]>()
        emittedLevels.set([])
        let partialBox = LockedBox<String>()
        let finalBox = LockedBox<String>()
        let errBox = LockedBox<ZDRVoiceDictationError>()
        let finishedCount = DeepCounter()
        let cbs = VoiceDictationCallbacks(
            onStarted: {},
            onAudioLevel: { lvl in
                var arr = emittedLevels.get() ?? []
                arr.append(lvl)
                emittedLevels.set(arr)
            },
            onPartial: { partialBox.set($0) },
            onFinal: { finalBox.set($0) },
            onError: { errBox.set($0) },
            onFinished: { _ = finishedCount.next() }
        )
        let speechReq = SFSpeechAudioBufferRecognitionRequest()
        ZDRVoiceDictationHelpers.configureOnDeviceRequest(speechReq)
        if let audioFmt = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
           let pcmBuf = AVAudioPCMBuffer(pcmFormat: audioFmt, frameCapacity: 32) {
            pcmBuf.frameLength = 32
            if let ch = pcmBuf.floatChannelData?[0] {
                for i in 0..<32 { ch[i] = 0.25 }
            }
            liveBackend.handleAudioBuffer(pcmBuf, request: speechReq, callbacks: cbs, now: 1.0)
            liveBackend.handleAudioBuffer(pcmBuf, request: speechReq, callbacks: cbs, now: 1.005) // throttled
            liveBackend.handleAudioBuffer(pcmBuf, request: speechReq, callbacks: cbs, now: 1.05) // emitted
            #expect((emittedLevels.get()?.count ?? 0) == 2)
        }
        liveBackend.handleRecognitionUpdate(transcript: "partial", isFinal: false, error: nil, callbacks: cbs)
        #expect(partialBox.get() == "partial")
        liveBackend.handleRecognitionUpdate(transcript: "final words", isFinal: true, error: nil, callbacks: cbs)
        #expect(finalBox.get() == "final words")
        liveBackend.handleRecognitionUpdate(transcript: nil, isFinal: false, error: CancellationError(), callbacks: cbs)
        liveBackend.handleRecognitionUpdate(transcript: nil, isFinal: false, error: ZDRVoiceDictationError.audioSessionFailed, callbacks: cbs)
        #expect(errBox.get() == .audioSessionFailed)

        // Also cover ZDRVoiceDictationEngine default startDictation() extension on existential
        let anyEngine: any ZDRVoiceDictationEngine = DeepVoiceEngine()
        var gotStarted = false
        for try await ev in anyEngine.startDictation() {
            if ev == .started { gotStarted = true; break }
        }
        #expect(gotStarted)

        await liveBackend.finishAudioInput()
        await liveBackend.tearDownCapture()
    }

    @Test("Final surgical coverage: Bonjour service parsing, URLSessionRemoteWebSocketLink live echo, Cloud retry/cancel, and Coordinator edge branches")
    @MainActor
    func surgicalFinalBranchCoverage() async throws {
        // 1. BonjourHarnessDiscovery.parseServiceRecord (.service & .hostPort endpoints)
        let hid16 = Data(0..<16)
        let hidB64 = hid16.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        var txt = NWTXTRecord()
        txt["v"] = "1"; txt["hid"] = hidB64; txt["fp8"] = "01020304"; txt["kind"] = "cli"
        let svcPeer = BonjourHarnessDiscovery.parseServiceRecord(
            txtRecord: txt,
            endpoint: .service(name: "studio-svc", type: "_zdr-harness._tcp", domain: "local.", interface: nil)
        )
        #expect(svcPeer?.displayName == "studio-svc")
        let hostPeer = BonjourHarnessDiscovery.parseServiceRecord(
            txtRecord: txt,
            endpoint: .hostPort(host: "127.0.0.1", port: 4195)
        )
        #expect(hostPeer != nil)

        // 2. URLSessionRemoteWebSocketLink live send/receive over real local MiniLoopbackWSServer
        let wsSrv = try MiniLoopbackWSServer(behavior: .sendBinaryReadyThenDrop)
        defer { wsSrv.stop() }
        let wsConnector = URLSessionRemoteWebSocketConnector()
        let liveLink = try await wsConnector.connect(to: RemoteCarrierCandidate(
            mode: .remoteLAN(harnessID: "h1", endpoint: "127.0.0.1:\(wsSrv.port)"),
            url: URL(string: "ws://127.0.0.1:\(wsSrv.port)/v1/daemon/events?token=abc")!,
            requiresTLS13: false
        ))
        let firstMsg = try await liveLink.receive()
        if case .binary = firstMsg {} else { Issue.record("Expected binary WS message") }
        try? await liveLink.send(.text("ping"))
        try? await liveLink.send(.binary(Data([1, 2])))
        // Wait for server drop to exercise receive error path
        _ = try? await liveLink.receive()
        await liveLink.close()

        // 3. ZDRCloudTransport: normalizeBaseURLString trailing slashes before /v1, fetchModels name==nil, 429 retry with Retry-After, stream cancellation, network retry exhaustion
        #expect(ZDRCloudTransport.normalizeBaseURLString("https://api.zdr.sh///v1") == "https://api.zdr.sh")
        let host = "surg-cloud-\(UUID().uuidString.lowercased()).test"
        defer { DeepHTTPURLProtocol.unregister(host: host) }
        let retryCounter = DeepCounter()
        let modeBox = LockedBox<String>()
        modeBox.set("retry429")

        DeepHTTPURLProtocol.register(host: host) { req in
            let url = req.url!
            let mode = modeBox.get() ?? ""
            if url.path.hasSuffix("/v1/models") {
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (resp, Data("{\"data\":[{\"id\":\"custom-unnamed-model\",\"context_length\":65536,\"max_output_tokens\":8192}]}".utf8))
            }
            if mode == "netfail" {
                throw URLError(.networkConnectionLost)
            }
            if mode == "retry429" && retryCounter.next() == 1 {
                let resp = HTTPURLResponse(url: url, statusCode: 429, httpVersion: "HTTP/1.1", headerFields: ["Retry-After": "1"])!
                return (resp, Data("rate limited".utf8))
            }
            let resp = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/event-stream", "X-Token-Retention": "zdr"]
            )!
            return (resp, Data("data: {\"choices\":[{\"delta\":{\"content\":\"OK\"}}]}\n\ndata: [DONE]\n\n".utf8))
        }
        let session = ZDRURLSessionFactory.makeEphemeralTLS13Session(protocolClasses: [DeepHTTPURLProtocol.self])
        let origin = URL(string: "https://\(host)")!
        let cloud = try ZDRCloudTransport(appOrigin: origin, apiOrigin: origin, apiKey: "zdr_surg_key_0123456789", session: session)

        let fetchedModels = try await cloud.fetchModels()
        #expect(fetchedModels.first?.displayName == "custom-unnamed-model")

        // Retry after 429 with Retry-After header -> succeeds on attempt 2!
        var gotOK = false
        for try await ev in cloud.streamChatCompletion(CloudChatRequest(messages: [CloudChatMessage(role: .user, content: "hi")])) {
            if case .chunk(.textDelta(_, let s)) = ev, s == "OK" { gotOK = true }
        }
        #expect(gotOK)

        // Cancel stream task immediately to exercise CancellationError branch
        let cancelStreamTask = Task {
            for try await _ in cloud.streamChatCompletion(CloudChatRequest(messages: [CloudChatMessage(role: .user, content: "hi")])) {
                break
            }
        }
        cancelStreamTask.cancel()
        _ = try? await cancelStreamTask.value

        // 4. RemotePQCHarnessTransport: send() cancelled while waiting, receive loop crypto error, non-LAN network path probe, RemotePairingClient confirmPairing failure + no candidates
        let keychain = InMemoryKeychainStorage()
        let identityStore = DeviceIdentityStore(keychain: keychain, allowSecureEnclave: false)
        let pairedStore = PairedHarnessStore(keychain: keychain)
        let identity = try await identityStore.loadOrCreateIdentity()
        let mockHarness = try DeepMockHarness()

        let probeServerBox = LockedBox<DeepMemorySocket>()
        let probeSessBox = LockedBox<XWingSession>()
        let pqcTransport = RemotePQCHarnessTransport(
            pairedHarness: mockHarness.record,
            identityStore: identityStore,
            cloudAPIKey: "zdr_key_for_relay_probe_0123456789",
            connectionPreference: .relayOnly,
            connector: DeepConnector { _ in
                let c = DeepMemorySocket()
                let s = DeepMemorySocket()
                await c.link(s); await s.link(c)
                probeServerBox.set(s)
                Task<Void, Never> {
                    if let sess = try? await mockHarness.acceptHandshake(on: s, clientDeviceID: identity.deviceID, clientSigPK: identity.publicKeyRaw) {
                        probeSessBox.set(sess)
                    }
                }
                return c
            },
            allowLoopbackForTesting: true,
            keepaliveIntervalSeconds: 60,
            keepalivePongTimeoutSeconds: 0.05,
            autoReconnectEnabled: false
        )
        try await pqcTransport.connect()
        while probeSessBox.get() == nil { try await Task.sleep(nanoseconds: 5_000_000) }
        let pServer = try #require(probeServerBox.get())

        // Cancel an in-flight send() to hit onCancel -> failSinglePendingReply!
        let cancelledSend = Task {
            try await pqcTransport.send(.ping, requestID: "req-cancel-me")
        }
        try await Task.sleep(nanoseconds: 15_000_000)
        cancelledSend.cancel()
        _ = try? await cancelledSend.value

        // Non-LAN network path transition triggers keepalive probe (L671-681)!
        await pqcTransport.handleNetworkPathChange(RemoteNetworkPathSnapshot(isSatisfied: true, usesWiFi: true))
        await pqcTransport.handleNetworkPathChange(RemoteNetworkPathSnapshot(isSatisfied: true, usesCellular: true))
        // Send corrupt AEAD binary frame to hit receive loop ZDRCryptoError -> mapCryptoError (L914-917)!
        try? await pServer.send(.binary(Data(repeating: 0xEE, count: 64)))
        try await Task.sleep(nanoseconds: 40_000_000)
        await pqcTransport.disconnect()

        // RemotePairingClient: no candidates -> .notConnected; confirmPairing error -> session.cancel()
        let qrNoLan = try PairingQRParser.buildURI(
            harnessIDRaw: mockHarness.harnessIDRaw,
            fingerprint: PairingCrypto.computeFingerprint(
                harnessSigPK: mockHarness.sigPriv.publicKey.rawRepresentation,
                harnessStaticKemPK: mockHarness.kemPriv.publicKeyRaw
            ),
            pairingToken: Data(repeating: 0x55, count: 32),
            expiresAtUnixSeconds: Int64(Date().addingTimeInterval(120).timeIntervalSince1970),
            lanEndpoint: nil,
            relayRoomID: Data(repeating: 0x66, count: 16),
            displayName: "relay-only-mac"
        )
        let pairClient = RemotePairingClient(
            identityStore: identityStore,
            pairedStore: pairedStore,
            connector: DeepConnector { _ in throw ZDRTransportError.notConnected },
            allowLoopbackForTesting: true
        )
        do {
            _ = try await pairClient.beginPairing(qrURI: qrNoLan, cloudAPIKey: nil)
            Issue.record("Expected notConnected with zero candidates")
        } catch let e as ZDRTransportError {
            #expect(e == .notConnected)
        }

        // 5. HarnessCoordinator remaining edge branches
        let suiteName = "sh.zdr.tests.surg.coord.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let bioThrowGate = DeepBiometricGate(.failure(NSError(domain: "LA", code: -2, userInfo: [NSLocalizedDescriptionKey: "Biometric canceled"])))
        let coord = HarnessCoordinator(
            keychain: keychain,
            userDefaults: defaults,
            biometricGate: bioThrowGate,
            cloudTransport: cloud,
            imageGenerator: DeepImageGen { _, _ in
                try await Task.sleep(nanoseconds: 200_000_000)
                return OnDeviceImageGenerator.makeSampleArchitecturalLandscapePNG(size: 64)
            },
            voiceDictationEngine: DeepVoiceEngine()
        )
        // effectiveCloudReasoningEffort low-only fallback
        coord.models = [
            ZdrModelInfo(
                id: "low-only-model", displayName: "Low Only", seriesColorHex: "#fff",
                contextWindow: 1000, maxOutputTokens: 1000, inputEurPer1m: 0, outputEurPer1m: 0,
                routeDescription: "Test", supportedReasoningEfforts: ["low"]
            )
        ]
        coord.reasoningEffort = .high
        #expect(coord.effectiveCloudReasoningEffort(for: "low-only-model") == .low)

        // Biometric gate throws during resolvePendingApproval (L2353-2355)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        coord.presentApproval(ApprovalChallenge(
            challengeID: "appr-bio", sessionID: "s1", toolCallID: "c1", toolName: "bash",
            consequenceHeadline: "Wipe", commandPreview: "rm -rf /tmp/x", cwd: "/tmp",
            riskTier: .critical, sandboxKind: .seatbeltOrLandlock, argsBlake3: "aa",
            issuedAtMs: nowMs, expiresAtMs: nowMs + 60_000, minHoldMs: 1400, macHex: "bb"
        ))
        await coord.resolvePendingApproval(decision: .allowOnce)
        #expect(coord.approvalState == .pending && coord.approvalErrorMessage != nil)
        coord.clearApprovalState()

        // selectTarget(.zdrCloud) with empty sessions calls startNewSession(); while dictating cancels dictation!
        coord.activeTarget = .loopback(port: 1, token: String(repeating: "a", count: 40))
        coord.toggleVoiceDictation()
        try await Task.sleep(nanoseconds: 15_000_000)
        await coord.selectTarget(.zdrCloud)
        #expect(coord.isDictating == false)

        // selectTarget(.loopback) error path (port 0 throws invalidEndpointURL -> handleTransportError)
        await coord.selectTarget(.loopback(port: 0, token: String(repeating: "a", count: 40)))
        #expect(coord.bannerError != nil)
        await coord.selectTarget(.zdrCloud)

        // regenerateImage while generating + cancelActiveGeneration with reasoning
        await coord.generateImage(prompt: "Slow image", style: .illustration)
        if let m = coord.messages.last, let img = m.generatedImages.first {
            await coord.regenerateImage(messageID: m.id, imageID: img.id)
        }
        coord.cancelActiveGeneration()

        // Reasoning stream chunk with activeStatusVerb==nil + cancelActiveGeneration fills reasoningDurationSeconds
        coord.activeStatusVerb = nil
        coord.handleServerEvent(.streamDelta(sessionID: coord.activeSessionID, chunk: .reasoningDelta(index: 0, delta: "deep thought")))
        #expect(coord.activeStatusVerb == "Thinking")
        coord.thinkingElapsedSeconds = 2
        coord.flushStreamingBuffersNow()
        coord.cancelActiveGeneration()

        // turnEnd when streamingMessageID == nil (L2141-2144)
        coord.handleServerEvent(.durableEvent(sessionID: coord.activeSessionID, event: SessionEvent(seq: 99, timeMs: 1, data: .turnEnd(turnID: "t", reason: .completed))))

        // applyWorkbenchSnapshot with pendingApproval then cleared (L2246-2251)
        let snapChallenge = ApprovalChallenge(
            challengeID: "appr-snap", sessionID: "s-snap", toolCallID: "c1", toolName: "read",
            consequenceHeadline: "Read", commandPreview: "cat a", cwd: "/repo",
            riskTier: .low, sandboxKind: .readOnlyVfs, argsBlake3: "aa",
            issuedAtMs: nowMs, expiresAtMs: nowMs + 60_000, minHoldMs: 0, macHex: "bb"
        )
        coord.handleServerEvent(.workbenchState(snapshot: WorkbenchState(
            activeSession: ActiveSessionView(id: "s-snap", title: "Snap", cwd: "/repo", model: "deepseek-v4.1-flash", pendingApproval: snapChallenge)
        )))
        #expect(coord.pendingApproval?.challengeID == "appr-snap")
        coord.handleServerEvent(.workbenchState(snapshot: WorkbenchState(
            activeSession: ActiveSessionView(id: "s-snap", title: "Snap", cwd: "/repo", model: "deepseek-v4.1-flash", pendingApproval: nil)
        )))
        #expect(coord.pendingApproval == nil)

        // exportSessionMarkdown with assistant modelID == nil
        coord.messages = [ChatMessage(role: .assistant, text: "No model ID", modelID: nil)]
        #expect(coord.exportSessionMarkdown(id: coord.activeSessionID).contains("## Assistant\n"))

        // regenerateAssistantMessage with no assistant message delegates to retryLastTurn; notice after user trimmed
        coord.messages = [
            ChatMessage(role: .user, text: "Only user"),
            ChatMessage(role: .notice, text: "Trailing notice", noticeTitle: "Note")
        ]
        try await coord.signInWithAPIKey("zdr_surg_key_0123456789")
        await coord.regenerateAssistantMessage()
        while coord.isGenerating { try? await Task.sleep(nanoseconds: 10_000_000) }
        await coord.signOutCloud()

        // ephemeralRAMOnly restore clears sessions cleanly
        coord.historyPolicy = .ephemeralRAMOnly
        await coord.bootstrap()
        coord.shutdownDiscovery()
        #expect(coord.sessions.isEmpty)
    }
}

private final class LockedBool: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ initial: Bool) { self.value = initial }
    func get() -> Bool { lock.withLock { value } }
    func set(_ v: Bool) { lock.withLock { value = v } }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T?
    func get() -> T? { lock.withLock { value } }
    func set(_ v: T?) { lock.withLock { value = v } }
}
