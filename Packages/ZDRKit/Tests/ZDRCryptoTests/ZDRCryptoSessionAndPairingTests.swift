import CryptoKit
import Foundation
import Testing
@testable import ZDRCrypto

@Suite("ZDRCrypto Identity, Pairing, Session Handshake, Replay & Rekey")
struct ZDRCryptoSessionAndPairingTests {

    // MARK: - Device Identity & Anti-Downgrade

    @Test("DeviceIdentityStore provisions persistent ML-DSA-65 identity and blocks downgrade")
    func deviceIdentityLifecycleAndAntiDowngrade() async throws {
        let keychain = InMemoryKeychainStorage()
        let store = DeviceIdentityStore(keychain: keychain, allowSecureEnclave: false)

        let id1 = try await store.loadOrCreateIdentity()
        #expect(id1.tier == .keychainSoftware)
        #expect(id1.deviceID.hasPrefix("ios-"))
        #expect(id1.deviceID.count == 36)
        #expect(id1.publicKeyRaw.count == ZDRRemoteConstants.mldsa65PublicKeyLength)

        // Reloading via a fresh store instance yields the exact same keypair.
        let store2 = DeviceIdentityStore(keychain: keychain, allowSecureEnclave: false)
        let id2 = try await store2.loadOrCreateIdentity()
        #expect(id2.deviceID == id1.deviceID)
        #expect(id2.publicKeyRaw == id1.publicKeyRaw)

        let msg = Data("test-signing-payload".utf8)
        let ctx = Data("zdr-test-ctx".utf8)
        let sig = try id2.sign(msg, context: ctx)
        #expect(sig.count == ZDRRemoteConstants.mldsa65SignatureLength)
        #expect(id1.publicKey.isValidSignature(sig, for: msg, context: ctx))
        #expect(!id1.publicKey.isValidSignature(sig, for: msg, context: Data("wrong".utf8)))

        // Anti-downgrade check: if tier is recorded as secure-enclave, MUST fail closed (never downgrade to software).
        let downgradedKeychain = InMemoryKeychainStorage()
        try downgradedKeychain.save(
            Data(DeviceIdentityTier.secureEnclave.rawValue.utf8),
            service: ZDRKeychainService.identity,
            account: "device-mldsa65-tier"
        )
        let strictStore = DeviceIdentityStore(keychain: downgradedKeychain, allowSecureEnclave: false)
        await #expect(throws: ZDRCryptoError.hardwareKeyUnavailable) {
            _ = try await strictStore.loadOrCreateIdentity()
        }

