import Foundation
import Testing
@testable import ZDRProtocol
import ZDRCrypto

private struct LiveE2EConfig: Codable, Sendable {
    let coordDir: String?
    let remoteURI: String?
    let loopbackPort: UInt16?
    let loopbackToken: String?

    static let configFileURL = URL(fileURLWithPath: "/tmp/zdr-live-e2e-config.json")

    static func load() -> LiveE2EConfig? {
        let env = ProcessInfo.processInfo.environment
        if env["ZDR_LIVE_E2E_DIR"] != nil || env["ZDR_LIVE_RUST_LOOPBACK_PORT"] != nil {
            return LiveE2EConfig(
                coordDir: env["ZDR_LIVE_E2E_DIR"],
                remoteURI: env["ZDR_LIVE_RUST_REMOTE_URI"],
                loopbackPort: env["ZDR_LIVE_RUST_LOOPBACK_PORT"].flatMap(UInt16.init),
                loopbackToken: env["ZDR_LIVE_RUST_LOOPBACK_TOKEN"]
            )
        }
        guard let data = try? Data(contentsOf: configFileURL) else {
            return nil
        }
        return try? JSONDecoder().decode(LiveE2EConfig.self, from: data)
    }
}

/// Env-gated live cross-process Swift iOS Simulator <-> Rust `zdr-harness` / `zdr-cli` E2E tests.
/// Skipped automatically during normal hermetic `xcodebuild test` runs unless `ZDR_LIVE_*` env vars
/// or `/tmp/zdr-live-e2e-config.json` is active.
@Suite("Live Swift <-> Rust E2E Interop")
struct LiveRustE2ETests {
    @Test(
        "Live Swift iOS Simulator <-> Rust zdr-remote/v1 PQC pairing, session, commands, approval, rekey, and revocation",
        .enabled(if: LiveE2EConfig.load()?.remoteURI != nil)
    )
    func liveSwiftToRustRemotePQCE2E() async throws {
        let cfg = try #require(LiveE2EConfig.load())
        let coordDir = URL(fileURLWithPath: try #require(cfg.coordDir), isDirectory: true)
        let qrURI = try #require(cfg.remoteURI)
        let transcriptURL = coordDir.appendingPathComponent("swift-remote-transcript.txt")

        var logLines: [String] = []
        func log(_ line: String) {
            logLines.append(line)
            print("[LIVE-E2E-REMOTE] \(line)")
        }

        let keychain = InMemoryKeychainStorage()
        let identityStore = DeviceIdentityStore(keychain: keychain, allowSecureEnclave: false)
        let pairedStore = PairedHarnessStore(keychain: keychain)
        let identity = try await identityStore.loadOrCreateIdentity()
        log("Client ML-DSA-65 identity provisioned: device_id=\(identity.deviceID), tier=\(identity.tier.rawValue)")

        // 1. Live Pairing: Swift RemotePairingClient -> Rust `zdr remote pair`
        let pairingClient = RemotePairingClient(
            identityStore: identityStore,
            pairedStore: pairedStore,
            allowLoopbackForTesting: true
        )
        let pending = try await pairingClient.beginPairing(
            qrURI: qrURI,
            deviceName: "ZDR iOS Simulator"
        )
        log("Swift computed 6-digit verification code: \(pending.verificationCode) for \(pending.displayName) (\(pending.harnessID))")

        // Write Swift's SAS so host orchestrator verifies exact equality with Rust's printed SAS and sends `y`
        let swiftSASURL = coordDir.appendingPathComponent("swift-sas.txt")
        try pending.verificationCode.write(to: swiftSASURL, atomically: true, encoding: .utf8)

        // Wait for host orchestrator to write Rust's printed SAS
        let rustSASURL = coordDir.appendingPathComponent("rust-sas.txt")
        let rustSAS = try await waitForFileString(at: rustSASURL, timeoutSeconds: 15)
        log("Rust printed 6-digit verification code: \(rustSAS)")
        #expect(pending.verificationCode == rustSAS, "Swift SAS (\(pending.verificationCode)) must match Rust SAS (\(rustSAS))")

        // Send PairConfirm and verify PairComplete ML-DSA-65 signature from Rust
        let savedRecord = try await pairingClient.confirmPairing()
        log("Pairing finalized & saved to Keychain: harness_id=\(savedRecord.harnessID), fp8=\(savedRecord.fingerprintShort8)")
        #expect(savedRecord.harnessID == pending.harnessID)

        // Signal host orchestrator to start `zdr remote serve`
        let pairedDoneURL = coordDir.appendingPathComponent("swift-paired-done.txt")
        try identity.deviceID.write(to: pairedDoneURL, atomically: true, encoding: .utf8)

        // Wait for host orchestrator to start `zdr remote serve` and publish its listening port
        let servePortURL = coordDir.appendingPathComponent("rust-serve-port.txt")
        let servePortStr = try await waitForFileString(at: servePortURL, timeoutSeconds: 15)
        let servePort = try #require(UInt16(servePortStr))
        log("Connecting RemotePQCHarnessTransport to live Rust ws://127.0.0.1:\(servePort)/v1/remote/ws")

        // 2. Live 1-RTT PQC Handshake + Encrypted Commands + High-Risk Approval + Rekey
        let transport = RemotePQCHarnessTransport(
            pairedHarness: savedRecord,
            identityStore: identityStore,
            bonjourEndpointHint: "127.0.0.1:\(servePort)",
            connectionPreference: .automatic,
            allowLoopbackForTesting: true
        )
        try await transport.connect()
        log("1-RTT PQC handshake succeeded and received encrypted ServerEvent.ready(zdrEnforced: true)")

        // 2a. Encrypted `get-state`
        let stateReply = try await transport.send(.getState(sessionID: nil), requestID: "req-live-state-1")
        guard case .workbenchState(let initialSnapshot) = stateReply else {
            Issue.record("Expected workbenchState from live Rust harness, got: \(stateReply)")
            return
        }
        log("Encrypted get-state OK: models=\(initialSnapshot.models.count), sessions=\(initialSnapshot.sessions.count)")
        #expect(!initialSnapshot.models.isEmpty)

        // 2b. Encrypted `create-session` (verifies camelCase SessionHeader wire decoding from real Rust!)
        let createdReply = try await transport.send(
            .createSession(cwd: nil, model: nil, title: "Live Swift-Rust PQC E2E"),
            requestID: "req-live-create-1"
        )
        guard case .sessionCreated(let header) = createdReply else {
            Issue.record("Expected sessionCreated from live Rust harness, got: \(createdReply)")
            return
        }
        log("Encrypted create-session OK: id=\(header.id), version=\(header.version), origin=\(header.origin)")
        #expect(header.version == 4)
        #expect(header.id.hasPrefix("session-"))

        // 2c. Encrypted `request-tool-approval` -> live Rust High-risk ApprovalChallenge (min_hold_ms = 900)
        let approvalReply = try await transport.send(
            .requestToolApproval(sessionID: header.id, command: "cargo publish --workspace --dry-run"),
            requestID: "req-live-appr-req-1"
        )
        guard case .durableEvent(_, let sessionEvent) = approvalReply,
              case .approvalRequested(let challenge) = sessionEvent.data else {
            Issue.record("Expected durableEvent(approvalRequested), got: \(approvalReply)")
            return
        }
        log("Received live ApprovalChallenge: id=\(challenge.challengeID), risk=\(challenge.riskTier.rawValue), min_hold_ms=\(challenge.minHoldMs)")
        #expect(challenge.riskTier == .high)
        #expect(challenge.minHoldMs == 900)
        #expect(challenge.effectiveHoldMs == 900)

        // Prove server-clock min_hold_ms enforcement: immediate resolve BEFORE 900ms MUST be rejected by Rust!
        do {
            _ = try await transport.send(
                .resolveApproval(
                    sessionID: header.id,
                    challengeID: challenge.challengeID,
                    macHex: challenge.macHex,
                    decision: .allowOnce,
                    ruleGrant: nil
                ),
                requestID: "req-live-appr-too-fast"
            )
            Issue.record("Expected Rust ApprovalBroker to reject immediate resolve before 900ms hold")
        } catch let err as ZDRTransportError {
            log("Early resolve (<900ms) correctly rejected by live Rust server: \(err)")
            if case .commandRejected(let code, _) = err {
                #expect(code == "harness_error")
            }
        }

        // Wait past server min_hold_ms (900ms + 150ms headroom), then resolve cleanly!
        try await Task.sleep(nanoseconds: 1_050_000_000)
        let resolvedReply = try await transport.send(
            .resolveApproval(
                sessionID: header.id,
                challengeID: challenge.challengeID,
                macHex: challenge.macHex,
                decision: .allowOnce,
                ruleGrant: nil
            ),
            requestID: "req-live-appr-ok"
        )
        log("Held resolve (>=900ms) accepted by live Rust server: \(resolvedReply)")

        // Confirm pending_approval is now cleared in authoritative WorkbenchState
        let afterApprState = try await transport.send(.getState(sessionID: header.id), requestID: "req-live-state-2")
        guard case .workbenchState(let postSnapshot) = afterApprState else {
            Issue.record("Expected post-approval workbenchState")
            return
        }
        #expect(postSnapshot.activeSession?.id == header.id)
        #expect(postSnapshot.activeSession?.pendingApproval == nil)
        log("Post-approval WorkbenchState verified: active_session=\(header.id), pending_approval=nil")

        // 2d. Live In-Session PQC Rekey (Epoch 0 -> Epoch 1) + Encrypted Ping in Epoch 1!
        #expect(await transport.currentEpoch() == 0)
        try await transport.triggerRekey()
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(await transport.currentEpoch() == 1)
        let epoch1Ping = try await transport.send(.ping, requestID: "req-live-epoch1-ping")
        guard case .ready(_, _, let epoch1Zdr) = epoch1Ping, epoch1Zdr else {
            Issue.record("Expected encrypted Ready reply in epoch 1, got: \(epoch1Ping)")
            return
        }
        log("Live PQC Rekey (epoch 0 -> 1) and epoch-1 encrypted ping succeeded!")

        // 2e. Live Signed ML-DSA-65 RevokePairing (`0x09`) + Tombstone Reconnect Rejection!
        try await transport.sendRevokePairing()
        log("Sent signed ML-DSA-65 RevokePairing (0x09) to live Rust server")
        try await Task.sleep(nanoseconds: 250_000_000)

        let reconnectTransport = RemotePQCHarnessTransport(
            pairedHarness: savedRecord,
            identityStore: identityStore,
            bonjourEndpointHint: "127.0.0.1:\(servePort)",
            connectionPreference: .automatic,
            allowLoopbackForTesting: true
        )
        do {
            try await reconnectTransport.connect()
            Issue.record("Expected revoked device reconnect to be rejected by Rust tombstone!")
        } catch {
            log("Reconnect after RevokePairing cleanly rejected by Rust revocation tombstone: \(error)")
        }

        try logLines.joined(separator: "\n").write(to: transcriptURL, atomically: true, encoding: .utf8)
    }

    @Test(
        "Live Swift iOS Simulator <-> Rust zdr serve loopback daemon E2E",
        .enabled(if: LiveE2EConfig.load()?.loopbackPort != nil)
    )
    func liveSwiftToRustLoopbackDaemonE2E() async throws {
        let cfg = try #require(LiveE2EConfig.load())
        let port = try #require(cfg.loopbackPort)
        let token = try #require(cfg.loopbackToken)

        var logLines: [String] = []
        func log(_ line: String) {
            logLines.append(line)
            print("[LIVE-E2E-LOOPBACK] \(line)")
        }

        let transport = try LoopbackHarnessTransport(
            host: "127.0.0.1",
            port: port,
            authToken: token
        )

        // 1. Health check + WS-first ServerEvent.ready(zdrEnforced: true)
        try await transport.connect()
        log("Loopback connect OK on 127.0.0.1:\(port) (health + WS Ready zdr_enforced=true verified)")

        // 2. HTTP POST /v1/daemon/command get-state
        let stateReply = try await transport.send(.getState(sessionID: nil), requestID: "req-loop-live-1")
        guard case .workbenchState(let snapshot) = stateReply else {
            Issue.record("Expected workbenchState from Rust daemon, got: \(stateReply)")
            return
        }
        log("Loopback get-state OK: models=\(snapshot.models.count), sessions=\(snapshot.sessions.count)")
        #expect(!snapshot.models.isEmpty)

        // 3. HTTP POST /v1/daemon/command create-session
        let created = try await transport.send(
            .createSession(cwd: nil, model: nil, title: "Live Loopback Simulator E2E"),
            requestID: "req-loop-live-2"
        )
        guard case .sessionCreated(let header) = created else {
            Issue.record("Expected sessionCreated from Rust daemon, got: \(created)")
            return
        }
        log("Loopback create-session OK: id=\(header.id), version=\(header.version)")
        #expect(header.version == 4)

        // 4. Re-fetch get-state to confirm newly created session is persisted & active
        let updated = try await transport.send(.getState(sessionID: header.id), requestID: "req-loop-live-3")
        guard case .workbenchState(let postSnapshot) = updated else {
            Issue.record("Expected updated workbenchState")
            return
        }
        #expect(postSnapshot.activeSession?.id == header.id)
        log("Loopback post-create get-state verified: active_session=\(header.id)")

        await transport.disconnect()

        if let dir = cfg.coordDir {
            let outURL = URL(fileURLWithPath: dir, isDirectory: true)
                .appendingPathComponent("swift-loopback-transcript.txt")
            try logLines.joined(separator: "\n").write(to: outURL, atomically: true, encoding: .utf8)
        }
    }

    private func waitForFileString(at url: URL, timeoutSeconds: Int) async throws -> String {
        let deadline = Date().addingTimeInterval(TimeInterval(timeoutSeconds))
        while Date() < deadline {
            if let text = try? String(contentsOf: url, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                return text
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw ZDRTransportError.timeout
    }
}
