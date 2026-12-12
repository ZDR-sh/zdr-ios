import CryptoKit
import Foundation
import os
import Testing
@testable import ZDRCrypto

@Suite("Build 17 ZDRCrypto Audit Fixes")
struct Build17CryptoAuditFixesTests {

    private final class RecordingOrderKeychain: KeychainStorage, @unchecked Sendable {
        private struct State {
            var store: [String: Data] = [:]
            var deleteOrder: [String] = []
            var failDeleteAccount: String?
        }

        private let state = OSAllocatedUnfairLock<State>(initialState: State())

        var deleteOrder: [String] {
            state.withLock { $0.deleteOrder }
        }

        func setFailDeleteAccount(_ account: String?) {
            state.withLock { $0.failDeleteAccount = account }
        }

        func save(_ data: Data, service: String, account: String) throws {
            state.withLock { $0.store["\(service)::\(account)"] = data }
        }

        func load(service: String, account: String) throws -> Data? {
            state.withLock { $0.store["\(service)::\(account)"] }
        }

        func delete(service: String, account: String) throws {
            try state.withLock { s in
                s.deleteOrder.append(account)
                if s.failDeleteAccount == account {
                    throw ZDRCryptoError.keychainFailure(status: -25308)
                }
                s.store.removeValue(forKey: "\(service)::\(account)")
            }
        }

        func deleteAll(service: String) throws {
            state.withLock { s in
                let prefix = "\(service)::"
                s.store = s.store.filter { !$0.key.hasPrefix(prefix) }
            }
        }

        func listAccounts(service: String) throws -> [String] {
            state.withLock { s in
                let prefix = "\(service)::"
                return s.store.keys
                    .filter { $0.hasPrefix(prefix) }
                    .map { String($0.dropFirst(prefix.count)) }
                    .sorted()
            }
        }
    }

    @Test("EphemeralLocalVault recreates directory after external deletion, zeroizes RAM on mode switch, orders tier delete before blob, and guards unreadable v1 cleanup")
    func vaultHardeningFixes() async throws {
        let keychain = RecordingOrderKeychain()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-b17-crypto-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. setMode(.encryptedOnDevice) from .ephemeralInMemory zeroizes/clears memoryRecords
        let vault = EphemeralLocalVault(
            mode: .ephemeralInMemory,
            keychain: keychain,
            vaultDirectoryURL: tempDir,
            allowSecureEnclave: false
        )
        try await vault.save(id: "ram-only", plaintext: Data("ephemeral-secret".utf8))
        #expect(try await vault.load(id: "ram-only") == Data("ephemeral-secret".utf8))

        try await vault.setMode(.encryptedOnDevice)
        // Switching back to ephemeral must see ZERO stale RAM records from before the mode switch.
        try await vault.setMode(.ephemeralInMemory)
        #expect(try await vault.load(id: "ram-only") == nil)
        #expect(try await vault.listIDs().isEmpty)

        // 2. ensureProtectedDirectory verifies directory existence before short-circuiting
        try await vault.setMode(.encryptedOnDevice)
        try await vault.save(id: "rec-1", plaintext: Data("first".utf8))
        #expect(FileManager.default.fileExists(atPath: tempDir.path))
        // Simulate external Burn removing directory behind vault's back
        try FileManager.default.removeItem(at: tempDir)
        #expect(!FileManager.default.fileExists(atPath: tempDir.path))
        // Subsequent save MUST recreate directory cleanly instead of throwing ENOENT!
        try await vault.save(id: "rec-2", plaintext: Data("after-external-burn".utf8))
        #expect(try await vault.load(id: "rec-2") == Data("after-external-burn".utf8))

        // 3. burnAll deletes mlkem768Tier BEFORE mlkem768SecureEnclaveBlob & mlkem768SoftwareIC
        //    so a partial failure on blob deletion never leaves a dangling tier marker!
        keychain.setFailDeleteAccount(ZDRVaultKeychainAccount.mlkem768SecureEnclaveBlob)
        await #expect(throws: ZDRCryptoError.self) {
            try await vault.burnAll()
        }
        let order = keychain.deleteOrder
        let tierIdx = try #require(order.firstIndex(of: ZDRVaultKeychainAccount.mlkem768Tier))
        let seBlobIdx = try #require(order.firstIndex(of: ZDRVaultKeychainAccount.mlkem768SecureEnclaveBlob))
        #expect(tierIdx < seBlobIdx)
        // Tier marker was already deleted before the failing blob delete -> vault is NOT bricked!
        #expect(try keychain.load(service: ZDRKeychainService.localVault, account: ZDRVaultKeychainAccount.mlkem768Tier) == nil)

        // Clean full burn succeeds once keychain recovers
        keychain.setFailDeleteAccount(nil)
        try await vault.burnAll()
        try await vault.save(id: "rec-fresh", plaintext: Data("reprovisioned".utf8))
        #expect(try await vault.load(id: "rec-fresh") == Data("reprovisioned".utf8))

