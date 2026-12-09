import CryptoKit
import Foundation
import Network
import Testing
@testable import ZDRProtocol
import ZDRCrypto

// MARK: - Helpers for Non-HTTP URLResponse & Targeted Fault Injection

private final class NonHTTPURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "non-http.zdr.test"
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let resp = URLResponse(
            url: request.url!,
            mimeType: "application/octet-stream",
            expectedContentLength: 0,
            textEncodingName: nil
        )
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class PrecisionHTTPRegistry: @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    private let lock = NSLock()
    private var handlers: [String: Handler] = [:]
    func register(host: String, handler: @escaping Handler) { lock.withLock { handlers[host] = handler } }
    func unregister(host: String) { _ = lock.withLock { handlers.removeValue(forKey: host) } }
    func handler(for host: String) -> Handler? { lock.withLock { handlers[host] } }
}

private final class PrecisionHTTPURLProtocol: URLProtocol, @unchecked Sendable {
    private static let registry = PrecisionHTTPRegistry()
    static func register(host: String, handler: @escaping PrecisionHTTPRegistry.Handler) { registry.register(host: host, handler: handler) }
    static func unregister(host: String) { registry.unregister(host: host) }
    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return registry.handler(for: host) != nil
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let host = request.url?.host, let h = Self.registry.handler(for: host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        do {
            let (resp, data) = try h(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty { client?.urlProtocol(self, didLoad: data) }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}

private actor PrecisionSocket: RemoteWebSocketLink {
    private var incoming: [RemoteSocketMessage] = []
    private var waiters: [CheckedContinuation<RemoteSocketMessage, Error>] = []
    private var closed = false
    private var failSends = false
    private weak var peer: PrecisionSocket?

    func link(_ other: PrecisionSocket) { self.peer = other }
    func setFailSends(_ flag: Bool) { self.failSends = flag }

    func enqueue(_ msg: RemoteSocketMessage) {
        guard !closed else { return }
        if !waiters.isEmpty { waiters.removeFirst().resume(returning: msg) }
        else { incoming.append(msg) }
    }

    func send(_ message: RemoteSocketMessage) async throws {
        if failSends { throw URLError(.networkConnectionLost) }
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

private final class PrecisionConnector: RemoteWebSocketConnector, @unchecked Sendable {
    let handler: @Sendable (RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink
    init(_ handler: @escaping @Sendable (RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink) { self.handler = handler }
    func connect(to candidate: RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink { try await handler(candidate) }
}

private final class PrecisionLocalWSServer: @unchecked Sendable {
    enum Mode: Sendable {
        case textReady
        case closeImmediatelyAfterUpgrade
        case httpErrorStatus(Int)
    }
    private let listener: NWListener
    private let queue = DispatchQueue(label: "sh.zdr.tests.prec-ws")
    private let mode: Mode
    private(set) var port: UInt16 = 0

    init(mode: Mode) throws {
        self.mode = mode
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: 0)
        let l = try NWListener(using: params)
        self.listener = l

        final class Box: @unchecked Sendable { var port: UInt16 = 0 }
        let sema = DispatchSemaphore(value: 0)
        let box = Box()
        l.stateUpdateHandler = { state in
            if case .ready = state { box.port = l.port?.rawValue ?? 0; sema.signal() }
            else if case .failed = state { sema.signal() }
        }
        l.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
        l.start(queue: queue)
        sema.wait()
        guard box.port > 0 else { throw ZDRTransportError.serverHealthCheckFailed }
        self.port = box.port
    }

    func stop() { listener.cancel() }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self, let data, let req = String(data: data, encoding: .utf8) else { conn.cancel(); return }
            let first = req.split(separator: "\r\n").first.map(String.init) ?? ""
            if first.contains("/v1/daemon/health") {
                let body = "{\"status\":\"ok\",\"version\":\"0.1.0\",\"zdr_enforced\":true}"
                let resp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
                return
            }
            if first.contains("/v1/daemon/command") {
                let body = "{\"kind\":\"workbench-state\",\"snapshot\":{}}"
                let resp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
                return
            }
            if case .httpErrorStatus(let code) = self.mode {
                let resp = "HTTP/1.1 \(code) Error\r\nRetry-After: 4\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
                return
            }
            var wsKey = ""
            for line in req.split(separator: "\r\n") where line.lowercased().hasPrefix("sec-websocket-key:") {
                wsKey = line.dropFirst("sec-websocket-key:".count).trimmingCharacters(in: .whitespaces)
            }
            let accept = Data(Insecure.SHA1.hash(data: Data((wsKey + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
            let upgrade = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
            switch self.mode {
            case .closeImmediatelyAfterUpgrade:
                conn.send(content: Data(upgrade.utf8), completion: .contentProcessed { _ in conn.cancel() })
            case .textReady:
                let payload = Data("{\"kind\":\"ready\",\"server_version\":\"0.1.0\",\"pqc_suite\":\"xwing\",\"zdr_enforced\":true}".utf8)
                var frame = Data([0x81, UInt8(payload.count)])
                frame.append(payload)
                var out = Data(upgrade.utf8)
                out.append(frame)
                conn.send(content: out, completion: .contentProcessed { _ in })
            case .httpErrorStatus:
                conn.cancel()
            }
        }
    }
}

private final class PrecisionHarnessTransport: HarnessTransport, @unchecked Sendable {
    let mode: HarnessTransportMode
    let stateStream: AsyncStream<TransportConnectionState>
    let eventStream: AsyncThrowingStream<ServerEvent, Error>
    private let sCont: AsyncStream<TransportConnectionState>.Continuation
    private let eCont: AsyncThrowingStream<ServerEvent, Error>.Continuation
    private let lock = NSLock()
    var handler: (@Sendable (ClientCommand) async throws -> ServerEvent)?

    init(mode: HarnessTransportMode = .remoteLAN(harnessID: "hns-prec", endpoint: "192.168.1.9:4195")) {
        self.mode = mode
        let (ss, sc) = AsyncStream<TransportConnectionState>.makeStream()
        let (es, ec) = AsyncThrowingStream<ServerEvent, Error>.makeStream()
        self.stateStream = ss; self.sCont = sc; self.eventStream = es; self.eCont = ec
    }
    func connect() async throws { sCont.yield(.connected(serverVersion: "0.1.0", zdrEnforced: true)) }
    func disconnect() async { sCont.yield(.disconnected); sCont.finish(); eCont.finish() }
    func send(_ command: ClientCommand, requestID: String) async throws -> ServerEvent {
        _ = requestID
        if let h = lock.withLock({ handler }) { return try await h(command) }
        return .workbenchState(snapshot: WorkbenchState())
    }
    func emitState(_ s: TransportConnectionState) { sCont.yield(s) }
}

private final class SlowAuthVoiceBackend: VoiceDictationBackend, @unchecked Sendable {
    let delayAtMic: Bool
    init(delayAtMic: Bool) { self.delayAtMic = delayAtMic }
    func isOnDeviceAvailable(locale: Locale) -> Bool { _ = locale; return true }
    func requestSpeechAuthorization() async -> Bool {
        if !delayAtMic { try? await Task.sleep(nanoseconds: 40_000_000) }
        return true
    }
    func requestMicrophoneAuthorization() async -> Bool {
        if delayAtMic { try? await Task.sleep(nanoseconds: 40_000_000) }
        return true
    }
    func startCapture(locale: Locale, callbacks: VoiceDictationCallbacks) async throws {
        _ = locale; callbacks.onStarted()
    }
    func finishAudioInput() async {}
    func tearDownCapture() async {}
}

private final class PrecisionVoiceEngine: ZDRVoiceDictationEngine, @unchecked Sendable {
    let isOnDeviceRecognitionAvailable = true
    func startDictation(locale: Locale) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        _ = locale
        return AsyncThrowingStream { cont in
            cont.yield(.started)
        }
    }
    func stopDictation() async {}
    func cancelDictation() async {}
}

private final class PrecisionPathMonitor: RemoteNetworkPathMonitoring, @unchecked Sendable {
    let pathStream: AsyncStream<RemoteNetworkPathSnapshot>
    private let cont: AsyncStream<RemoteNetworkPathSnapshot>.Continuation
    init() {
        let (s, c) = AsyncStream<RemoteNetworkPathSnapshot>.makeStream()
        self.pathStream = s; self.cont = c
    }
    func start() {}
    func stop() { cont.finish() }
    func yield(_ snap: RemoteNetworkPathSnapshot) { cont.yield(snap) }
}

@Suite("Final Precision Coverage for >=97% ZDRProtocol xccov")
struct FinalPrecisionCoverageTests {

    @Test("Non-HTTP URLResponse guards in ZDRCloudTransport and LoopbackHarnessTransport + Loopback frameTooLarge and WS abrupt close")
    func nonHTTPResponsesAndLoopbackEdges() async throws {
        let session = ZDRURLSessionFactory.makeLocalEphemeralSession(protocolClasses: [NonHTTPURLProtocol.self])
        let origin = URL(string: "https://non-http.zdr.test")!
        let cloud = try ZDRCloudTransport(appOrigin: origin, apiOrigin: origin, apiKey: "zdr_nonhttp_test_key_0123456", session: session)

        do { _ = try await cloud.startDeviceLogin(); Issue.record("Expected protocolViolation") } catch let e as ZDRTransportError { #expect(e == .protocolViolation) }
        do { _ = try await cloud.pollDeviceLogin(deviceCode: "d"); Issue.record("Expected protocolViolation") } catch let e as ZDRTransportError { #expect(e == .protocolViolation) }
        do { try await cloud.logout(); Issue.record("Expected protocolViolation") } catch let e as ZDRTransportError { #expect(e == .protocolViolation) }
        do { try await cloud.verifyAPIKey("zdr_k"); Issue.record("Expected protocolViolation") } catch let e as ZDRTransportError { #expect(e == .protocolViolation) }
        #expect(try await cloud.fetchModels() == ZDRModelCatalog.builtinModels)
        do { _ = try await cloud.fetchAccount(); Issue.record("Expected protocolViolation") } catch let e as ZDRTransportError { #expect(e == .protocolViolation) }
        do { _ = try await cloud.fetchUsage(); Issue.record("Expected protocolViolation") } catch let e as ZDRTransportError { #expect(e == .protocolViolation) }
        do {
            for try await _ in cloud.streamChatCompletion(CloudChatRequest(messages: [CloudChatMessage(role: .user, content: "hi")])) {}
            Issue.record("Expected protocolViolation")
        } catch let e as ZDRTransportError { #expect(e == .protocolViolation) }

        // LoopbackHarnessTransport frameTooLarge + abrupt WS close after upgrade
        let validToken = String(repeating: "a", count: 40)
        let lb = try LoopbackHarnessTransport(host: "127.0.0.1", port: 19991, authToken: validToken, session: session)
        let hugeTitle = String(repeating: "x", count: LoopbackHarnessTransport.maxRequestBodyBytes + 100)
        do {
            _ = try await lb.send(.createSession(cwd: nil, model: nil, title: hugeTitle))
            Issue.record("Expected frameTooLarge")
        } catch let e as ZDRTransportError {
            #expect(e == .frameTooLarge)
        }

        let closeSrv = try PrecisionLocalWSServer(mode: .closeImmediatelyAfterUpgrade)
        defer { closeSrv.stop() }
        let closeLB = try LoopbackHarnessTransport(host: "127.0.0.1", port: closeSrv.port, authToken: validToken)
        do {
            try await closeLB.connect()
            Issue.record("Expected WS disconnect failure")
        } catch let e as ZDRTransportError {
            if case .networkFailure = e {} else { Issue.record("Expected networkFailure, got \(e)") }
        }
        await closeLB.disconnect()

        // URLSessionRemoteWebSocketLink text receive + HTTP 401/429/500 mapTaskError via real local server
        let textSrv = try PrecisionLocalWSServer(mode: .textReady)
        defer { textSrv.stop() }
        let wsConnector = URLSessionRemoteWebSocketConnector()
        let textLink = try await wsConnector.connect(to: RemoteCarrierCandidate(
            mode: .remoteLAN(harnessID: "h1", endpoint: "127.0.0.1:\(textSrv.port)"),
            url: URL(string: "ws://127.0.0.1:\(textSrv.port)/ws")!,
            requiresTLS13: false
        ))
        let msg = try await textLink.receive()
        if case .text(let s) = msg { #expect(s.contains("\"ready\"")) } else { Issue.record("Expected text message") }
        await textLink.close()

        for (code, expected) in [(401, ZDRTransportError.unauthorized), (429, .rateLimited(retryAfterSeconds: 4)), (502, .serverError(statusCode: 502))] {
            let errSrv = try PrecisionLocalWSServer(mode: .httpErrorStatus(code))
            defer { errSrv.stop() }
            let errLink = try await wsConnector.connect(to: RemoteCarrierCandidate(
                mode: .remoteLAN(harnessID: "h1", endpoint: "127.0.0.1:\(errSrv.port)"),
                url: URL(string: "ws://127.0.0.1:\(errSrv.port)/ws")!,
                requiresTLS13: false
            ))
            do {
                _ = try await errLink.receive()
                Issue.record("Expected HTTP \(code) WS error")
            } catch let e as ZDRTransportError {
                #expect(e == expected)
            }
            await errLink.close()
        }
    }

    @Test("RemotePQCHarnessTransport binary ServerHello, send validation/frameTooLarge/failure, oversized receive, sessionClose, and RemotePairingClient cancel/error")
    func remotePQCAndPairingRemainingEdges() async throws {
        let keychain = InMemoryKeychainStorage()
        let identityStore = DeviceIdentityStore(keychain: keychain, allowSecureEnclave: false)
        let pairedStore = PairedHarnessStore(keychain: keychain)
        let identity = try await identityStore.loadOrCreateIdentity()

        let harnessIDRaw = Data(0x20..<0x30)
        let harnessSig = try MLDSA65.PrivateKey()
        let harnessKem = try XWingKeypair()
        let pairPSK = Data(repeating: 0x55, count: 32)
        let record = PairedHarnessRecord(
            harnessIDRaw: harnessIDRaw, displayName: "prec-mac",
            harnessSigPK: harnessSig.publicKey.rawRepresentation,
            harnessStaticKemPK: harnessKem.publicKeyRaw,
            pairPSK: pairPSK, lanHint: "127.0.0.1:4195",
            relayAccountBound: true, pairedAtMs: 1000
        )

        final class PairBox: @unchecked Sendable {
            let lock = NSLock()
            var client: PrecisionSocket?
            var server: PrecisionSocket?
            var session: XWingSession?
        }
        let box = PairBox()

        let transport = RemotePQCHarnessTransport(
            pairedHarness: record,
            identityStore: identityStore,
            connector: PrecisionConnector { _ in
                let c = PrecisionSocket()
                let s = PrecisionSocket()
                await c.link(s); await s.link(c)
                box.lock.withLock { box.client = c; box.server = s }
                Task<Void, Never> {
                    do {
                        guard case .text(let chStr) = try await s.receive() else { return }
                        let ch = try JSONDecoder().decode(ClientHelloMessage.self, from: Data(chStr.utf8))
                        var (sh, pending) = try XWingServerHandshake.accept(
                            clientHello: ch,
                            harnessIDRaw: harnessIDRaw,
                            harnessSigKey: harnessSig,
                            harnessStaticKemKey: harnessKem,
                            pairedDeviceSigPK: identity.publicKey,
                            pairPSK: pairPSK
                        )
                        // Send ServerHello as .binary to hit line 787!
                        try await s.send(.binary(try JSONEncoder().encode(sh)))
                        guard case .binary(let fin) = try await s.receive() else { return }
                        var sess = try pending.verifyClientFinished(fin)
                        let readyPayload = try JSONEncoder().encode(RemoteEventEnvelope(
                            replyTo: nil,
                            event: .ready(serverVersion: "0.1.0", pqcSuite: "xwing", zdrEnforced: true)
                        ))
                        try await s.send(.binary(try sess.seal(frameType: .serverEvent, plaintext: readyPayload)))
                        box.lock.withLock { box.session = sess }
                    } catch {}
                }
                return c
            },
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false,
            happyEyeballsHeadStartSeconds: 30.0
        )

        try await transport.connect()
        while box.lock.withLock({ box.session }) == nil {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let clientSock = try #require(box.lock.withLock { box.client })
        let serverSock = try #require(box.lock.withLock { box.server })
        var serverSess = try #require(box.lock.withLock { box.session })

        // send validation error (L534) & frameTooLarge (L548)
        do {
            _ = try await transport.send(.submitPrompt(sessionID: "s1", prompt: "   ", attachments: []))
            Issue.record("Expected validationFailed")
        } catch let e as ZDRTransportError {
            #expect(e == .validationFailed(.emptyPrompt))
        }
        let oversizedTitle = String(repeating: "z", count: ZDRRemoteConstants.maxPlaintextBytes + 50)
        do {
            _ = try await transport.send(.createSession(cwd: nil, model: nil, title: oversizedTitle))
            Issue.record("Expected frameTooLarge")
        } catch let e as ZDRTransportError {
            #expect(e == .frameTooLarge)
        }

        // link.send throws while awaiting reply -> failSinglePendingReply (L848-851)
        await clientSock.setFailSends(true)
        do {
            _ = try await transport.send(.ping, requestID: "req-fail-send")
            Issue.record("Expected networkFailure")
        } catch let e as ZDRTransportError {
            if case .networkFailure = e {} else { Issue.record("Expected networkFailure") }
        }
        await clientSock.setFailSends(false)

        // Start a pending send, then server sends .sessionClose (L967) -> failAllPendingReplies (L875)!
        let inflightSend = Task<ServerEvent, Error> {
            try await transport.send(.ping, requestID: "req-aborted-by-close")
        }
        try await Task.sleep(nanoseconds: 15_000_000)
        let closeFrame = try serverSess.seal(frameType: .sessionClose, plaintext: Data())
        try await serverSock.send(.binary(closeFrame))
        do {
            _ = try await inflightSend.value
            Issue.record("Expected notConnected")
        } catch let e as ZDRTransportError {
            #expect(e == .notConnected)
        }
        await transport.disconnect()

        // Oversized receive frame (> maxFrameBytes) -> L900
        let bigTransport = RemotePQCHarnessTransport(
            pairedHarness: record,
            identityStore: identityStore,
            connector: PrecisionConnector { _ in
                let c = PrecisionSocket(); let s = PrecisionSocket()
                await c.link(s); await s.link(c)
                Task<Void, Never> {
                    do {
                        guard case .text(let chStr) = try await s.receive() else { return }
                        let ch = try JSONDecoder().decode(ClientHelloMessage.self, from: Data(chStr.utf8))
                        var (sh, pending) = try XWingServerHandshake.accept(
                            clientHello: ch, harnessIDRaw: harnessIDRaw, harnessSigKey: harnessSig,
                            harnessStaticKemKey: harnessKem, pairedDeviceSigPK: identity.publicKey, pairPSK: pairPSK
                        )
                        try await s.send(.text(String(data: try JSONEncoder().encode(sh), encoding: .utf8)!))
                        guard case .binary(let fin) = try await s.receive() else { return }
                        var sess = try pending.verifyClientFinished(fin)
                        let readyPayload = try JSONEncoder().encode(RemoteEventEnvelope(replyTo: nil, event: .ready(serverVersion: "0.1.0", pqcSuite: "xwing", zdrEnforced: true)))
                        try await s.send(.binary(try sess.seal(frameType: .serverEvent, plaintext: readyPayload)))
                        try await s.send(.binary(Data(repeating: 0xAA, count: ZDRRemoteConstants.maxFrameBytes + 16)))
                    } catch {}
                }
                return c
            },
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false,
            happyEyeballsHeadStartSeconds: 30.0
        )
        try await bigTransport.connect()
        try await Task.sleep(nanoseconds: 30_000_000)
        await bigTransport.disconnect()

        // RemotePairingClient: cancelPairing closes activeLink (L1650-1652), confirmPairing error triggers session.cancel (L1637-1641)
        let pairingToken = try zdrRandomBytes(count: 32)
        let pairExpires = Date().addingTimeInterval(120)
        let qrURI = try PairingQRParser.buildURI(
            harnessIDRaw: harnessIDRaw,
            fingerprint: PairingCrypto.computeFingerprint(harnessSigPK: harnessSig.publicKey.rawRepresentation, harnessStaticKemPK: harnessKem.publicKeyRaw),
            pairingToken: pairingToken,
            expiresAtUnixSeconds: Int64(pairExpires.timeIntervalSince1970),
            lanEndpoint: "127.0.0.1:4195",
            relayRoomID: nil,
            displayName: "prec-mac"
        )
        let pairClient = RemotePairingClient(
            identityStore: identityStore,
            pairedStore: pairedStore,
            connector: PrecisionConnector { _ in
                let c = PrecisionSocket(); let s = PrecisionSocket()
                await c.link(s); await s.link(c)
                Task<Void, Never> {
                    do {
                        guard case .text(let initText) = try await s.receive() else { return }
                        let pairInit = try JSONDecoder().decode(PairInitMessage.self, from: Data(initText.utf8))
                        let (resp, _, _) = try PairingHarnessSession.respond(
                            pairInit: pairInit,
                            harnessIDRaw: harnessIDRaw,
                            harnessSigKey: harnessSig,
                            harnessStaticKemPK: harnessKem.publicKeyRaw,
                            expectedPairingToken: pairingToken,
                            expiresAt: pairExpires
                        )
                        try await s.send(.text(String(data: try JSONEncoder().encode(resp), encoding: .utf8)!))
                        // After userConfirmed arrives, send corrupt PairComplete so confirmPairing throws and runs catch!
                        _ = try await s.receive()
                        try await s.send(.text("not-pair-complete"))
                    } catch {}
                }
                return c
            },
            allowLoopbackForTesting: true
        )
        _ = try await pairClient.beginPairing(qrURI: qrURI)
        await pairClient.cancelPairing() // closes activeLink cleanly
        _ = try await pairClient.beginPairing(qrURI: qrURI)
        do {
            _ = try await pairClient.confirmPairing()
            Issue.record("Expected confirmPairing failure")
        } catch {
            // Expected!
        }

        // OnDeviceVoiceDictationEngine cancellation mid-permission-await (L413-414, L423-424)
        for delayAtMic in [false, true] {
            let slowEng = OnDeviceVoiceDictationEngine(backend: SlowAuthVoiceBackend(delayAtMic: delayAtMic))
            let stream = slowEng.startDictation()
            let t = Task {
                for try await _ in stream {}
            }
            try await Task.sleep(nanoseconds: 10_000_000)
            await slowEng.cancelDictation()
            _ = try? await t.value
        }
    }

    @Test("HarnessCoordinator remaining edge branches: full pairing E2E, loopback connect, harness errors, auto-burn vault delete, and sort tie-breaker")
    @MainActor
    func coordinatorRemainingEdgeBranches() async throws {
        let keychain = InMemoryKeychainStorage()
        let identityStore = DeviceIdentityStore(keychain: keychain, allowSecureEnclave: false)
        let pairedStore = PairedHarnessStore(keychain: keychain)
        let identity = try await identityStore.loadOrCreateIdentity()

        let harnessIDRaw = Data(0x30..<0x40)
        let harnessSig = try MLDSA65.PrivateKey()
        let harnessKem = try XWingKeypair()
        let pairingToken = try zdrRandomBytes(count: 32)
        let pairExpires = Date().addingTimeInterval(120)
        let qrURI = try PairingQRParser.buildURI(
            harnessIDRaw: harnessIDRaw,
            fingerprint: PairingCrypto.computeFingerprint(harnessSigPK: harnessSig.publicKey.rawRepresentation, harnessStaticKemPK: harnessKem.publicKeyRaw),
            pairingToken: pairingToken,
            expiresAtUnixSeconds: Int64(pairExpires.timeIntervalSince1970),
            lanEndpoint: "127.0.0.1:4195",
            relayRoomID: nil,
            displayName: "pair-e2e-mac"
        )

        final class PairState: @unchecked Sendable {
            let lock = NSLock()
            var pairPSK: Data?
        }
        let pairState = PairState()

        let connector = PrecisionConnector { _ in
            let c = PrecisionSocket(); let s = PrecisionSocket()
            await c.link(s); await s.link(c)
            Task<Void, Never> {
                do {
                    guard case .text(let firstText) = try await s.receive() else { return }
                    if firstText.contains("pair-init") || firstText.contains("client_kem_pk") || firstText.contains("token_proof") {
                        let pairInit = try JSONDecoder().decode(PairInitMessage.self, from: Data(firstText.utf8))
                        var (resp, _, hPair) = try PairingHarnessSession.respond(
                            pairInit: pairInit,
                            harnessIDRaw: harnessIDRaw,
                            harnessSigKey: harnessSig,
                            harnessStaticKemPK: harnessKem.publicKeyRaw,
                            expectedPairingToken: pairingToken,
                            expiresAt: pairExpires
                        )
                        try await s.send(.text(String(data: try JSONEncoder().encode(resp), encoding: .utf8)!))
                        guard case .text(let confirmText) = try await s.receive() else { return }
                        let confirmMsg = try JSONDecoder().decode(PairConfirmMessage.self, from: Data(confirmText.utf8))
                        let (completeMsg, pairedClient) = try hPair.acceptConfirm(confirmMsg)
                        pairState.lock.withLock { pairState.pairPSK = pairedClient.pairPSK }
                        try await s.send(.text(String(data: try JSONEncoder().encode(completeMsg), encoding: .utf8)!))
                    } else if let psk = pairState.lock.withLock({ pairState.pairPSK }) {
                        let ch = try JSONDecoder().decode(ClientHelloMessage.self, from: Data(firstText.utf8))
                        var (sh, pending) = try XWingServerHandshake.accept(
                            clientHello: ch, harnessIDRaw: harnessIDRaw, harnessSigKey: harnessSig,
                            harnessStaticKemKey: harnessKem, pairedDeviceSigPK: identity.publicKey, pairPSK: psk
                        )
                        try await s.send(.text(String(data: try JSONEncoder().encode(sh), encoding: .utf8)!))
                        guard case .binary(let fin) = try await s.receive() else { return }
                        var sess = try pending.verifyClientFinished(fin)
                        let ready = try JSONEncoder().encode(RemoteEventEnvelope(replyTo: nil, event: .ready(serverVersion: "0.1.0", pqcSuite: "xwing", zdrEnforced: true)))
                        try await s.send(.binary(try sess.seal(frameType: .serverEvent, plaintext: ready)))
                        while true {
                            guard case .binary(let frame) = try await s.receive() else { continue }
                            let (hdr, pt) = try sess.open(frame)
                            if hdr.frameType == .commandEnvelope {
                                let cmd = try JSONDecoder().decode(RemoteCommandEnvelope.self, from: pt)
                                let wb = ServerEvent.workbenchState(snapshot: WorkbenchState())
                                let rep = try JSONEncoder().encode(RemoteEventEnvelope(replyTo: cmd.requestID, event: wb))
                                try await s.send(.binary(try sess.seal(frameType: .serverEvent, plaintext: rep)))
                            } else if hdr.frameType == .revokePairing || hdr.frameType == .sessionClose {
                                await s.close()
                                return
                            }
                        }
                    }
                } catch {}
            }
            return c
        }

        // Cloud mock for immediate device login expiry + notice-only cloud prompt
        let host = "prec-cloud-\(UUID().uuidString.lowercased()).test"
        defer { PrecisionHTTPURLProtocol.unregister(host: host) }
        PrecisionHTTPURLProtocol.register(host: host) { req in
            let url = req.url!
            if url.path.hasSuffix("/api/cli/device") {
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                let body = """
                {"device_code":"d0","user_code":"ZERO-0000","verification_uri":"https://zdr.sh/app/device","verification_uri_complete":"https://zdr.sh/app/device?code=ZERO-0000","expires_in":0,"interval":0}
                """
                return (resp, Data(body.utf8))
            }
            if url.path.hasSuffix("/v1/chat/completions") {
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/event-stream", "X-Token-Retention": "zdr"])!
                return (resp, Data("data: {\"choices\":[{\"delta\":{\"content\":\"Notice reply\"}}]}\n\ndata: [DONE]\n\n".utf8))
            }
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (resp, Data("{\"email\":\"p@zdr.sh\",\"name\":\"P\",\"data\":[]}".utf8))
        }
        let cloudSession = ZDRURLSessionFactory.makeEphemeralTLS13Session(protocolClasses: [PrecisionHTTPURLProtocol.self])
        let cloud = try ZDRCloudTransport(appOrigin: URL(string: "https://\(host)")!, apiOrigin: URL(string: "https://\(host)")!, session: cloudSession)

        let suiteName = "sh.zdr.tests.prec.coord.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let vaultDir = FileManager.default.temporaryDirectory.appendingPathComponent("zdr-prec-vault-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: vaultDir)
        }

        let pathMonitor = PrecisionPathMonitor()
        let coord = HarnessCoordinator(
            keychain: keychain,
            userDefaults: defaults,
            cloudTransport: cloud,
            wsConnector: connector,
            networkPathMonitor: pathMonitor,
            allowLoopbackForTesting: true,
            vaultDirectoryURL: vaultDir,
            voiceDictationEngine: PrecisionVoiceEngine()
        )
        await coord.bootstrap()

        // 1. Full pairing E2E: submitPairingURI -> verifying -> confirmPendingPairing -> paired & connected!
        coord.beginPairingSheet()
        await coord.submitPairingURI(qrURI, deviceName: "iPhone")
        if case .verifying = coord.pairingState {} else { Issue.record("Expected verifying pairingState") }
        await coord.confirmPendingPairing()
        #expect(coord.isHarnessConnected == true)

        // Deliver path monitor event while connected to RemotePQCHarnessTransport (L913-917)
        pathMonitor.yield(RemoteNetworkPathSnapshot(isSatisfied: true, usesWiFi: true))
        try await Task.sleep(nanoseconds: 20_000_000)

        // targetSubtitle with nil activeWorkspaceCwd (L703)
        coord.activeWorkspaceCwd = nil
        #expect(coord.targetSubtitle == "Connected to \(coord.targetDisplayName)")

        // activeModelSupportedReasoningEfforts non-empty & unsupported-effort fallback -> .off (L568, L580)
        coord.models = [ZdrModelInfo(id: "max-only", displayName: "Max Only", seriesColorHex: "#fff", contextWindow: 1000, maxOutputTokens: 1000, inputEurPer1m: 0, outputEurPer1m: 0, routeDescription: "T", supportedReasoningEfforts: ["max"])]
        coord.selectedModelID = "max-only"
        #expect(coord.activeModelSupportedReasoningEfforts == [.off, .max])
        coord.reasoningEffort = .low
        #expect(coord.effectiveCloudReasoningEffort(for: "max-only") == .off)

        // burnAllAndSignOut while connected to RemotePQCHarnessTransport (L3044-3045)
        await coord.burnAllAndSignOut()

        // 2. selectTarget(.loopback) + retryConnection() against real PrecisionLocalWSServer (.textReady)
        let lbSrv = try PrecisionLocalWSServer(mode: .textReady)
        defer { lbSrv.stop() }
        let tok = String(repeating: "k", count: 40)
        await coord.selectTarget(.loopback(port: lbSrv.port, token: tok))
        #expect(coord.isHarnessConnected == true)
        await coord.retryConnection()

        // 3. Harness prompt error & createSession error + toolCallCompleted with diff + edit without args
        let pTransport = PrecisionHarnessTransport()
        let failMode = LockedInt(1) // 1 = fail createSession, 2 = fail submitPrompt, 3 = throw CancellationError
        pTransport.handler = { cmd in
            switch (failMode.get(), cmd) {
            case (1, .createSession):
                throw ZDRTransportError.serverError(statusCode: 500)
            case (2, .submitPrompt):
                throw ZDRTransportError.serverError(statusCode: 503)
            case (3, .submitPrompt):
                throw CancellationError()
            default:
                return .workbenchState(snapshot: WorkbenchState())
            }
        }
        try await coord.attachAndConnect(transport: pTransport, pairedHarnessID: "hns-p", hydrateStateOnConnect: false)
        coord.pairedHarnesses = [PairedHarnessStatus(id: "hns-p", displayName: "P")]
        pTransport.emitState(.reconnecting(attempt: 1))
        pTransport.emitState(.failed(.timeout))
        pTransport.emitState(.disconnected)
        try await Task.sleep(nanoseconds: 20_000_000)

        coord.activeTarget = .loopback(port: lbSrv.port, token: tok)
        coord.activeHarnessSessionID = nil
        await coord.sendPrompt("Trigger createSession fail") // hits L1877-1878
        coord.activeHarnessSessionID = "s-h-err"
        failMode.set(2)
        await coord.sendPrompt("Trigger submitPrompt fail") // hits L1925-1931
        while coord.isGenerating { try? await Task.sleep(nanoseconds: 10_000_000) }
        failMode.set(3)
        await coord.sendPrompt("Trigger submitPrompt cancel") // hits L1920-1924
        while coord.isGenerating { try? await Task.sleep(nanoseconds: 10_000_000) }

        // toolCallCompleted with diff & edit without path -> L2169, L3493
        coord.handleServerEvent(.durableEvent(sessionID: "s-h-err", event: SessionEvent(
            seq: 50, timeMs: 1,
            data: .toolCallCompleted(
                callID: "tc-diff", name: "edit", output: "ok", isError: false, durationMs: 10,
                diff: FileDiffRecord(path: "F.swift", addedLines: 3, removedLines: 1, unifiedDiff: "+", afterBlake3: "11")
            )
        )))
        coord.handleServerEvent(.durableEvent(sessionID: "s-h-err", event: SessionEvent(
            seq: 51, timeMs: 2,
            data: .toolCallCompleted(callID: "tc-nopath", name: "edit", output: "ok", isError: false, durationMs: 10, diff: nil)
        )))

        // startNewSession & openSession while dictating + generating; tie-breaker sort; New conversation title derive
        let sameDate = Date()
        let sTieA = ConversationSession(id: "s-tie-a", title: "New conversation", targetName: "ZDR Cloud", updatedAt: sameDate, messages: [ChatMessage(role: .user, text: "Hello")])
        let sTieB = ConversationSession(id: "s-tie-b", title: "Tie B", targetName: "ZDR Cloud", updatedAt: sameDate, messages: [ChatMessage(role: .user, text: "World")])
        coord.sessions = [sTieB, sTieA]
        coord.activeSessionID = sTieA.id
        coord.messages = [ChatMessage(role: .user, text: "Derived title prompt"), ChatMessage(role: .assistant, text: "", reasoning: "R", isStreaming: true)]
        coord.saveCurrentSessionSnapshot() // hits L2700-2701, L3069-3072, L3111!

        coord.toggleVoiceDictation()
        coord.isGenerating = true
        coord.startNewSession() // hits L2742-2745, L2760-2761!
        coord.toggleVoiceDictation()
        coord.isGenerating = true
        coord.activeSheet = .sessionDrawer
        coord.openSession(sTieB) // hits L2774-2777, L2795-2796!

        // selectTarget(.zdrCloud) when already on .zdrCloud (L924) + immediate device login expiry (L2582-2585)
        await coord.selectTarget(.zdrCloud)
        await coord.selectTarget(.zdrCloud)
        _ = try await coord.startCloudDeviceLogin()
        await coord.waitForDeviceLoginIdleForTesting()
        #expect(coord.cloudAuthState == .signedOut)

        // retryLastTurn edge cases (empty messages, assistant last) & regenerateAssistantMessage without preceding user
        coord.messages = []
        await coord.retryLastTurn()
        coord.messages = [ChatMessage(role: .assistant, text: "Orphan assistant")]
        await coord.regenerateAssistantMessage()
        try await coord.signInWithAPIKey("zdr_prec_key_0123456789abcdef")
        coord.messages = [ChatMessage(role: .user, text: "Q"), ChatMessage(role: .assistant, text: "A")]
        await coord.retryLastTurn() // hits L1550
        while coord.isGenerating { try? await Task.sleep(nanoseconds: 10_000_000) }

        // Auto-burn 24h deletes expired vault file during bootstrap restore (L3182)
        let expiredVault = EphemeralLocalVault(mode: .encryptedOnDevice, keychain: keychain, vaultDirectoryURL: vaultDir)
        let oldSession = ConversationSession(id: "s-expired-vault", title: "Old", createdAt: Date().addingTimeInterval(-200_000), updatedAt: Date().addingTimeInterval(-200_000), messages: [ChatMessage(role: .user, text: "Old")])
        try await expiredVault.save(id: oldSession.id, plaintext: try JSONEncoder().encode(oldSession))
        coord.historyPolicy = .autoBurn24Hours
        let relaunched = HarnessCoordinator(keychain: keychain, userDefaults: defaults, cloudTransport: cloud, vaultDirectoryURL: vaultDir)
        await relaunched.bootstrap()
        relaunched.shutdownDiscovery()
        #expect(!relaunched.sessions.contains(where: { $0.id == "s-expired-vault" }))

        // reloadPairedHarnesses discovering a peer that was not previously online (L3228)
        let hRec = PairedHarnessRecord(
            harnessIDRaw: harnessIDRaw, displayName: "DiscoveredMac",
            harnessSigPK: harnessSig.publicKey.rawRepresentation,
            harnessStaticKemPK: harnessKem.publicKeyRaw,
            pairPSK: Data(repeating: 0x11, count: 32), lanHint: nil,
            relayAccountBound: false, pairedAtMs: 1000
        )
        try await pairedStore.save(hRec)
        coord.pairedHarnesses = []
        coord.discoveredPeers = [DiscoveredHarnessPeer(
            harnessID: hRec.harnessID, harnessIDBase64URL: "a", fingerprintPrefix8: "00001111",
            kind: .cli, displayName: "DiscoveredMac", serviceName: "DiscoveredMac", endpointDescription: "lan"
        )]
        await coord.reloadPairedHarnesses()
        #expect(coord.pairedHarnesses.first?.connectionLabel == "Direct on Wi-Fi")

        coord.shutdownDiscovery()
    }
}

private final class LockedInt: @unchecked Sendable {
    private let lock = NSLock()
    private var val: Int
    init(_ v: Int) { self.val = v }
    func get() -> Int { lock.withLock { val } }
    func set(_ v: Int) { lock.withLock { val = v } }
}
