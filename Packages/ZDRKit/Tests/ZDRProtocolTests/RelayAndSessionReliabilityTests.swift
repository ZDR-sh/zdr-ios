import CryptoKit
import Foundation
import Testing
@testable import ZDRProtocol
import ZDRCrypto

// MARK: - Deterministic Test Doubles for Relay, Path Monitor & Cloud Streams

private actor RelayTestSocket: RemoteWebSocketLink {
    private var incoming: [RemoteSocketMessage] = []
    private var waiters: [CheckedContinuation<RemoteSocketMessage, Error>] = []
    private var isClosed = false
    private weak var peer: RelayTestSocket?

    func linkPeer(_ other: RelayTestSocket) {
        self.peer = other
    }

    func enqueue(_ message: RemoteSocketMessage) {
        guard !isClosed else { return }
        if !waiters.isEmpty {
            let waiter = waiters.removeFirst()
            waiter.resume(returning: message)
        } else {
            incoming.append(message)
        }
    }

    func send(_ message: RemoteSocketMessage) async throws {
        guard !isClosed, let peer else {
            throw ZDRTransportError.notConnected
        }
        await peer.enqueue(message)
    }

    func receive() async throws -> RemoteSocketMessage {
        if !incoming.isEmpty {
            return incoming.removeFirst()
        }
        if isClosed {
            throw ZDRTransportError.notConnected
        }
        return try await withCheckedThrowingContinuation { cont in
            waiters.append(cont)
        }
    }

    func close() async {
        guard !isClosed else { return }
        isClosed = true
        let pending = waiters
        waiters.removeAll()
        for w in pending {
            w.resume(throwing: ZDRTransportError.notConnected)
        }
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
        for w in pending {
            w.resume(throwing: ZDRTransportError.notConnected)
        }
    }

    static func makePair() async -> (client: RelayTestSocket, server: RelayTestSocket) {
        let a = RelayTestSocket()
        let b = RelayTestSocket()
        await a.linkPeer(b)
        await b.linkPeer(a)
        return (a, b)
    }
}

private struct RelayClosureConnector: RemoteWebSocketConnector, Sendable {
    let handler: @Sendable (RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink

    func connect(to candidate: RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink {
        try await handler(candidate)
    }
}

private final class CandidateRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [RemoteCarrierCandidate] = []

    func record(_ candidate: RemoteCarrierCandidate) {
        lock.withLock { items.append(candidate) }
    }

    var all: [RemoteCarrierCandidate] {
        lock.withLock { items }
    }

    var count: Int {
        lock.withLock { items.count }
    }
}

private final class AtomicIntBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Int

    init(_ value: Int = 0) {
        self.storage = value
    }

    @discardableResult
    func increment() -> Int {
        lock.withLock {
            storage += 1
            return storage
        }
    }

    var value: Int {
        lock.withLock { storage }
    }
}

private final class MockNetworkPathMonitor: RemoteNetworkPathMonitoring, @unchecked Sendable {
    let pathStream: AsyncStream<RemoteNetworkPathSnapshot>
    private let continuation: AsyncStream<RemoteNetworkPathSnapshot>.Continuation

    init() {
        let (stream, cont) = AsyncStream<RemoteNetworkPathSnapshot>.makeStream()
        self.pathStream = stream
        self.continuation = cont
    }

    func start() {}
    func stop() { continuation.finish() }

    func emit(_ snapshot: RemoteNetworkPathSnapshot) {
        continuation.yield(snapshot)
    }
}

private final class StateLogBox: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [TransportConnectionState] = []

    func append(_ state: TransportConnectionState) {
        lock.withLock { states.append(state) }
    }

    var all: [TransportConnectionState] {
        lock.withLock { states }
    }
}

// MARK: - Deterministic Cloud URLProtocol Stub for HarnessCoordinator Session Tests

private final class SessionMockCloudRegistry: @unchecked Sendable {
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

private final class SessionMockCloudURLProtocol: URLProtocol, @unchecked Sendable {
    private static let registry = SessionMockCloudRegistry()