        // 4. cleanupLegacyKeyIfMigrationComplete treats unreadable .zdrbox files conservatively
        //    so legacyV1MasterKey is NEVER deleted prematurely!
        let legacyKey = try zdrRandomBytes(count: 32)
        try keychain.save(
            legacyKey,
            service: ZDRKeychainService.localVault,
            account: ZDRVaultKeychainAccount.legacyV1MasterKey
        )
        let v1ID = "legacy-rec"
        let v1Plaintext = Data("legacy v1 secret".utf8)
        let v1Sealed = try ChaChaPoly.seal(
            v1Plaintext,
            using: SymmetricKey(data: legacyKey),
            authenticating: Data("zdr-vault-v1\0\(v1ID)".utf8)
        )
        var v1Bytes = Data("ZDV1".utf8)
        v1Bytes.append(v1Sealed.combined)
        let v1URL = await vault.recordURLForTesting(id: v1ID)
        try v1Bytes.write(to: v1URL)

        // Create a subdirectory named `unreadable.zdrbox` so FileHandle(forReadingFrom:) fails transiently.
        let unreadableURL = tempDir.appendingPathComponent("unreadable.zdrbox", isDirectory: true)
        try FileManager.default.createDirectory(at: unreadableURL, withIntermediateDirectories: true)

        let migrated = try await vault.load(id: v1ID)
        #expect(migrated == v1Plaintext)
        // Legacy key MUST still exist because `unreadable.zdrbox` could not be verified as ZDV2!
        let remainingLegacyKey = try keychain.load(
            service: ZDRKeychainService.localVault,
            account: ZDRVaultKeychainAccount.legacyV1MasterKey
        )
        #expect(remainingLegacyKey != nil)

        // Removing the unreadable entry and migrating another v1 file cleans up legacy key cleanly.
        try FileManager.default.removeItem(at: unreadableURL)
        let v1ID2 = "legacy-rec-2"
        let v1Sealed2 = try ChaChaPoly.seal(
            v1Plaintext,
            using: SymmetricKey(data: legacyKey),
            authenticating: Data("zdr-vault-v1\0\(v1ID2)".utf8)
        )
        var v1Bytes2 = Data("ZDV1".utf8)
        v1Bytes2.append(v1Sealed2.combined)
        try v1Bytes2.write(to: await vault.recordURLForTesting(id: v1ID2))
        #expect(try await vault.load(id: v1ID2) == v1Plaintext)
        let cleanedLegacyKey = try keychain.load(
            service: ZDRKeychainService.localVault,
            account: ZDRVaultKeychainAccount.legacyV1MasterKey
        )
        #expect(cleanedLegacyKey == nil)
    }

    @Test("XWingClientHandshake.complete and XWingServerHandshake.accept work cleanly after epoch0 raw key zeroization")
    func handshakeSuccessZeroizationRoundTrip() async throws {
        let keychain = InMemoryKeychainStorage()
        let identityStore = DeviceIdentityStore(keychain: keychain, allowSecureEnclave: false)
        let deviceIdentity = try await identityStore.loadOrCreateIdentity()

        let harnessIDRaw = try zdrRandomBytes(count: 16)
        let harnessSigKey = try MLDSA65.PrivateKey()
        let harnessStaticKem = try XWingKeypair()
        let pairPSK = try zdrRandomBytes(count: 32)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        let record = PairedHarnessRecord(
            harnessIDRaw: harnessIDRaw,
            displayName: "test-mac",
            harnessSigPK: harnessSigKey.publicKey.rawRepresentation,
            harnessStaticKemPK: harnessStaticKem.publicKeyRaw,
            pairPSK: pairPSK,
            lanHint: "127.0.0.1:4242",
            relayAccountBound: false,
            pairedAtMs: nowMs
        )

        var (clientHello, clientHandshake) = try XWingClientHandshake.start(
            identity: deviceIdentity,
            pairedHarness: record,
            nowMs: nowMs
        )
        var (serverHello, serverPending) = try XWingServerHandshake.accept(
            clientHello: clientHello,
            harnessIDRaw: harnessIDRaw,
            harnessSigKey: harnessSigKey,
            harnessStaticKemKey: harnessStaticKem,
            pairedDeviceSigPK: try MLDSA65.PublicKey(rawRepresentation: deviceIdentity.publicKeyRaw),
            pairPSK: pairPSK,
            nowMs: nowMs
        )
        var (clientSession, finishedFrame) = try clientHandshake.complete(serverHello: serverHello)
        var serverSession = try serverPending.verifyClientFinished(finishedFrame)

        let c2s = try clientSession.seal(frameType: .commandEnvelope, plaintext: Data("ping-pqc".utf8))
        let (_, openedC2S) = try serverSession.open(c2s)
        #expect(openedC2S == Data("ping-pqc".utf8))

        let s2c = try serverSession.seal(frameType: .serverEvent, plaintext: Data("pong-pqc".utf8))
        let (_, openedS2C) = try clientSession.open(s2c)
        #expect(openedS2C == Data("pong-pqc".utf8))

        clientSession.zeroizeKeys()
        serverSession.zeroizeKeys()
    }
}