        // Reset creates a brand-new identity.
        try await store2.resetIdentity()
        let id3 = try await store2.loadOrCreateIdentity()
        #expect(id3.deviceID != id1.deviceID)
    }

    // MARK: - Pairing QR Parser Security

    @Test("PairingQRParser accepts valid LAN/Tailscale/Bonjour/IPv6-ULA/Relay QR codes and blocks SSRF/expiry")
    func pairingQRParserValidation() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let exp = Int64(now.timeIntervalSince1970) + 120
        let hid = Data(repeating: 0x1A, count: 16)
        let fp = Data(repeating: 0x2B, count: 32)
        let pt = Data(repeating: 0x3C, count: 32)
        let relay = Data(repeating: 0x4D, count: 16)

        // Valid LAN + Relay + Name
        let uriLAN = try PairingQRParser.buildURI(
            harnessIDRaw: hid,
            fingerprint: fp,
            pairingToken: pt,
            expiresAtUnixSeconds: exp,
            lanEndpoint: "192.168.1.42:4195",
            relayRoomID: relay,
            displayName: "MacBook Pro"
        )
        #expect(uriLAN.utf8.count < 260)
        let parsed = try PairingQRParser.parse(uriLAN, now: now)
        #expect(parsed.harnessIDRaw == hid)
        #expect(parsed.fingerprint == fp)
        #expect(parsed.pairingToken == pt)
        #expect(parsed.lanEndpoint == "192.168.1.42:4195")
        #expect(parsed.relayRoomID == relay)
        #expect(parsed.displayName == "MacBook Pro")

        // Rust url::form_urlencoded emits '+' for spaces in query values (name=MacBook+Pro)
        let rustEncodedURI = uriLAN.replacingOccurrences(of: "name=MacBook%20Pro", with: "name=MacBook+Pro")
        let parsedRustForm = try PairingQRParser.parse(rustEncodedURI, now: now)
        #expect(parsedRustForm.displayName == "MacBook Pro")

        // Valid Tailscale (100.64.0.0/10), Bonjour .local, IPv6 ULA, and link-local with zone ID
        for validLAN in ["100.100.12.34:4195", "10.0.4.9:9443", "172.16.8.1:4195", "my-mac.local:4195", "[fd00::42]:4195", "[fe80::1%en0]:4195"] {
            let u = try PairingQRParser.buildURI(
                harnessIDRaw: hid,
                fingerprint: fp,
                pairingToken: pt,
                expiresAtUnixSeconds: exp,
                lanEndpoint: validLAN
            )
            let p = try PairingQRParser.parse(u, now: now)
            #expect(p.lanEndpoint == validLAN)
        }

        // Reject public IPs, IPv4-mapped IPv6 bypasses, invalid zone IDs, non-digit ports, public hostnames, privileged ports, and loopback when allowLoopback == false
        for blockedLAN in ["8.8.8.8:4195", "1.1.1.1:4195", "[::ffff:8.8.8.8]:4195", "[2001:4860:4860::8888]:4195", "[fc00::1%en0]:4195", "[fe80::1%]:4195", "192.168.1.42:+4195", "evil.example.com:4195", "192.168.1.42:80", "127.0.0.1:4195"] {
            let u = try PairingQRParser.buildURI(
                harnessIDRaw: hid,
                fingerprint: fp,
                pairingToken: pt,
                expiresAtUnixSeconds: exp,
                lanEndpoint: blockedLAN
            )
            #expect(throws: ZDRCryptoError.disallowedLocalAddress) {
                _ = try PairingQRParser.parse(u, now: now, allowLoopback: false)
            }
        }

        // Loopback allowed ONLY when explicitly opted in for Simulator debug
        let uLoop = try PairingQRParser.buildURI(
            harnessIDRaw: hid,
            fingerprint: fp,
            pairingToken: pt,
            expiresAtUnixSeconds: exp,
            lanEndpoint: "127.0.0.1:4195"
        )
        #expect(try PairingQRParser.parse(uLoop, now: now, allowLoopback: true).lanEndpoint == "127.0.0.1:4195")

        // Expired token MUST fail closed
        let uExpired = try PairingQRParser.buildURI(
            harnessIDRaw: hid,
            fingerprint: fp,
            pairingToken: pt,
            expiresAtUnixSeconds: Int64(now.timeIntervalSince1970) - 30,
            lanEndpoint: "192.168.1.42:4195"
        )
        #expect(throws: ZDRCryptoError.pairingExpired) {
            _ = try PairingQRParser.parse(uExpired, now: now)
        }

        // Unknown query parameter MUST fail closed
        #expect(throws: ZDRCryptoError.invalidPairingQR) {
            _ = try PairingQRParser.parse(uriLAN + "&relay_url=wss://evil.example", now: now)
        }

        // Oversized URI (> 512 bytes) MUST fail closed
        #expect(throws: ZDRCryptoError.invalidPairingQR) {
            _ = try PairingQRParser.parse(uriLAN + String(repeating: "a", count: 400), now: now)
        }

        // Bidi override inside URI MUST fail closed
        #expect(throws: ZDRCryptoError.invalidPairingQR) {
            _ = try PairingQRParser.parse(uriLAN + "\u{202E}", now: now)
        }

        // Neither lan nor relay MUST fail closed
        let uNoEndpoint = try PairingQRParser.buildURI(
            harnessIDRaw: hid,
            fingerprint: fp,
            pairingToken: pt,
            expiresAtUnixSeconds: exp
        )
        #expect(throws: ZDRCryptoError.invalidPairingQR) {
            _ = try PairingQRParser.parse(uNoEndpoint, now: now)
        }
    }

    // MARK: - Full E2E Pairing -> 1-RTT Handshake -> AEAD -> Replay -> Reflection -> Rekey -> Revoke

    @Test("End-to-end pairing, 1-RTT PQC handshake, AEAD framing, replay defense, PQC rekey, and revocation")
    func endToEndRemoteProtocolLifecycle() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)

        // Provision iOS identity & Harness long-term identity
        let keychain = InMemoryKeychainStorage()
        let identityStore = DeviceIdentityStore(keychain: keychain, allowSecureEnclave: false)
        let iosIdentity = try await identityStore.loadOrCreateIdentity()

        let harnessIDRaw = try zdrRandomBytes(count: 16)
        let harnessSigKey = try MLDSA65.PrivateKey()
        let harnessStaticKem = try XWingKeypair()
        let pairingToken = try zdrRandomBytes(count: 32)
        let qrExpires = now.addingTimeInterval(120)

        let fp = PairingCrypto.computeFingerprint(
            harnessSigPK: harnessSigKey.publicKey.rawRepresentation,
            harnessStaticKemPK: harnessStaticKem.publicKeyRaw
        )
        let qrURI = try PairingQRParser.buildURI(
            harnessIDRaw: harnessIDRaw,
            fingerprint: fp,
            pairingToken: pairingToken,
            expiresAtUnixSeconds: Int64(qrExpires.timeIntervalSince1970),
            lanEndpoint: "192.168.1.55:4195",
            displayName: "Workstation"
        )
        let qr = try PairingQRParser.parse(qrURI, now: now)

        // --- STEP 1: Full Pairing Ceremony ---
        let (pairInit, clientPairSessionInit) = try PairingClientSession.start(
            qr: qr,
            identity: iosIdentity,
            deviceName: "iPhone",
            now: now
        )
        var clientPairSession = clientPairSessionInit

        let (pairResponse, harnessSAS, harnessPairSessionInit) = try PairingHarnessSession.respond(
            pairInit: pairInit,
            harnessIDRaw: harnessIDRaw,
            harnessSigKey: harnessSigKey,
            harnessStaticKemPK: harnessStaticKem.publicKeyRaw,
            expectedPairingToken: pairingToken,
            expiresAt: qrExpires,
            now: now
        )
        var harnessPairSession = harnessPairSessionInit

        // Fingerprint tampering check (MITM replacing harness key fails immediately!)
        var tamperedClientSession = clientPairSessionInit
        let evilKey = try MLDSA65.PrivateKey()
        let tamperedResp = PairResponseMessage(
            type: pairResponse.type,
            version: pairResponse.version,
            harnessSigPK: ZDRBase64URL.encode(evilKey.publicKey.rawRepresentation),
            harnessStaticKemPK: pairResponse.harnessStaticKemPK,
            ctPair: pairResponse.ctPair,
            serverPairNonce: pairResponse.serverPairNonce,
            harnessSig: pairResponse.harnessSig,
            pairMacS: pairResponse.pairMacS
        )

        // Verify exact Rust serde wire field names on PairInit, PairResponse, and RevokePairing
        let pairInitJSON = try String(decoding: JSONEncoder().encode(pairInit), as: UTF8.self)
        #expect(pairInitJSON.contains("\"version\":\"zdr-remote\\/v1\"") || pairInitJSON.contains("\"version\":\"zdr-remote/v1\""))
        #expect(pairInitJSON.contains("\"client_eph_pk\":"))
        #expect(!pairInitJSON.contains("\"client_eph_kem_pk\":"))

        let pairRespJSON = try String(decoding: JSONEncoder().encode(pairResponse), as: UTF8.self)
        #expect(pairRespJSON.contains("\"version\":"))
        #expect(throws: ZDRCryptoError.fingerprintMismatch) {
            _ = try tamperedClientSession.processResponse(tamperedResp, now: now)
        }

        // Legitimate response yields identical 6-digit SAS on both sides
        let (clientSAS, formattedSAS) = try clientPairSession.processResponse(pairResponse, now: now)
        #expect(clientSAS == harnessSAS)
        #expect(clientSAS.count == 6)
        #expect(formattedSAS.count == 7)

        let pairConfirm = try clientPairSession.buildUserConfirmedMessage(identity: iosIdentity)
        let (pairComplete, pairedClientOnHarness) = try harnessPairSession.acceptConfirm(pairConfirm, now: now)
        let pairedRecordOnIOS = try clientPairSession.finalize(complete: pairComplete, nowMs: nowMs)

        // Verify exact PSK agreement and Keychain persistence
        #expect(ZDRConstantTime.equals(pairedRecordOnIOS.pairPSK, pairedClientOnHarness.pairPSK))
        #expect(pairedRecordOnIOS.displayName == "Workstation")

        let harnessStore = PairedHarnessStore(keychain: keychain)
        try await harnessStore.save(pairedRecordOnIOS)
        let reloadedRecord = try #require(try await harnessStore.load(harnessID: pairedRecordOnIOS.harnessID))
        #expect(reloadedRecord == pairedRecordOnIOS)

        // --- STEP 2: 1-RTT Mutually Authenticated PQC Session Handshake ---
        let (clientHello, clientHSInit) = try XWingClientHandshake.start(
            identity: iosIdentity,
            pairedHarness: reloadedRecord,
            nowMs: nowMs
        )
        var clientHS = clientHSInit

        // Clock skew > 120s fails closed before lattice work
        #expect(throws: ZDRCryptoError.handshakeClockSkew) {
            _ = try XWingServerHandshake.accept(
                clientHello: clientHello,
                harnessIDRaw: harnessIDRaw,
                harnessSigKey: harnessSigKey,
                harnessStaticKemKey: harnessStaticKem,
                pairedDeviceSigPK: iosIdentity.publicKey,
                pairPSK: pairedClientOnHarness.pairPSK,
                nowMs: nowMs + 180_000,
                now: now
            )
        }

        // Wrong pairPSK fails closed on early HMAC check
        #expect(throws: ZDRCryptoError.authenticationFailed) {
            _ = try XWingServerHandshake.accept(
                clientHello: clientHello,
                harnessIDRaw: harnessIDRaw,
                harnessSigKey: harnessSigKey,
                harnessStaticKemKey: harnessStaticKem,
                pairedDeviceSigPK: iosIdentity.publicKey,
                pairPSK: Data(repeating: 0x99, count: 32),
                nowMs: nowMs,
                now: now
            )
        }

        let (serverHello, serverPendingInit) = try XWingServerHandshake.accept(
            clientHello: clientHello,
            harnessIDRaw: harnessIDRaw,
            harnessSigKey: harnessSigKey,
            harnessStaticKemKey: harnessStaticKem,
            pairedDeviceSigPK: iosIdentity.publicKey,
            pairPSK: pairedClientOnHarness.pairPSK,
            nowMs: nowMs,
            now: now
        )
        var serverPending = serverPendingInit

        let (clientSessionInit, clientFinishedFrame) = try clientHS.complete(serverHello: serverHello, now: now)
        var clientSession = clientSessionInit
        var harnessSession = try serverPending.verifyClientFinished(clientFinishedFrame, now: now)

        // --- STEP 3: Bidirectional Encrypted Application Frames ---
        let cmdPayload = Data("{\"request_id\":\"req-1\",\"command\":{\"kind\":\"ping\"}}".utf8)
        let c2hFrame1 = try clientSession.seal(frameType: .commandEnvelope, plaintext: cmdPayload, now: now)
        let openedOnHarness = try harnessSession.open(c2hFrame1, now: now)
        #expect(openedOnHarness.header.frameType == .commandEnvelope)
        #expect(openedOnHarness.header.sequence == 1) // seq 0 was ClientFinished
        #expect(openedOnHarness.plaintext == cmdPayload)

        let evPayload = Data("{\"event\":{\"kind\":\"ready\",\"server_version\":\"0.1.0\",\"pqc_suite\":\"X25519MLKEM768\",\"zdr_enforced\":true}}".utf8)
        let h2cFrame0 = try harnessSession.seal(frameType: .serverEvent, plaintext: evPayload, now: now)
        let openedOnClient = try clientSession.open(h2cFrame0, now: now)
        #expect(openedOnClient.header.frameType == .serverEvent)
        #expect(openedOnClient.header.sequence == 0)
        #expect(openedOnClient.plaintext == evPayload)

        // --- STEP 4: Replay, Direction Reflection & Forged High-Seq DoS Defense ---
        // Replaying c2hFrame1 MUST fail with .replayDetected
        #expect(throws: ZDRCryptoError.replayDetected) {
            _ = try harnessSession.open(c2hFrame1, now: now)
        }

        // Direction reflection: feeding client's own outbound frame back to client MUST fail
        #expect(throws: ZDRCryptoError.unexpectedFrameDirection) {
            _ = try clientSession.open(c2hFrame1, now: now)
        }

        // CRITICAL POST-AUTH REPLAY INVARIANT:
        // Forging an invalid frame with seq = UInt64.max MUST fail authentication AND NOT advance the replay window!
        let forgedHeader = ZDRFrameHeader(
            direction: .clientToHarness,
            frameType: .commandEnvelope,
            epoch: 0,
            sequence: UInt64.max
        ).encode()
        let forgedFrame = forgedHeader + Data(repeating: 0xEE, count: 32)
        #expect(throws: ZDRCryptoError.authenticationFailed) {
            _ = try harnessSession.open(forgedFrame, now: now)
        }
        // Legitimate next frame (seq = 2) MUST STILL succeed after forged seq=UInt64.max probe!
        let c2hFrame2 = try clientSession.seal(frameType: .commandEnvelope, plaintext: cmdPayload, now: now)
        let openedAfterAttack = try harnessSession.open(c2hFrame2, now: now)
        #expect(openedAfterAttack.header.sequence == 2)

        // Oversized plaintext (> 512 KiB) MUST fail closed
        let tooBig = Data(count: ZDRRemoteConstants.maxPlaintextBytes + 1)
        #expect(throws: ZDRCryptoError.frameTooLarge) {
            _ = try clientSession.seal(frameType: .commandEnvelope, plaintext: tooBig, now: now)
        }

        // --- STEP 5: In-Session Post-Compromise PQC Key Rotation (Epoch 0 -> Epoch 1) + 5s Drain ---
        // Prepare an in-flight epoch-0 frame from client BEFORE rekey finishes
        let inFlightEpoch0 = try clientSession.seal(frameType: .keepalivePing, plaintext: Data("ping0".utf8), now: now)

        let rekeyReqFrame = try clientSession.initiateRekey(now: now)
        let rekeyReqOpened = try harnessSession.open(rekeyReqFrame, now: now)
        #expect(rekeyReqOpened.header.frameType == .rekeyRequest)

        let rekeyRespFrame = try harnessSession.handleRekeyRequest(rekeyReqOpened.plaintext, now: now)
        #expect(harnessSession.currentEpoch == 1)

        let rekeyRespOpened = try clientSession.open(rekeyRespFrame, now: now)
        #expect(rekeyRespOpened.header.frameType == .rekeyResponse)
        try clientSession.handleRekeyResponse(rekeyRespOpened.plaintext, now: now)
        #expect(clientSession.currentEpoch == 1)
        #expect(clientSession.sendSequence == 0)

        // In-flight epoch-0 frame still opens within the 5-second drain grace period!
        let drained = try harnessSession.open(inFlightEpoch0, now: now.addingTimeInterval(2.0))
        #expect(drained.header.epoch == 0)
        #expect(drained.plaintext == Data("ping0".utf8))

        // Epoch-1 traffic encrypts/decrypts cleanly with brand-new X-Wing keys
        let epoch1Frame = try clientSession.seal(frameType: .commandEnvelope, plaintext: Data("epoch1".utf8), now: now.addingTimeInterval(2.0))
        let epoch1Opened = try harnessSession.open(epoch1Frame, now: now.addingTimeInterval(2.0))
        #expect(epoch1Opened.header.epoch == 1)
        #expect(epoch1Opened.header.sequence == 0)
        #expect(epoch1Opened.plaintext == Data("epoch1".utf8))

        // After 5s drain window expires, old epoch-0 frames are rejected with .invalidEpoch
        #expect(throws: ZDRCryptoError.invalidEpoch) {
            _ = try harnessSession.open(inFlightEpoch0, now: now.addingTimeInterval(6.0))
        }

        // Soft rekey indicator at 30m, hard cutoff at 60m
        #expect(clientSession.needsRekey(now: now.addingTimeInterval(31 * 60)))
        #expect(throws: ZDRCryptoError.sessionRekeyRequired) {
            _ = try clientSession.seal(frameType: .keepalivePing, plaintext: Data(), now: now.addingTimeInterval(61 * 60))
        }

        // --- STEP 6: ML-DSA-65 Signed One-Tap Revocation ---
        let revoke = try RevokePairingMessage.createSigned(
            harnessID: reloadedRecord.harnessID,
            identity: iosIdentity,
            nowMs: nowMs + 5_000
        )
        let revokeJSON = try String(decoding: JSONEncoder().encode(revoke), as: UTF8.self)
        #expect(revokeJSON.contains("\"sig\":"))
        #expect(!revokeJSON.contains("\"signature\":"))
        #expect(revoke.verify(using: iosIdentity.publicKey))
        #expect(!revoke.verify(using: harnessSigKey.publicKey))

        clientSession.zeroizeKeys()
        harnessSession.zeroizeKeys()
        try await harnessStore.delete(harnessID: reloadedRecord.harnessID)
        #expect(try await harnessStore.listAll().isEmpty)
    }

    @Test("ReplayWindow handles out-of-order frames within 64-slot window and rejects stale/duplicates")
    func replayWindowBehavior() {
        var win = ReplayWindow(strictMonotonic: false)
        #expect(win.canAccept(0))
        win.markAccepted(0)
        #expect(!win.canAccept(0))

        #expect(win.canAccept(10))
        win.markAccepted(10)
        #expect(win.canAccept(5))
        win.markAccepted(5)
        #expect(!win.canAccept(5))

        // Advance past 64 slots
        win.markAccepted(100)
        #expect(!win.canAccept(36)) // 100 - 36 = 64 -> too old
        #expect(win.canAccept(37))  // 100 - 37 = 63 -> still inside window
    }

    @Test("XWingSession blocks UInt32.max epoch wraparound on rekey request")
    func rekeyBlocksEpochWraparound() throws {
        let maxEpochKeys = EpochKeyMaterial(
            epoch: UInt32.max,
            keyC2S: Data(repeating: 0x11, count: 32),
            ivC2S: Data(repeating: 0x22, count: 12),
            keyS2C: Data(repeating: 0x33, count: 32),
            ivS2C: Data(repeating: 0x44, count: 12),
            rekeySecret: Data(repeating: 0x55, count: 32),
            confirmKey: nil
        )
        var session = XWingSession(role: .harness, epochKeys: maxEpochKeys)
        let eph = try XWingKeypair()
        var wrapPayload = Data([0, 0, 0, 0]) // wrapped target epoch 0
        wrapPayload.append(eph.publicKeyRaw)
        #expect(throws: ZDRCryptoError.invalidEpoch) {
            _ = try session.handleRekeyRequest(wrapPayload)
        }
    }

    @Test("PairedHarnessRecord precomputes fingerprintShort8 across direct init and Codable round-trip without JSON serialization")
    func pairedHarnessRecordFingerprintShort8RoundTrip() throws {
        let harnessIDRaw = try zdrRandomBytes(count: 16)
        let sigKey = try MLDSA65.PrivateKey()
        let staticKem = try XWingKeypair()
        let psk = try zdrRandomBytes(count: 32)
        let sigPK = sigKey.publicKey.rawRepresentation
        let kemPK = staticKem.publicKeyRaw

        let expectedHex = ZDRHex.encode(
            PairingCrypto.computeFingerprint(
                harnessSigPK: sigPK,
                harnessStaticKemPK: kemPK
            )
        )
        let expectedShort8 = String(expectedHex.prefix(8))

        let record = PairedHarnessRecord(
            harnessIDRaw: harnessIDRaw,
            displayName: "Studio Mac",
            harnessSigPK: sigPK,
            harnessStaticKemPK: kemPK,
            pairPSK: psk,
            lanHint: "192.168.1.42:4195",
            relayAccountBound: true,
            pairedAtMs: 1_800_000_000_000
        )

        #expect(record.fingerprintHex == expectedHex)
        #expect(record.fingerprintHex.count == 64)
        #expect(record.fingerprintShort8 == expectedShort8)
        #expect(record.fingerprintShort8.count == 8)

        // Encode to JSON and confirm derived fingerprint properties are NOT serialized into JSON.
        let encoded = try JSONEncoder().encode(record)
        let jsonObject = try #require(
            try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        #expect(jsonObject["fingerprintShort8"] == nil)
        #expect(jsonObject["fingerprintHex"] == nil)
        #expect(jsonObject["harnessID"] as? String == record.harnessID)

        // Codable round-trip preserves equality, Hashable semantics, and derived fingerprintShort8.
        let decoded = try JSONDecoder().decode(PairedHarnessRecord.self, from: encoded)
        #expect(decoded == record)
        #expect(decoded.fingerprintHex == expectedHex)
        #expect(decoded.fingerprintShort8 == expectedShort8)
        let uniqueSet: Set<PairedHarnessRecord> = [record, decoded]
        #expect(uniqueSet.count == 1)

        // Backwards-compatible decoding of legacy Build 12 JSON (with omitted optional lanHint and no fingerprint fields).
        let legacyJSON: [String: Any] = [
            "harnessID": record.harnessID,
            "harnessIDRaw": harnessIDRaw.base64EncodedString(),
            "displayName": "Legacy Mac",
            "harnessSigPK": sigPK.base64EncodedString(),
            "harnessStaticKemPK": kemPK.base64EncodedString(),
            "pairPSK": psk.base64EncodedString(),
            "relayAccountBound": false,
            "pairedAtMs": 1_799_000_000_000
        ]
        let legacyData = try JSONSerialization.data(withJSONObject: legacyJSON)
        let legacyDecoded = try JSONDecoder().decode(PairedHarnessRecord.self, from: legacyData)
        #expect(legacyDecoded.lanHint == nil)
        #expect(legacyDecoded.displayName == "Legacy Mac")
        #expect(legacyDecoded.fingerprintHex == expectedHex)
        #expect(legacyDecoded.fingerprintShort8 == expectedShort8)
    }
}
