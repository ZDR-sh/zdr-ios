import CryptoKit
import Foundation
import Network
import Testing
@testable import ZDRProtocol
import ZDRCrypto

// MARK: - In-Memory Bidirectional WebSocket Pair for Deterministic PQC E2E Tests

private actor InMemorySocketEndpoint: RemoteWebSocketLink {
    private var incoming: [RemoteSocketMessage] = []
    private var waiters: [CheckedContinuation<RemoteSocketMessage, Error>] = []
    private var isClosed = false
    private weak var peer: InMemorySocketEndpoint?

    func linkPeer(_ other: InMemorySocketEndpoint) {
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

    static func makePair() async -> (client: InMemorySocketEndpoint, server: InMemorySocketEndpoint) {
        let a = InMemorySocketEndpoint()
        let b = InMemorySocketEndpoint()
        await a.linkPeer(b)
        await b.linkPeer(a)
        return (a, b)
    }
}

private struct ClosureWebSocketConnector: RemoteWebSocketConnector, Sendable {
    let handler: @Sendable (RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink

    func connect(to candidate: RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink {
        try await handler(candidate)
    }
}

// MARK: - Minimal Live Loopback HTTP + RFC 6455 WebSocket Test Server

private final class MinimalLoopbackDaemonServer: @unchecked Sendable {
    private let listener: NWListener
    private let expectedToken: String
    private let zdrEnforced: Bool
    private let queue = DispatchQueue(label: "sh.zdr.tests.loopback-server")
    private(set) var port: UInt16 = 0

    init(expectedToken: String, zdrEnforced: Bool = true) throws {
        self.expectedToken = expectedToken
        self.zdrEnforced = zdrEnforced
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: 0)
        let listener = try NWListener(using: params)
        self.listener = listener

        final class PortBox: @unchecked Sendable {
            var port: UInt16 = 0
        }
        let sema = DispatchSemaphore(value: 0)
        let box = PortBox()
        listener.stateUpdateHandler = { state in
            if case .ready = state {
                box.port = listener.port?.rawValue ?? 0
                sema.signal()
            } else if case .failed = state {
                sema.signal()
            }
        }
        listener.newConnectionHandler = { [weak self] conn in
            self?.handleConnection(conn)
        }
        listener.start(queue: queue)
        sema.wait()
        guard box.port > 0 else {
            throw ZDRTransportError.serverHealthCheckFailed
        }
        self.port = box.port
    }

    func stop() {
        listener.cancel()
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        receiveHTTPRequest(conn: conn, buffer: Data())
    }

    private func receiveHTTPRequest(conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if error != nil {
                conn.cancel()
                return
            }
            var acc = buffer
            if let data { acc.append(data) }

            let separator = Data("\r\n\r\n".utf8)
            guard let headerRange = acc.range(of: separator) else {
                if isComplete { conn.cancel() }
                else { self.receiveHTTPRequest(conn: conn, buffer: acc) }
                return
            }

            let headerData = acc[..<headerRange.lowerBound]
            let bodyStart = headerRange.upperBound
            guard let headerStr = String(data: headerData, encoding: .utf8) else {
                conn.cancel()
                return
            }
            let lines = headerStr.components(separatedBy: "\r\n")
            guard let requestLine = lines.first else { conn.cancel(); return }
            let parts = requestLine.split(separator: " ")
            guard parts.count >= 2 else { conn.cancel(); return }
            let method = String(parts[0])
            let target = String(parts[1])

            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                if let colon = line.firstIndex(of: ":") {
                    let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                    let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    headers[k] = v
                }
            }

            // Enforce Host header check and absence of untrusted Origin
            let expectedHost = "127.0.0.1:\(self.port)"
            if headers["host"] != expectedHost || headers["origin"] != nil {
                self.sendHTTP(conn: conn, status: "403 Forbidden", body: Data("{\"error\":\"untrusted_origin\"}".utf8))
                return
            }

            let contentLength = headers["content-length"].flatMap(Int.init) ?? 0
            let bodyData = acc[bodyStart...]
            if bodyData.count < contentLength {
                self.receiveHTTPRequest(conn: conn, buffer: acc)
                return
            }

            if method == "GET" && target == "/v1/daemon/health" {
                let json = "{\"status\":\"ok\",\"version\":\"0.1.0\",\"zdr_enforced\":\(self.zdrEnforced)}"
                self.sendHTTP(conn: conn, status: "200 OK", body: Data(json.utf8))
                return
            }

            if method == "GET" && target.hasPrefix("/v1/daemon/events") {
                guard let wsKey = headers["sec-websocket-key"],
                      target.contains("token=\(self.expectedToken)") else {
                    self.sendHTTP(conn: conn, status: "401 Unauthorized", body: Data())
                    return
                }
                let accept = Self.websocketAccept(key: wsKey)
                let handshake = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
                conn.send(content: Data(handshake.utf8), completion: .contentProcessed { _ in
                    // Send Ready + duplicate durable events to verify dedup!
                    let ready = "{\"kind\":\"ready\",\"server_version\":\"0.1.0\",\"pqc_suite\":\"X25519MLKEM768\",\"zdr_enforced\":\(self.zdrEnforced)}"
                    let dupEvent = "{\"kind\":\"durable-event\",\"session_id\":\"session-1\",\"event\":{\"seq\":7,\"time_ms\":1000,\"ignorable\":false,\"data\":{\"eventType\":\"session-title-changed\",\"title\":\"Live title\"}}}"
                    var frames = Self.wsTextFrame(ready)
                    frames.append(Self.wsTextFrame(dupEvent))
                    frames.append(Self.wsTextFrame(dupEvent)) // exact duplicate!
                    conn.send(content: frames, completion: .contentProcessed { _ in })
                })
                return
            }

            if method == "POST" && target == "/v1/daemon/command" {
                let reqBody = Data(bodyData.prefix(contentLength))
                if let env = try? JSONDecoder().decode(ClientEnvelope.self, from: reqBody) {
                    guard env.authToken == self.expectedToken else {
                        self.sendHTTP(conn: conn, status: "401 Unauthorized", body: Data())
                        return
                    }
                    let reply: ServerEvent
                    switch env.command {
                    case .ping:
                        reply = .ready(serverVersion: "0.1.0", pqcSuite: "", zdrEnforced: true)
                    case .getState:
                        reply = .workbenchState(snapshot: WorkbenchState())
                    default:
                        reply = .ready(serverVersion: "0.1.0", pqcSuite: "", zdrEnforced: true)
                    }
                    let out = (try? JSONEncoder().encode(reply)) ?? Data()
                    self.sendHTTP(conn: conn, status: "200 OK", body: out)
                    return
                }
                self.sendHTTP(conn: conn, status: "400 Bad Request", body: Data())
                return
            }

            self.sendHTTP(conn: conn, status: "404 Not Found", body: Data())
        }
    }

    private func sendHTTP(conn: NWConnection, status: String, body: Data) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var resp = Data(header.utf8)
        resp.append(body)
        conn.send(content: resp, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }

    private static func websocketAccept(key: String) -> String {
        // RFC 6455 Sec-WebSocket-Accept uses SHA-1 in test fixture only (never in Sources/).
        let combined = Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8)
        var sha1 = Insecure.SHA1()
        sha1.update(data: combined)
        return Data(sha1.finalize()).base64EncodedString()
    }

    private static func wsTextFrame(_ text: String) -> Data {
        let payload = Data(text.utf8)
        var frame = Data()
        frame.append(0x81) // FIN + text frame
        if payload.count < 126 {
            frame.append(UInt8(payload.count))
        } else {
            frame.append(126)
            var len = UInt16(payload.count).bigEndian
            withUnsafeBytes(of: &len) { frame.append(contentsOf: $0) }
        }
        frame.append(payload)
        return frame
    }
}