    static func register(host: String, handler: @escaping SessionMockCloudRegistry.Handler) {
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

// MARK: - Shared Fixture Helpers

private struct TestHarnessFixture: Sendable {
    let harnessIDRaw: Data
    let harnessSigKey: MLDSA65.PrivateKey
    let harnessStaticKem: XWingKeypair
    let clientIdentity: any DeviceSigningIdentity
    let identityStore: DeviceIdentityStore
    let pairedStore: PairedHarnessStore
    let pairedRecord: PairedHarnessRecord
    let clientPubKey: MLDSA65.PublicKey

    static func make(lanHint: String? = "192.168.1.42:4195", relayBound: Bool = true) async throws -> TestHarnessFixture {
        let keychain = InMemoryKeychainStorage()
        let identityStore = DeviceIdentityStore(keychain: keychain, allowSecureEnclave: false)
        let pairedStore = PairedHarnessStore(keychain: keychain)
        let clientIdentity = try await identityStore.loadOrCreateIdentity()

        let harnessIDRaw = try zdrRandomBytes(count: 16)
        let harnessSigKey = try MLDSA65.PrivateKey()
        let harnessStaticKem = try XWingKeypair()
        let pairPSK = try zdrRandomBytes(count: 32)

        let record = PairedHarnessRecord(
            harnessIDRaw: harnessIDRaw,
            displayName: "studio-mac",
            harnessSigPK: harnessSigKey.publicKey.rawRepresentation,
            harnessStaticKemPK: harnessStaticKem.publicKeyRaw,
            pairPSK: pairPSK,
            lanHint: lanHint,
            relayAccountBound: relayBound,
            pairedAtMs: Int64(Date().timeIntervalSince1970 * 1000)
        )
        try await pairedStore.save(record)
        let clientPubKey = try MLDSA65.PublicKey(rawRepresentation: clientIdentity.publicKeyRaw)

        return TestHarnessFixture(
            harnessIDRaw: harnessIDRaw,
            harnessSigKey: harnessSigKey,
            harnessStaticKem: harnessStaticKem,
            clientIdentity: clientIdentity,
            identityStore: identityStore,
            pairedStore: pairedStore,
            pairedRecord: record,
            clientPubKey: clientPubKey
        )
    }

    func performServerHandshake(on serverLink: RelayTestSocket) async throws -> XWingSession {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()

        guard case .text(let chText) = try await serverLink.receive() else {
            throw ZDRTransportError.protocolViolation
        }
        let ch = try decoder.decode(ClientHelloMessage.self, from: Data(chText.utf8))
        var (sh, pendingSession) = try XWingServerHandshake.accept(
            clientHello: ch,
            harnessIDRaw: harnessIDRaw,
            harnessSigKey: harnessSigKey,
            harnessStaticKemKey: harnessStaticKem,
            pairedDeviceSigPK: clientPubKey,
            pairPSK: pairedRecord.pairPSK
        )
        let shJSON = String(data: try encoder.encode(sh), encoding: .utf8)!
        try await serverLink.send(.text(shJSON))

        guard case .binary(let finData) = try await serverLink.receive() else {
            throw ZDRTransportError.protocolViolation
        }
        var serverSession = try pendingSession.verifyClientFinished(finData)

        let readyEnv = RemoteEventEnvelope(
            replyTo: nil,
            event: .ready(serverVersion: "0.2.0", pqcSuite: "XWingMLKEM768X25519", zdrEnforced: true)
        )
        let readyFrame = try serverSession.seal(frameType: .serverEvent, plaintext: try encoder.encode(readyEnv))
        try await serverLink.send(.binary(readyFrame))
        return serverSession
    }
}

private func makeMockCloudSSEData(replyText: String) -> Data {
    let escaped = replyText
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
    let sse = """
    data: {"id":"chatcmpl-1","choices":[{"index":0,"delta":{"content":"\(escaped)"},"finish_reason":null}]}

    data: {"id":"chatcmpl-1","choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}

    data: [DONE]

    """
    return Data(sse.utf8)
}

private func makeOKResponse(url: URL, contentType: String = "application/json") -> HTTPURLResponse {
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

// MARK: - Part 1: Off-LAN Blind Relay, Failover, Keepalive & Reconnect Tests

@Suite("Off-LAN Blind Relay & Reliability")
struct OffLANRelayReliabilityTests {
    @Test("Off-LAN pairing fails over from unreachable LAN to Blind Relay with SHA3-256 64-hex pair room, Bearer auth, and TLS 1.3")
    func offLANPairingFailoverToBlindRelay() async throws {
        let keychain = InMemoryKeychainStorage()
        let identityStore = DeviceIdentityStore(keychain: keychain, allowSecureEnclave: false)
        let pairedStore = PairedHarnessStore(keychain: keychain)

        let harnessIDRaw = try zdrRandomBytes(count: 16)
        let harnessSigKey = try MLDSA65.PrivateKey()
        let harnessStaticKem = try XWingKeypair()
        let pairingToken = try zdrRandomBytes(count: 32)
        let relaySecret16 = try zdrRandomBytes(count: 16)
        let expiresAt = Date().addingTimeInterval(110)

        let fp = PairingCrypto.computeFingerprint(
            harnessSigPK: harnessSigKey.publicKey.rawRepresentation,
            harnessStaticKemPK: harnessStaticKem.publicKeyRaw
        )
        let qrURI = try PairingQRParser.buildURI(
            harnessIDRaw: harnessIDRaw,
            fingerprint: fp,
            pairingToken: pairingToken,
            expiresAtUnixSeconds: Int64(expiresAt.timeIntervalSince1970),
            lanEndpoint: "192.168.1.99:4195",
            relayRoomID: relaySecret16,
            displayName: "offlan-mac"
        )

        // Expected 64-hex domain-separated pairing room: hex(SHA3_256("zdr-pair-room-v1\0" || relay_16))
        var expectedHasher = SHA3_256()
        expectedHasher.update(data: Data("zdr-pair-room-v1\0".utf8))
        expectedHasher.update(data: relaySecret16)
        let expectedPairRoomHex = ZDRHex.encode(Data(expectedHasher.finalize()))
        #expect(expectedPairRoomHex.count == 64)
        #expect(RemotePairingClient.derivePairingRelayRoomID(relaySecret16: relaySecret16) == expectedPairRoomHex)

        let (pairClientLink, pairServerLink) = await RelayTestSocket.makePair()
        let recorder = CandidateRecorder()
        let connector = RelayClosureConnector { candidate in
            recorder.record(candidate)
            if case .remoteLAN = candidate.mode {
                throw ZDRTransportError.timeout
            }
            return pairClientLink
        }

        let pairingClient = RemotePairingClient(
            identityStore: identityStore,
            pairedStore: pairedStore,
            connector: connector,
            lanConnectBudgetSeconds: 0.2
        )

        let serverTask = Task { () throws -> (String, PairingHarnessSession.PairedClientResult) in
            let decoder = JSONDecoder()
            let encoder = JSONEncoder()
            guard case .text(let initText) = try await pairServerLink.receive() else {
                throw ZDRTransportError.protocolViolation
            }
            let initMsg = try decoder.decode(PairInitMessage.self, from: Data(initText.utf8))
            var (respMsg, sas, harnessSession) = try PairingHarnessSession.respond(
                pairInit: initMsg,
                harnessIDRaw: harnessIDRaw,
                harnessSigKey: harnessSigKey,
                harnessStaticKemPK: harnessStaticKem.publicKeyRaw,
                expectedPairingToken: pairingToken,
                expiresAt: expiresAt
            )
            try await pairServerLink.send(.text(String(data: try encoder.encode(respMsg), encoding: .utf8)!))

            guard case .text(let confirmText) = try await pairServerLink.receive() else {
                throw ZDRTransportError.protocolViolation
            }
            let confirmMsg = try decoder.decode(PairConfirmMessage.self, from: Data(confirmText.utf8))
            let (completeMsg, pairedClient) = try harnessSession.acceptConfirm(confirmMsg)
            try await pairServerLink.send(.text(String(data: try encoder.encode(completeMsg), encoding: .utf8)!))
            return (PairingCrypto.formatSASForDisplay(sas), pairedClient)
        }

        let pending = try await pairingClient.beginPairing(
            qrURI: qrURI,
            deviceName: "Alessandro iPhone",
            cloudAPIKey: "zdr_live_offlan_bearer_key"
        )
        let savedRecord = try await pairingClient.confirmPairing()
        let (serverSAS, serverPaired) = try await serverTask.value

        #expect(pending.verificationCode == serverSAS)
        #expect(pending.connectionLabel == "Private relay")
        #expect(savedRecord.pairPSK == serverPaired.pairPSK)
        #expect(savedRecord.relayAccountBound == true)

        let attempts = recorder.all
        #expect(attempts.count == 2)
        if case .remoteLAN = attempts[0].mode {} else { Issue.record("Expected LAN attempt first") }
        #expect(attempts[0].requiresTLS13 == false)

        if case .remoteBlindRelay(_, let roomID) = attempts[1].mode {
            #expect(roomID == expectedPairRoomHex)
        } else {
            Issue.record("Expected Blind Relay fallback second")
        }
        #expect(attempts[1].requiresTLS13 == true)
        #expect(attempts[1].bearerToken == "zdr_live_offlan_bearer_key")
        #expect(attempts[1].url.absoluteString == "wss://api.zdr.sh/v1/remote/relay?room=\(expectedPairRoomHex)&role=client")
    }

    @Test("Relay-only pairing succeeds when QR has no LAN endpoint")
    func relayOnlyPairingWithoutLAN() async throws {
        let keychain = InMemoryKeychainStorage()
        let identityStore = DeviceIdentityStore(keychain: keychain, allowSecureEnclave: false)
        let pairedStore = PairedHarnessStore(keychain: keychain)

        let harnessIDRaw = try zdrRandomBytes(count: 16)
        let harnessSigKey = try MLDSA65.PrivateKey()
        let harnessStaticKem = try XWingKeypair()
        let pairingToken = try zdrRandomBytes(count: 32)
        let relaySecret16 = try zdrRandomBytes(count: 16)
        let expiresAt = Date().addingTimeInterval(110)

        let fp = PairingCrypto.computeFingerprint(
            harnessSigPK: harnessSigKey.publicKey.rawRepresentation,
            harnessStaticKemPK: harnessStaticKem.publicKeyRaw
        )
        let qrURI = try PairingQRParser.buildURI(
            harnessIDRaw: harnessIDRaw,
            fingerprint: fp,
            pairingToken: pairingToken,
            expiresAtUnixSeconds: Int64(expiresAt.timeIntervalSince1970),
            lanEndpoint: nil,
            relayRoomID: relaySecret16,
            displayName: "cloud-relay-mac"
        )

        let (pairClientLink, pairServerLink) = await RelayTestSocket.makePair()
        let recorder = CandidateRecorder()
        let pairingClient = RemotePairingClient(
            identityStore: identityStore,
            pairedStore: pairedStore,
            connector: RelayClosureConnector { candidate in
                recorder.record(candidate)
                return pairClientLink
            }
        )

        let serverTask = Task { () throws -> String in
            let decoder = JSONDecoder()
            let encoder = JSONEncoder()
            guard case .text(let initText) = try await pairServerLink.receive() else {
                throw ZDRTransportError.protocolViolation
            }
            let initMsg = try decoder.decode(PairInitMessage.self, from: Data(initText.utf8))
            var (respMsg, sas, harnessSession) = try PairingHarnessSession.respond(
                pairInit: initMsg,
                harnessIDRaw: harnessIDRaw,
                harnessSigKey: harnessSigKey,
                harnessStaticKemPK: harnessStaticKem.publicKeyRaw,
                expectedPairingToken: pairingToken,
                expiresAt: expiresAt
            )
            try await pairServerLink.send(.text(String(data: try encoder.encode(respMsg), encoding: .utf8)!))
            guard case .text(let confirmText) = try await pairServerLink.receive() else {
                throw ZDRTransportError.protocolViolation
            }
            let confirmMsg = try decoder.decode(PairConfirmMessage.self, from: Data(confirmText.utf8))
            let (completeMsg, _) = try harnessSession.acceptConfirm(confirmMsg)
            try await pairServerLink.send(.text(String(data: try encoder.encode(completeMsg), encoding: .utf8)!))
            return PairingCrypto.formatSASForDisplay(sas)
        }

        let pending = try await pairingClient.beginPairing(
            qrURI: qrURI,
            deviceName: "iPhone",
            cloudAPIKey: "zdr_relay_only_key"
        )
        _ = try await pairingClient.confirmPairing()
        let serverSAS = try await serverTask.value

        #expect(pending.verificationCode == serverSAS)
        #expect(recorder.count == 1)
        if case .remoteBlindRelay = recorder.all[0].mode {} else {
            Issue.record("Expected strictly Blind Relay candidate when lan == nil")
        }
        #expect(recorder.all[0].requiresTLS13 == true)
    }

    @Test(".privateRelayOnly preference skips Bonjour and LAN completely and connects strictly over Blind Relay")
    func privateRelayOnlySkipsAllLAN() async throws {
        let fixture = try await TestHarnessFixture.make(lanHint: "192.168.1.42:4195", relayBound: true)
        let (clientLink, serverLink) = await RelayTestSocket.makePair()
        let recorder = CandidateRecorder()

        let pref: PairedHarnessConnectionPreference = .privateRelayOnly
        let transport = RemotePQCHarnessTransport(
            pairedHarness: fixture.pairedRecord,
            identityStore: fixture.identityStore,
            bonjourEndpointHint: "192.168.1.50:4195",
            cloudAPIKey: "zdr_private_relay_key",
            connectionPreference: pref,
            connector: RelayClosureConnector { candidate in
                recorder.record(candidate)
                return clientLink
            },
            autoReconnectEnabled: false
        )

        let candidates = await transport.buildCarrierCandidates(deviceID: fixture.clientIdentity.deviceID)
        #expect(candidates.count == 1)
        if case .remoteBlindRelay = candidates[0].mode {} else {
            Issue.record("Expected only Blind Relay candidate for .privateRelayOnly")
        }

        let serverTask = Task {
            _ = try await fixture.performServerHandshake(on: serverLink)
        }

        try await transport.connect()
        try await serverTask.value

        #expect(recorder.count == 1)
        let used = recorder.all[0]
        if case .remoteBlindRelay(_, let roomID) = used.mode {
            #expect(roomID == fixture.pairedRecord.relayRoomID(forDeviceID: fixture.clientIdentity.deviceID))
            #expect(roomID.count == 64)
        } else {
            Issue.record("Expected strictly Blind Relay connection")
        }
        #expect(used.requiresTLS13 == true)
        #expect(used.bearerToken == "zdr_private_relay_key")
        if case .remoteBlindRelay = transport.mode {} else {
            Issue.record("Expected transport.mode == .remoteBlindRelay")
        }

        await transport.disconnect()
    }

    @Test("Keepalive ping/pong (0x06/0x07) keeps link healthy, missed pong detects dead link -> reconnects -> re-hydrates get-state")
    func keepalivePingPongDeadLinkDetectionAndAutoReconnectRehydration() async throws {
        let fixture = try await TestHarnessFixture.make(lanHint: nil, relayBound: true)
        let connectionNumber = AtomicIntBox(0)
        let pingCount = AtomicIntBox(0)
        let getStateCount = AtomicIntBox(0)
        let stateLog = StateLogBox()

        let connector = RelayClosureConnector { _ in
            let idx = connectionNumber.increment()
            let (clientLink, serverLink) = await RelayTestSocket.makePair()
            Task {
                do {
                    var serverSession = try await fixture.performServerHandshake(on: serverLink)
                    let decoder = JSONDecoder()
                    let encoder = JSONEncoder()
                    while true {
                        guard case .binary(let frameData) = try await serverLink.receive() else {
                            continue
                        }
                        let (hdr, pt) = try serverSession.open(frameData)
                        switch hdr.frameType {
                        case .keepalivePing:
                            let n = pingCount.increment()
                            if idx == 1 && n == 1 {
                                // Answer first ping with encrypted KeepalivePong (`0x07`).
                                let pong = try serverSession.seal(frameType: .keepalivePong, plaintext: pt)
                                try await serverLink.send(.binary(pong))
                            } else if idx == 1 && n >= 2 {
                                // Simulate silent cellular NAT / black-holed link: drop pong on 2nd ping!
                                continue
                            } else {
                                let pong = try serverSession.seal(frameType: .keepalivePong, plaintext: pt)
                                try await serverLink.send(.binary(pong))
                            }

                        case .commandEnvelope:
                            let cmdEnv = try decoder.decode(RemoteCommandEnvelope.self, from: pt)
                            if case .getState = cmdEnv.command {
                                let callNum = getStateCount.increment()
                                let transcript: [TranscriptItem] = callNum >= 2
                                    ? [.assistant(model: "zdr-test", reasoning: nil, text: "Recovered after reconnect", tsMs: 2000)]
                                    : []
                                let active = ActiveSessionView(
                                    id: "session-rehydrated",
                                    title: "Live session",
                                    cwd: "/Users/dev/zdr-ios",
                                    gitBranch: "main",
                                    gitDirty: false,
                                    model: ZDRModelCatalog.defaultModelID,
                                    effort: .medium,
                                    executionMode: .build,
                                    permissionMode: .workspaceWrite,
                                    transcript: transcript,
                                    pendingApproval: nil
                                )
                                let snapshot = WorkbenchState(
                                    sessions: [],
                                    activeSession: active,
                                    models: ZDRModelCatalog.builtinModels
                                )
                                let env = RemoteEventEnvelope(
                                    replyTo: cmdEnv.requestID,
                                    event: .workbenchState(snapshot: snapshot)
                                )
                                let replyFrame = try serverSession.seal(frameType: .serverEvent, plaintext: try encoder.encode(env))
                                try await serverLink.send(.binary(replyFrame))
                            }

                        case .sessionClose:
                            return

                        default:
                            break
                        }
                    }
                } catch {}
            }
            return clientLink
        }

        let transport = RemotePQCHarnessTransport(
            pairedHarness: fixture.pairedRecord,
            identityStore: fixture.identityStore,
            cloudAPIKey: "zdr_keepalive_test_key",
            connectionPreference: .privateRelayOnly,
            connector: connector,
            keepaliveIntervalSeconds: 0.08,
            keepalivePongTimeoutSeconds: 0.12,
            reconnectBackoffSeconds: [0.05, 0.1],
            reconnectJitterFraction: 0.0,
            autoReconnectEnabled: true
        )

        // Attach to HarnessCoordinator to verify automatic post-reconnect `get-state` re-hydration!
        let keychain = InMemoryKeychainStorage()
        let suiteName = "sh.zdr.tests.rehydrate.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        let coord = await MainActor.run {
            let defaults = UserDefaults(suiteName: suiteName)!
            return HarnessCoordinator(keychain: keychain, userDefaults: defaults)
        }

        let seenReconnecting = AtomicIntBox(0)

        try await coord.attachAndConnect(transport: transport, pairedHarnessID: fixture.pairedRecord.harnessID)

        // Wait for: 1st ping/pong OK -> 2nd ping missed pong -> dead link teardown -> .reconnecting -> reconnect -> 2nd get-state!
        let deadline = Date().addingTimeInterval(10.0)
        while Date() < deadline {
            let st = await MainActor.run { coord.connectionState }
            if case .reconnecting = st {
                seenReconnecting.increment()
            }
            if connectionNumber.value >= 2 && getStateCount.value >= 2 {
                let msgText = await MainActor.run { coord.messages.first?.text }
                if msgText == "Recovered after reconnect" {
                    break
                }
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        #expect(pingCount.value >= 2, "Expected at least 2 encrypted keepalive pings (1 answered + 1 missed)")
        #expect(connectionNumber.value >= 2, "Expected dead-link missed pong to trigger automatic reconnect")
        #expect(getStateCount.value >= 2, "Expected HarnessCoordinator to re-hydrate get-state automatically after reconnect")
        let recoveredText = await MainActor.run { coord.messages.first?.text }
        #expect(recoveredText == "Recovered after reconnect")
        let finalState = await MainActor.run { coord.connectionState }
        if case .connected = finalState {} else {
            Issue.record("Expected coordinator connectionState == .connected after auto-reconnect, got \(finalState)")
        }
        _ = seenReconnecting
        _ = stateLog

        await transport.disconnect()
    }

    @Test("Revoked device (RevokePairing 0x09) and invalid key (.unauthorized) stop reconnecting immediately with zero loop")
    func revokedDeviceAndUnauthorizedNeverLoopReconnect() async throws {
        // Case A: Harness sends signed RevokePairing (`0x09`) -> .peerRevoked -> ZERO reconnect attempts!
        let fixture = try await TestHarnessFixture.make(lanHint: nil, relayBound: true)
        let connectCountA = AtomicIntBox(0)

        let connectorA = RelayClosureConnector { _ in
            connectCountA.increment()
            let (clientLink, serverLink) = await RelayTestSocket.makePair()
            Task {
                do {
                    var serverSession = try await fixture.performServerHandshake(on: serverLink)
                    // Harness signs RevokePairing with harness ML-DSA-65 identity key.
                    let harnessIdentity = HarnessSignerAdapter(
                        deviceID: fixture.clientIdentity.deviceID,
                        harnessSigKey: fixture.harnessSigKey
                    )
                    let revoke = try RevokePairingMessage.createSigned(
                        harnessID: fixture.pairedRecord.harnessID,
                        identity: harnessIdentity
                    )
                    let frame = try serverSession.seal(
                        frameType: .revokePairing,
                        plaintext: try JSONEncoder().encode(revoke)
                    )
                    try await serverLink.send(.binary(frame))
                } catch {}
            }
            return clientLink
        }

        let transportA = RemotePQCHarnessTransport(
            pairedHarness: fixture.pairedRecord,
            identityStore: fixture.identityStore,
            cloudAPIKey: "zdr_revoke_test_key",
            connectionPreference: .privateRelayOnly,
            connector: connectorA,
            reconnectBackoffSeconds: [0.02, 0.04],
            reconnectJitterFraction: 0.0,
            autoReconnectEnabled: true
        )

        let statesA = StateLogBox()
        let watchA = Task {
            for await s in transportA.stateStream {
                statesA.append(s)
            }
        }

        try await transportA.connect()
        try await Task.sleep(nanoseconds: 250_000_000)
        watchA.cancel()

        #expect(connectCountA.value == 1, "Revoked device must NEVER attempt auto-reconnect")
        #expect(statesA.all.contains(.failed(.peerRevoked)))
        let hasReconnectingA = statesA.all.contains { if case .reconnecting = $0 { return true }; return false }
        #expect(!hasReconnectingA, "Revoked device must never enter .reconnecting")
        await transportA.disconnect()

        // Case B: Relay returns .unauthorized (401) during reconnect -> stops immediately, zero loop!
        let connectCountB = AtomicIntBox(0)
        let connectorB = RelayClosureConnector { _ in
            let n = connectCountB.increment()
            if n == 1 {
                let (clientLink, serverLink) = await RelayTestSocket.makePair()
                Task {
                    do {
                        _ = try await fixture.performServerHandshake(on: serverLink)
                        try await Task.sleep(nanoseconds: 40_000_000)
                        await serverLink.close()
                    } catch {}
                }
                return clientLink
            }
            throw ZDRTransportError.unauthorized
        }

        let transportB = RemotePQCHarnessTransport(
            pairedHarness: fixture.pairedRecord,
            identityStore: fixture.identityStore,
            cloudAPIKey: "zdr_revoked_api_key",
            connectionPreference: .privateRelayOnly,
            connector: connectorB,
            reconnectBackoffSeconds: [0.03, 0.03, 0.03],
            reconnectJitterFraction: 0.0,
            autoReconnectEnabled: true
        )

        let statesB = StateLogBox()
        let watchB = Task {
            for await s in transportB.stateStream {
                statesB.append(s)
            }
        }

        try await transportB.connect()
        let unauthDeadline = Date().addingTimeInterval(5.0)
        while !statesB.all.contains(.failed(.unauthorized)) && Date() < unauthDeadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        try await Task.sleep(nanoseconds: 120_000_000)
        watchB.cancel()

        #expect(connectCountB.value == 2, "Must stop immediately after 1st .unauthorized reconnect refusal (initial + 1 rejected attempt)")
        #expect(statesB.all.contains(.failed(.unauthorized)))
        await transportB.disconnect()
    }

    @Test("NWPathMonitor Wi-Fi -> 5G transition triggers immediate LAN -> Blind Relay failover")
    func nwPathMonitorWiFiToCellularFailover() async throws {
        let fixture = try await TestHarnessFixture.make(lanHint: "192.168.1.42:4195", relayBound: true)
        let recorder = CandidateRecorder()
        let lanBlocked = AtomicIntBox(0)

        let connector = RelayClosureConnector { candidate in
            recorder.record(candidate)
            if case .remoteLAN = candidate.mode, lanBlocked.value > 0 {
                throw ZDRTransportError.timeout
            }
            let (clientLink, serverLink) = await RelayTestSocket.makePair()
            Task {
                _ = try? await fixture.performServerHandshake(on: serverLink)
            }
            return clientLink
        }

        let transport = RemotePQCHarnessTransport(
            pairedHarness: fixture.pairedRecord,
            identityStore: fixture.identityStore,
            cloudAPIKey: "zdr_roaming_key",
            connectionPreference: .automatic,
            connector: connector,
            keepaliveIntervalSeconds: 60.0, // Long keepalive proves NWPathMonitor drove the failover!
            reconnectBackoffSeconds: [0.02, 0.04],
            reconnectJitterFraction: 0.0,
            autoReconnectEnabled: true
        )

        try await transport.connect()
        if case .remoteLAN = transport.mode {} else {
            Issue.record("Expected initial connection over LAN")
        }

        // Establish initial Wi-Fi path, then simulate walking outside onto 5G cellular (LAN now unreachable)
        await transport.handleNetworkPathChange(RemoteNetworkPathSnapshot(isSatisfied: true, usesWiFi: true))
        lanBlocked.increment()
        await transport.handleNetworkPathChange(RemoteNetworkPathSnapshot(isSatisfied: true, usesCellular: true))

        let deadline = Date().addingTimeInterval(10.0)
        while Date() < deadline {
            if case .remoteBlindRelay = transport.mode { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        if case .remoteBlindRelay = transport.mode {} else {
            Issue.record("Expected immediate failover to .remoteBlindRelay after Wi-Fi -> cellular transition")
        }
        await transport.disconnect()
    }
}

private struct HarnessSignerAdapter: DeviceSigningIdentity {
    let deviceID: String
    let tier: DeviceIdentityTier = .keychainSoftware
    private let harnessSigKey: MLDSA65.PrivateKey

    var publicKey: MLDSA65.PublicKey { harnessSigKey.publicKey }
    var publicKeyRaw: Data { harnessSigKey.publicKey.rawRepresentation }

    init(deviceID: String, harnessSigKey: MLDSA65.PrivateKey) {
        self.deviceID = deviceID
        self.harnessSigKey = harnessSigKey
    }

    func sign<D: DataProtocol, C: DataProtocol>(_ data: D, context: C) throws -> Data {
        try harnessSigKey.signature(for: data, context: context)
    }
}

// MARK: - Part 2: HarnessCoordinator Session Switching, Regeneration & Vault Persistence Regression Tests

@Suite("HarnessCoordinator Session Switching, Regeneration & Persistence")
struct HarnessCoordinatorSessionReliabilityTests {
    @MainActor
    private func makeSignedInCoordinator(
        hostID: String,
        keychain: InMemoryKeychainStorage,
        defaults: UserDefaults,
        vaultDirectoryURL: URL? = nil,
        handler: @escaping SessionMockCloudRegistry.Handler
    ) async throws -> HarnessCoordinator {
        SessionMockCloudURLProtocol.register(host: hostID, handler: handler)
        let session = ZDRURLSessionFactory.makeEphemeralTLS13Session(
            protocolClasses: [SessionMockCloudURLProtocol.self]
        )
        let origin = URL(string: "https://\(hostID)")!
        let cloud = try ZDRCloudTransport(
            appOrigin: origin,
            apiOrigin: origin,
            session: session
        )
        let coord = HarnessCoordinator(
            keychain: keychain,
            userDefaults: defaults,
            cloudTransport: cloud,
            vaultDirectoryURL: vaultDirectoryURL
        )
        try await coord.signInWithAPIKey("zdr_test_session_key_1234567890")
        return coord
    }

    @MainActor
    private func waitUntilNotGenerating(_ coord: HarnessCoordinator, timeoutSeconds: TimeInterval = 15.0) async {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while coord.isGenerating && Date() < deadline {
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
    }

    @Test("Chat A (2 turns) -> startNewSession() -> Chat B (1 turn) -> openSession(chatA) -> openSession(chatB) preserves every message")
    @MainActor
    func sessionSwitchingPreservesAllTurnsAndHandlesStaleRowValue() async throws {
        let hostID = "session-switch-\(UUID().uuidString.lowercased()).test"
        defer { SessionMockCloudURLProtocol.unregister(host: hostID) }

        let turnCounter = AtomicIntBox(0)
        let keychain = InMemoryKeychainStorage()
        let suiteName = "sh.zdr.tests.sess.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let coord = try await makeSignedInCoordinator(hostID: hostID, keychain: keychain, defaults: defaults) { req in
            let url = req.url!
            if url.path.contains("/v1/chat/completions") {
                let n = turnCounter.increment()
                return (makeOKResponse(url: url, contentType: "text/event-stream"), makeMockCloudSSEData(replyText: "Assistant reply #\(n)"))
            }
            if url.path.contains("/v1/me") {
                return (makeOKResponse(url: url), Data("{\"email\":\"test@zdr.sh\",\"name\":\"Test\",\"balance_eur\":10.0}".utf8))
            }
            return (makeOKResponse(url: url), Data("{\"data\":[]}".utf8))
        }

        // Chat A: 2 full turns
        let chatAID = coord.activeSessionID
        await coord.sendPrompt("Chat A Turn 1")
        await waitUntilNotGenerating(coord)
        // Capture a stale snapshot of Chat A after only 1 turn (simulating stale SwiftUI view value!)
        let staleChatA = try #require(coord.sessions.first(where: { $0.id == chatAID }))
        #expect(staleChatA.messages.count == 2)

        await coord.sendPrompt("Chat A Turn 2")
        await waitUntilNotGenerating(coord)
        #expect(coord.messages.count == 4)

        // Start Chat B: 1 full turn
        coord.startNewSession()
        let chatBID = coord.activeSessionID
        #expect(chatBID != chatAID)
        #expect(coord.messages.isEmpty)

        await coord.sendPrompt("Chat B Turn 1")
        await waitUntilNotGenerating(coord)
        #expect(coord.messages.count == 2)
        let chatB = try #require(coord.sessions.first(where: { $0.id == chatBID }))

        // Open Chat A using the STALE 2-message SwiftUI copy -> must restore ALL 4 messages!
        coord.openSession(staleChatA)
        #expect(coord.activeSessionID == chatAID)
        #expect(coord.messages.count == 4)
        #expect(coord.messages[0].text == "Chat A Turn 1")
        #expect(coord.messages[1].text == "Assistant reply #1")
        #expect(coord.messages[2].text == "Chat A Turn 2")
        #expect(coord.messages[3].text == "Assistant reply #2")

        // Tapping the ALREADY active session must be a clean no-op
        coord.activeSheet = .sessionDrawer
        coord.openSession(staleChatA)
        #expect(coord.activeSheet == nil)
        #expect(coord.messages.count == 4)

        // Switch back to Chat B -> ALL 2 messages intact!
        coord.openSession(chatB)
        #expect(coord.activeSessionID == chatBID)
        #expect(coord.messages.count == 2)
        #expect(coord.messages[0].text == "Chat B Turn 1")
        #expect(coord.messages[1].text == "Assistant reply #3")
    }

    @Test("Stop mid-stream -> switch to Chat B -> switch back to Chat A preserves partial reply with zero empty ghost rows")
    @MainActor
    func stopMidStreamAndSwitchSessionsPreservesPartialNoGhosts() async throws {
        let hostID = "midstream-\(UUID().uuidString.lowercased()).test"
        defer { SessionMockCloudURLProtocol.unregister(host: hostID) }

        let keychain = InMemoryKeychainStorage()
        let suiteName = "sh.zdr.tests.midstream.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let coord = try await makeSignedInCoordinator(hostID: hostID, keychain: keychain, defaults: defaults) { req in
            let url = req.url!
            if url.path.contains("/v1/chat/completions") {
                return (makeOKResponse(url: url, contentType: "text/event-stream"), makeMockCloudSSEData(replyText: "Chat B answer"))
            }
            if url.path.contains("/v1/me") {
                return (makeOKResponse(url: url), Data("{\"email\":\"test@zdr.sh\",\"name\":\"Test\"}".utf8))
            }
            return (makeOKResponse(url: url), Data("{\"data\":[]}".utf8))
        }

        // Simulate Chat A mid-stream with partial content + an empty ghost assistant row
        let chatAID = coord.activeSessionID
        coord.messages = [
            ChatMessage(role: .user, text: "Explain zero-retention"),
            ChatMessage(id: "partial-asst", role: .assistant, text: "Partial streamed answer", isStreaming: true),
            ChatMessage(id: "empty-ghost", role: .assistant, text: "   ", reasoning: nil, toolCalls: [], isStreaming: true)
        ]
        coord.isGenerating = true

        // Cancel generation -> flushes, marks isStreaming=false, prunes empty ghost, saves snapshot!
        coord.cancelActiveGeneration()
        #expect(!coord.isGenerating)
        #expect(coord.messages.count == 2)
        #expect(coord.messages[1].text == "Partial streamed answer")
        #expect(coord.messages[1].isStreaming == false)

        // Start Chat B and complete a turn
        coord.startNewSession()
        await coord.sendPrompt("Hello Chat B")
        await waitUntilNotGenerating(coord)
        #expect(coord.messages.count == 2)

        // Switch back to Chat A -> partial assistant reply preserved, zero ghost rows!
        let savedChatA = try #require(coord.sessions.first(where: { $0.id == chatAID }))
        coord.openSession(savedChatA)
        #expect(coord.activeSessionID == chatAID)
        #expect(coord.messages.count == 2)
        #expect(coord.messages[0].text == "Explain zero-retention")
        #expect(coord.messages[1].text == "Partial streamed answer")
        #expect(coord.messages.allSatisfy { !$0.isStreaming })
    }

    @Test("regenerateAssistantMessage and retryLastTurn never duplicate user bubbles, and double-send while generating is blocked")
    @MainActor
    func regenerateAndRetryWithoutDuplicateUserBubbles() async throws {
        let hostID = "regen-\(UUID().uuidString.lowercased()).test"
        defer { SessionMockCloudURLProtocol.unregister(host: hostID) }

        let callNumber = AtomicIntBox(0)
        let keychain = InMemoryKeychainStorage()
        let suiteName = "sh.zdr.tests.regen.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let coord = try await makeSignedInCoordinator(hostID: hostID, keychain: keychain, defaults: defaults) { req in
            let url = req.url!
            if url.path.contains("/v1/chat/completions") {
                let n = callNumber.increment()
                if n == 1 {
                    return (makeOKResponse(url: url, contentType: "text/event-stream"), makeMockCloudSSEData(replyText: "Initial answer"))
                } else if n == 2 {
                    return (makeOKResponse(url: url, contentType: "text/event-stream"), makeMockCloudSSEData(replyText: "Regenerated answer"))
                } else if n == 3 {
                    // Fail-closed 503 zdr_unavailable on first attempt of turn 2
                    let resp = HTTPURLResponse(url: url, statusCode: 503, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
                    return (resp, Data("{\"error\":{\"code\":\"zdr_unavailable\",\"message\":\"No ZDR route\"}}".utf8))
                } else {
                    return (makeOKResponse(url: url, contentType: "text/event-stream"), makeMockCloudSSEData(replyText: "Recovered retry answer"))
                }
            }
            if url.path.contains("/v1/me") {
                return (makeOKResponse(url: url), Data("{\"email\":\"test@zdr.sh\",\"name\":\"Test\"}".utf8))
            }
            return (makeOKResponse(url: url), Data("{\"data\":[]}".utf8))
        }

        // Turn 1
        await coord.sendPrompt("Summarize the protocol")
        await waitUntilNotGenerating(coord)
        #expect(coord.messages.filter { $0.role == .user }.count == 1)
        #expect(coord.messages.last?.text == "Initial answer")

        // Regenerate assistant message -> user count MUST stay 1!
        let firstAsstID = coord.messages.last?.id
        await coord.regenerateAssistantMessage(id: firstAsstID)
        await waitUntilNotGenerating(coord)
        #expect(coord.messages.filter { $0.role == .user }.count == 1)
        #expect(coord.messages.filter { $0.role == .assistant }.count == 1)
        #expect(coord.messages.last?.text == "Regenerated answer")

        // Turn 2 fails closed before first byte -> leaves user message without assistant reply
        await coord.sendPrompt("Second question")
        await waitUntilNotGenerating(coord)
        #expect(coord.messages.filter { $0.role == .user }.count == 2)
        #expect(coord.messages.last?.role == .user)
        #expect(coord.bannerError?.kind == .zdrBlocked)

        // Retry last turn -> streams reply WITHOUT adding a 3rd user bubble!
        await coord.retryLastTurn()
        await waitUntilNotGenerating(coord)
        #expect(coord.messages.filter { $0.role == .user }.count == 2)
        #expect(coord.messages.filter { $0.role == .assistant }.count == 2)
        #expect(coord.messages.last?.text == "Recovered retry answer")

        // Guard against double-send while generating: draft must NOT be cleared or sent
        coord.isGenerating = true
        coord.composerDraft = "Should stay in draft"
        await coord.sendDraft()
        #expect(coord.composerDraft == "Should stay in draft")
        #expect(coord.messages.filter { $0.role == .user }.count == 2)
        coord.isGenerating = false
    }

    @Test("Default historyPolicy is .encryptedOnDevice, persists sessions automatically across relaunch, and honors explicit opt-out")
    @MainActor
    func historyPolicySwitchPersistsAndRestoresSessions() async throws {
        let hostID = "persist-\(UUID().uuidString.lowercased()).test"
        defer { SessionMockCloudURLProtocol.unregister(host: hostID) }

        let keychain = InMemoryKeychainStorage()
        let suiteName = "sh.zdr.tests.persist.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let vaultDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-persist-test-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: vaultDir)
        }

        let coord = try await makeSignedInCoordinator(
            hostID: hostID,
            keychain: keychain,
            defaults: defaults,
            vaultDirectoryURL: vaultDir
        ) { req in
            let url = req.url!
            if url.path.contains("/v1/chat/completions") {
                return (makeOKResponse(url: url, contentType: "text/event-stream"), makeMockCloudSSEData(replyText: "Persisted reply"))
            }
            if url.path.contains("/v1/me") {
                return (makeOKResponse(url: url), Data("{\"email\":\"test@zdr.sh\",\"name\":\"Test\"}".utf8))
            }
            return (makeOKResponse(url: url), Data("{\"data\":[]}".utf8))
        }

        // Starts in .encryptedOnDevice by default
        #expect(coord.historyPolicy == .encryptedOnDevice)

        // Create Chat 1 & Chat 2 (automatically encrypted on-device with ZDV2)
        let chat1ID = coord.activeSessionID
        await coord.sendPrompt("First persisted prompt")
        await waitUntilNotGenerating(coord)

        coord.startNewSession()
        let chat2ID = coord.activeSessionID
        await coord.sendPrompt("Second persisted prompt")
        await waitUntilNotGenerating(coord)
        #expect(coord.sessions.count == 2)
        await coord.syncVaultMode()

        // Relaunch a fresh HarnessCoordinator sharing the same Keychain, UserDefaults, and vaultDir
        let freshOrigin = URL(string: "https://\(hostID)")!
        let freshSession = ZDRURLSessionFactory.makeEphemeralTLS13Session(
            protocolClasses: [SessionMockCloudURLProtocol.self]
        )
        let freshCloud = try ZDRCloudTransport(
            appOrigin: freshOrigin,
            apiOrigin: freshOrigin,
            session: freshSession
        )
        let relaunched = HarnessCoordinator(
            keychain: keychain,
            userDefaults: defaults,
            cloudTransport: freshCloud,
            vaultDirectoryURL: vaultDir
        )
        await relaunched.bootstrap()
        relaunched.shutdownDiscovery()

        #expect(relaunched.historyPolicy == .encryptedOnDevice)
        #expect(relaunched.sessions.count == 2)
        let restored1 = try #require(relaunched.sessions.first(where: { $0.id == chat1ID }))
        let restored2 = try #require(relaunched.sessions.first(where: { $0.id == chat2ID }))
        #expect(restored1.messages.count == 2)
        #expect(restored1.messages[0].text == "First persisted prompt")
        #expect(restored1.messages[1].text == "Persisted reply")
        #expect(restored2.messages.count == 2)
        #expect(restored2.messages[0].text == "Second persisted prompt")

        // Explicit switch to .ephemeralRAMOnly burns disk vault and persists preference
        relaunched.historyPolicy = .ephemeralRAMOnly
        await relaunched.syncVaultMode()
        #expect(!FileManager.default.fileExists(atPath: vaultDir.path))
        let optedOut = HarnessCoordinator(
            keychain: keychain,
            userDefaults: defaults,
            cloudTransport: freshCloud,
            vaultDirectoryURL: vaultDir
        )
        #expect(optedOut.historyPolicy == .ephemeralRAMOnly)
    }
}