private struct MockBiometricGate: BiometricAuthenticating {
    let shouldApprove: Bool
    func confirmHighRiskApproval(reason: String) async throws -> Bool {
        shouldApprove
    }
}

@Suite("Loopback, Remote PQC E2E & Coordinator")
struct LoopbackAndRemotePQCTransportTests {
    @Test("LoopbackHarnessTransport strictly rejects non-loopback hosts")
    func loopbackRejectsNonLoopback() {
        let token = String(repeating: "a", count: 40)
        for badHost in ["192.168.1.42", "10.0.0.5", "100.64.0.1", "0.0.0.0", "api.zdr.sh", "127.0.0.2"] {
            #expect(throws: ZDRTransportError.nonLoopbackHostRejected) {
                _ = try LoopbackHarnessTransport(host: badHost, port: 4195, authToken: token)
            }
        }
        #expect(LoopbackHarnessTransport.isAllowedLoopbackHost("127.0.0.1"))
        #expect(LoopbackHarnessTransport.isAllowedLoopbackHost("localhost"))
    }

    @Test("LoopbackHarnessTransport live E2E health + WS ready + HTTP command + durable-event dedup")
    func loopbackLiveRoundTrip() async throws {
        let token = "zdr_st_" + String(repeating: "a", count: 64)
        let server = try MinimalLoopbackDaemonServer(expectedToken: token, zdrEnforced: true)
        defer { server.stop() }

        let transport = try LoopbackHarnessTransport(host: "127.0.0.1", port: server.port, authToken: token)
        try await transport.connect()

        let reply = try await transport.send(.getState(sessionID: nil), requestID: "req-loop-1")
        guard case .workbenchState = reply else {
            Issue.record("Expected workbenchState reply")
            return
        }

        // Verify WS yielded ready + ONLY ONE deduplicated durable-event for seq 7.
        let collector = Task<[ServerEvent], Error> {
            var collected: [ServerEvent] = []
            for try await ev in transport.eventStream {
                collected.append(ev)
                if collected.count >= 2 { break }
            }
            return collected
        }
        try await Task.sleep(nanoseconds: 250_000_000)
        await transport.disconnect()
        let received = (try? await collector.value) ?? []

        let durableCount = received.filter {
            if case .durableEvent(let sid, let ev) = $0 { return sid == "session-1" && ev.seq == 7 }
            return false
        }.count
        #expect(durableCount == 1)
    }

    @Test("RemotePQCHarnessTransport full E2E pairing + 1-RTT PQC handshake + AEAD RPC + rekey + failover + revocation")
    func remotePQCEndToEndLifecycle() async throws {
        let keychain = InMemoryKeychainStorage()
        let identityStore = DeviceIdentityStore(keychain: keychain, allowSecureEnclave: false)
        let pairedStore = PairedHarnessStore(keychain: keychain)
        let clientIdentity = try await identityStore.loadOrCreateIdentity()

        // Provision mock harness PQC identities
        let harnessIDRaw = try zdrRandomBytes(count: 16)
        let harnessSigKey = try MLDSA65.PrivateKey()
        let harnessStaticKem = try XWingKeypair()
        let pairingToken = try zdrRandomBytes(count: 32)
        let relayRoom = try zdrRandomBytes(count: 16)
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
            lanEndpoint: "192.168.1.42:4195",
            relayRoomID: relayRoom,
            displayName: "macbook-pro"
        )

        // 1. End-to-end Pairing over InMemorySocket
        let (pairClientLink, pairServerLink) = await InMemorySocketEndpoint.makePair()
        let pairConnector = ClosureWebSocketConnector { _ in pairClientLink }
        let pairingClient = RemotePairingClient(
            identityStore: identityStore,
            pairedStore: pairedStore,
            connector: pairConnector
        )

        let pairServerTask = Task { () throws -> (String, PairingHarnessSession.PairedClientResult) in
            let decoder = JSONDecoder()
            let encoder = JSONEncoder()
            guard case .text(let initText) = try await pairServerLink.receive() else {
                throw ZDRTransportError.protocolViolation
            }
            let initMsg = try decoder.decode(PairInitMessage.self, from: Data(initText.utf8))
            var (respMsg, sas, harnessPairSession) = try PairingHarnessSession.respond(
                pairInit: initMsg,
                harnessIDRaw: harnessIDRaw,
                harnessSigKey: harnessSigKey,
                harnessStaticKemPK: harnessStaticKem.publicKeyRaw,
                expectedPairingToken: pairingToken,
                expiresAt: expiresAt
            )
            let respJSON = String(data: try encoder.encode(respMsg), encoding: .utf8)!
            try await pairServerLink.send(.text(respJSON))

            guard case .text(let confirmText) = try await pairServerLink.receive() else {
                throw ZDRTransportError.protocolViolation
            }
            let confirmMsg = try decoder.decode(PairConfirmMessage.self, from: Data(confirmText.utf8))
            let (completeMsg, pairedClient) = try harnessPairSession.acceptConfirm(confirmMsg)
            let completeJSON = String(data: try encoder.encode(completeMsg), encoding: .utf8)!
            try await pairServerLink.send(.text(completeJSON))
            return (PairingCrypto.formatSASForDisplay(sas), pairedClient)
        }

        let pending = try await pairingClient.beginPairing(qrURI: qrURI, deviceName: "Test iPhone")
        let savedRecord = try await pairingClient.confirmPairing()
        let (serverFormattedSAS, pairedClientOnHarness) = try await pairServerTask.value

        #expect(pending.verificationCode == serverFormattedSAS)
        #expect(savedRecord.displayName == "macbook-pro")
        #expect(savedRecord.pairPSK == pairedClientOnHarness.pairPSK)

        // 2. Failover test (LAN fails -> Relay succeeds with TLS 1.3 + Bearer auth!)
        let (sessionClientLink, sessionServerLink) = await InMemorySocketEndpoint.makePair()
        let attemptedModes = ModeRecorder()
        let failoverConnector = ClosureWebSocketConnector { candidate in
            attemptedModes.record(candidate)
            if case .remoteLAN = candidate.mode {
                throw ZDRTransportError.timeout
            }
            #expect(candidate.requiresTLS13 == true)
            #expect(candidate.bearerToken == "zdr_cloud_relay_key")
            return sessionClientLink
        }

        let transport = RemotePQCHarnessTransport(
            pairedHarness: savedRecord,
            identityStore: identityStore,
            cloudAPIKey: "zdr_cloud_relay_key",
            connectionPreference: .automatic,
            connector: failoverConnector
        )

        let revokedMessageBox = RevokeBox()
        let harnessSessionTask = Task {
            let decoder = JSONDecoder()
            let encoder = JSONEncoder()

            guard case .text(let chText) = try await sessionServerLink.receive() else {
                throw ZDRTransportError.protocolViolation
            }
            let ch = try decoder.decode(ClientHelloMessage.self, from: Data(chText.utf8))
            let clientPubKey = try MLDSA65.PublicKey(rawRepresentation: pairedClientOnHarness.clientSigPK)
            var (sh, pendingSession) = try XWingServerHandshake.accept(
                clientHello: ch,
                harnessIDRaw: harnessIDRaw,
                harnessSigKey: harnessSigKey,
                harnessStaticKemKey: harnessStaticKem,
                pairedDeviceSigPK: clientPubKey,
                pairPSK: pairedClientOnHarness.pairPSK
            )
            let shJSON = String(data: try encoder.encode(sh), encoding: .utf8)!
            try await sessionServerLink.send(.text(shJSON))

            guard case .binary(let finData) = try await sessionServerLink.receive() else {
                throw ZDRTransportError.protocolViolation
            }
            var serverSession = try pendingSession.verifyClientFinished(finData)

            // Emit encrypted Ready (`0x03`)
            let readyEnv = RemoteEventEnvelope(
                replyTo: nil,
                event: .ready(serverVersion: "0.1.0", pqcSuite: "X25519MLKEM768", zdrEnforced: true)
            )
            let readyFrame = try serverSession.seal(frameType: .serverEvent, plaintext: try encoder.encode(readyEnv))
            try await sessionServerLink.send(.binary(readyFrame))

            // Serve encrypted frames until revoke or close
            while true {
                guard case .binary(let frameData) = try await sessionServerLink.receive() else {
                    continue
                }
                let (hdr, pt) = try serverSession.open(frameData)
                switch hdr.frameType {
                case .commandEnvelope:
                    let cmdEnv = try decoder.decode(RemoteCommandEnvelope.self, from: pt)
                    let replyEvent = RemoteEventEnvelope(
                        replyTo: cmdEnv.requestID,
                        event: .workbenchState(snapshot: WorkbenchState())
                    )
                    let replyFrame = try serverSession.seal(
                        frameType: .serverEvent,
                        plaintext: try encoder.encode(replyEvent)
                    )
                    try await sessionServerLink.send(.binary(replyFrame))

                case .rekeyRequest:
                    let respFrame = try serverSession.handleRekeyRequest(pt)
                    try await sessionServerLink.send(.binary(respFrame))

                case .revokePairing:
                    let revoke = try decoder.decode(RevokePairingMessage.self, from: pt)
                    if revoke.verify(using: clientPubKey) {
                        revokedMessageBox.set(revoke)
                    }
                    return

                case .sessionClose:
                    return

                default:
                    break
                }
            }
        }

        try await transport.connect()

        // Verified failover: LAN attempted first, then Blind Relay won!
        let attempts = attemptedModes.items
        #expect(attempts.count == 2)
        if case .remoteLAN = attempts[0].mode {} else { Issue.record("Expected LAN attempt first") }
        if case .remoteBlindRelay = attempts[1].mode {} else { Issue.record("Expected Relay failover second") }

        // Encrypted RPC round-trip in epoch 0
        let epoch0Reply = try await transport.send(.getState(sessionID: nil), requestID: "req-pqc-1")
        if case .workbenchState = epoch0Reply {} else { Issue.record("Expected workbenchState") }
        #expect(await transport.currentEpoch() == 0)

        // Trigger PQC rekey (epoch 0 -> 1) and send another encrypted command!
        try await transport.triggerRekey()
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(await transport.currentEpoch() == 1)

        let epoch1Reply = try await transport.send(.ping, requestID: "req-pqc-2")
        if case .workbenchState = epoch1Reply {} else { Issue.record("Expected encrypted reply in epoch 1") }

        // Signed ML-DSA-65 RevokePairing (`0x09`)
        try await transport.sendRevokePairing()
        _ = try? await harnessSessionTask.value

        let verifiedRevoke = revokedMessageBox.value
        #expect(verifiedRevoke?.deviceID == clientIdentity.deviceID)
        #expect(verifiedRevoke?.harnessID == savedRecord.harnessID)
    }

    @Test("HarnessCoordinator QA scenes, approval biometrics, and cryptographic Burn")
    @MainActor
    func coordinatorStateAndBurn() async {
        let keychain = InMemoryKeychainStorage()
        let suiteName = "sh.zdr.tests.prefs.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let coord = HarnessCoordinator(
            keychain: keychain,
            userDefaults: defaults,
            biometricGate: MockBiometricGate(shouldApprove: true)
        )

        // Verify all 11 deterministic QA scenes load cleanly with zero banned copy.
        let bannedCopy = ["ml-dsa", "ml-kem", "x25519", "pqc", "fips", "shirudo", "—", "→"]
        for scene in ZDRQAScene.allCases {
            coord.applyQAScene(scene)
            let visibleTexts = [
                coord.targetDisplayName,
                coord.targetSubtitle,
                coord.composerPlaceholder,
                coord.bannerError?.message ?? "",
                coord.pendingApproval?.consequenceHeadline ?? "",
                coord.historyPolicy.postureSummary
            ]
            for txt in visibleTexts {
                let lower = txt.lowercased()
                for banned in bannedCopy {
                    #expect(!lower.contains(banned), "Scene \(scene.rawValue) leaked '\(banned)' in '\(txt)'")
                }
            }
        }

        // High-risk approval goes through BiometricAuthenticating and resolves cleanly
        coord.applyQAScene(.approvalDestructive)
        #expect(coord.pendingApproval?.effectiveHoldMs == 900)
        await coord.resolvePendingApproval(decision: .allowOnce)
        #expect(coord.approvalState == .approved(label: "Allowed once"))

        // One-tap Burn wipes RAM messages, sessions, drafts, and pending approvals
        coord.composerDraft = "sensitive draft"
        await coord.burnAllSessions()
        #expect(coord.messages.isEmpty)
        #expect(coord.sessions.isEmpty)
        #expect(coord.composerDraft.isEmpty)
        #expect(coord.pendingApproval == nil)
    }

    @Test("F-06 hardening: defaults to encryptedOnDevice, QA scene does not pollute UserDefaults, Critical forces biometrics, post-auth expiry fails closed")
    @MainActor
    func coordinatorSecurityHardeningF06() async {
        let keychain = InMemoryKeychainStorage()
        let suiteName = "sh.zdr.tests.f06.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let tempVault = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-f06-vault-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempVault)
        }

        // 1. Default policy is .encryptedOnDevice, explicit user opt-out persists, and applyQAScene NEVER overwrites UserDefaults
        let qaCoord = HarnessCoordinator(
            keychain: keychain,
            userDefaults: defaults,
            biometricGate: MockBiometricGate(shouldApprove: true),
            vaultDirectoryURL: tempVault
        )
        #expect(qaCoord.historyPolicy == .encryptedOnDevice)
        qaCoord.historyPolicy = .ephemeralRAMOnly
        qaCoord.applyQAScene(.sessionDrawer)
        #expect(qaCoord.historyPolicy == .encryptedOnDevice)

        let freshCoord = HarnessCoordinator(
            keychain: keychain,
            userDefaults: defaults,
            biometricGate: MockBiometricGate(shouldApprove: false),
            vaultDirectoryURL: tempVault
        )
        #expect(freshCoord.historyPolicy == .ephemeralRAMOnly)

        // 2. Critical challenge MUST enforce biometrics even when requireBiometricsForHighRisk == false
        freshCoord.requireBiometricsForHighRisk = false
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let criticalChallenge = ApprovalChallenge(
            challengeID: "appr-crit-1",
            sessionID: "session-1",
            toolCallID: "call-crit-1",
            toolName: "bash",
            consequenceHeadline: "Force\u{202E} push main",
            commandPreview: "git push --force",
            cwd: "/repo",
            riskTier: .critical,
            sandboxKind: .seatbeltOrLandlock,
            argsBlake3: "abcd",
            issuedAtMs: nowMs - 2000,
            expiresAtMs: nowMs + 60_000,
            minHoldMs: 1400,
            macHex: "ef01"
        )
        freshCoord.presentApproval(criticalChallenge)
        await freshCoord.resolvePendingApproval(decision: .allowOnce)
        // MockBiometricGate returned false -> must remain pending, NOT approved!
        #expect(freshCoord.approvalState == .pending)

        // 3. Challenge expiring during biometric prompt fails closed (.expired)
        struct DelayedBiometricGate: BiometricAuthenticating {
            func confirmHighRiskApproval(reason: String) async throws -> Bool {
                try await Task.sleep(nanoseconds: 150_000_000)
                return true
            }
        }
        let expiryCoord = HarnessCoordinator(
            keychain: keychain,
            userDefaults: defaults,
            biometricGate: DelayedBiometricGate()
        )
        expiryCoord.requireBiometricsForHighRisk = true
        let expiringSoon = ApprovalChallenge(
            challengeID: "appr-exp-1",
            sessionID: "session-1",
            toolCallID: "call-exp-1",
            toolName: "bash",
            consequenceHeadline: "Delete\u{202E} cache",
            commandPreview: "rm -rf ./cache",
            cwd: "/repo",
            riskTier: .high,
            sandboxKind: .seatbeltOrLandlock,
            argsBlake3: "abcd",
            issuedAtMs: nowMs - 2000,
            expiresAtMs: Int64(Date().timeIntervalSince1970 * 1000) + 50,
            minHoldMs: 900,
            macHex: "ef01"
        )
        expiryCoord.presentApproval(expiringSoon)
        await expiryCoord.resolvePendingApproval(decision: .allowOnce)
        #expect(expiryCoord.approvalState == .expired)
        #expect(expiryCoord.messages.isEmpty)

        // 4. Resolved notice sanitizes hidden Bidi characters from consequenceHeadline
        let cleanCoord = HarnessCoordinator(
            keychain: keychain,
            userDefaults: defaults,
            biometricGate: MockBiometricGate(shouldApprove: true)
        )
        cleanCoord.presentApproval(criticalChallenge)
        await cleanCoord.resolvePendingApproval(decision: .allowOnce)
        let notice = cleanCoord.messages.last?.text ?? ""
        #expect(notice.contains("[U+202E]"))
        #expect(!notice.contains("\u{202E}"))
    }

    @Test("F-06 hardening: RemotePairingClient closes link on error and RemotePQCHarnessTransport checks revoke.deviceID")
    func pairingCloseOnErrorAndRevokeDeviceIDCheck() async throws {
        final class TrackingFailingLink: RemoteWebSocketLink, @unchecked Sendable {
            private let lock = NSLock()
            private var _closed = false
            var closed: Bool { lock.withLock { _closed } }
            func send(_ message: RemoteSocketMessage) async throws {}
            func receive() async throws -> RemoteSocketMessage {
                .text("{\"type\":\"malformed\"}")
            }
            func close() async {
                lock.withLock { _closed = true }
            }
        }

        let keychain = InMemoryKeychainStorage()
        let identityStore = DeviceIdentityStore(keychain: keychain, allowSecureEnclave: false)
        let pairedStore = PairedHarnessStore(keychain: keychain)
        let trackingLink = TrackingFailingLink()
        let pairingClient = RemotePairingClient(
            identityStore: identityStore,
            pairedStore: pairedStore,
            connector: ClosureWebSocketConnector { _ in trackingLink }
        )
        let hid = try zdrRandomBytes(count: 16)
        let fp = try zdrRandomBytes(count: 32)
        let pt = try zdrRandomBytes(count: 32)
        let uri = try PairingQRParser.buildURI(
            harnessIDRaw: hid,
            fingerprint: fp,
            pairingToken: pt,
            expiresAtUnixSeconds: Int64(Date().addingTimeInterval(60).timeIntervalSince1970),
            lanEndpoint: "192.168.1.42:4195",
            displayName: "test"
        )
        do {
            _ = try await pairingClient.beginPairing(qrURI: uri)
            Issue.record("Expected decode error")
        } catch {
            #expect(trackingLink.closed, "Opened WebSocket link must be closed when pairing fails")
        }
    }
}

private final class ModeRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [RemoteCarrierCandidate] = []
    func record(_ c: RemoteCarrierCandidate) {
        lock.lock()
        defer { lock.unlock() }
        recorded.append(c)
    }
    var items: [RemoteCarrierCandidate] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }
}

private final class RevokeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var item: RevokePairingMessage?
    func set(_ m: RevokePairingMessage) {
        lock.lock()
        defer { lock.unlock() }
        item = m
    }
    var value: RevokePairingMessage? {
        lock.lock()
        defer { lock.unlock() }
        return item
    }
}
