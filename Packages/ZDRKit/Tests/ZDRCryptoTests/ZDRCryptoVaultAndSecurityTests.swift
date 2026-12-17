import CryptoKit
import Foundation
import Testing
@testable import ZDRCrypto

@Suite("ZDRCrypto Vault, Approval Security, Secret Scanner & Compliance Gates")
struct ZDRCryptoVaultAndSecurityTests {

    @Test("EphemeralLocalVault defaults to encryptedOnDevice, honors RAM-only mode, excludes from backup, and burns cleanly")
    func ephemeralAndEncryptedLocalVault() async throws {
        let keychain = InMemoryKeychainStorage()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-vault-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Default storage mode is encrypted on-device
        let defaultVault = EphemeralLocalVault(keychain: keychain, vaultDirectoryURL: tempDir)
        #expect(await defaultVault.mode == .encryptedOnDevice)

        let vault = EphemeralLocalVault(
            mode: .ephemeralInMemory,
            keychain: keychain,
            vaultDirectoryURL: tempDir
        )

        // Explicit ephemeral mode NEVER creates disk directory
        let secretPayload = Data("Zero-data-retention secret transcript".utf8)
        try await vault.save(id: "thread-1", plaintext: secretPayload)
        #expect(try await vault.load(id: "thread-1") == secretPayload)
        #expect(!FileManager.default.fileExists(atPath: tempDir.path))

        // Invalid path traversal IDs MUST fail closed
        await #expect(throws: ZDRCryptoError.invalidVaultIdentifier) {
            try await vault.save(id: "../escape", plaintext: secretPayload)
        }

        // Encrypted on-device vault (Vault Format v2 "ZDV2")
        try await vault.setMode(.encryptedOnDevice)
        try await vault.save(id: "thread-2", plaintext: secretPayload)
        #expect(await vault.isDirectoryExcludedFromBackup())

        let fileURL = await vault.recordURLForTesting(id: "thread-2")
        let onDiskBytes = try Data(contentsOf: fileURL)
        #expect(onDiskBytes.starts(with: Data("ZDV2".utf8)))
        #expect(onDiskBytes != secretPayload)
        #expect(!String(decoding: onDiskBytes, as: UTF8.self).contains("Zero-data-retention"))

        #expect(try await vault.load(id: "thread-2") == secretPayload)
        #expect(try await vault.listIDs() == ["thread-2"])

        // Tampering ciphertext MUST fail AEAD authentication
        var tampered = onDiskBytes
        tampered[tampered.count - 1] ^= 0xFF
        try tampered.write(to: fileURL)
        await #expect(throws: ZDRCryptoError.authenticationFailed) {
            _ = try await vault.load(id: "thread-2")
        }

        // Burn destroys Keychain ML-KEM-768 keys FIRST and removes directory
        try await vault.burnAll()
        #expect(!FileManager.default.fileExists(atPath: tempDir.path))
        #expect(try keychain.listAccounts(service: ZDRKeychainService.localVault).isEmpty)
        #expect(try await vault.load(id: "thread-1") == nil)
        #expect(try await vault.load(id: "thread-2") == nil)
    }

    @Test("Vault v2 ML-KEM-768 uses fresh per-record encapsulation so identical plaintexts produce distinct ciphertexts")
    func vaultV2MLKEM768PerRecordEncapsulation() async throws {
        let keychain = InMemoryKeychainStorage()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-vault-v2-encap-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vault = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: keychain,
            vaultDirectoryURL: tempDir
        )

        let payload = Data("Identical confidential message payload".utf8)
        try await vault.save(id: "session-a", plaintext: payload)
        let urlA = await vault.recordURLForTesting(id: "session-a")
        let firstBytes = try Data(contentsOf: urlA)

        // Save identical plaintext a second time under the exact same ID
        try await vault.save(id: "session-a", plaintext: payload)
        let secondBytes = try Data(contentsOf: urlA)

        // Wire format: "ZDV2" (4B) || u16_be(1088) (2B) || encap (1088B) || nonce (12B) || CT || tag (16B)
        let expectedLen = 4 + 2 + 1_088 + 12 + payload.count + 16
        #expect(firstBytes.count == expectedLen)
        #expect(secondBytes.count == expectedLen)
        #expect(firstBytes.starts(with: Data("ZDV2".utf8)))
        #expect(firstBytes[4] == 0x04 && firstBytes[5] == 0x40) // 1088 big-endian

        // Fresh ML-KEM-768 encapsulation + fresh ChaChaPoly nonce -> completely distinct bytes
        let encap1 = Data(firstBytes[6..<1094])
        let encap2 = Data(secondBytes[6..<1094])
        #expect(encap1 != encap2)
        #expect(firstBytes != secondBytes)

        // File is excluded from iCloud backup
        let fileValues = try urlA.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(fileValues.isExcludedFromBackup == true)

        // Tier lock is recorded in Keychain
        let accounts = try keychain.listAccounts(service: ZDRKeychainService.localVault)
        #expect(accounts.contains(ZDRVaultKeychainAccount.mlkem768Tier))

        // Reload with a brand-new vault actor instance sharing Keychain
        let reopened = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: keychain,
            vaultDirectoryURL: tempDir
        )
        #expect(try await reopened.load(id: "session-a") == payload)
    }

    @Test("Vault v2 rejects encapsulated KEM tampering, header tampering, and cross-ID record swapping via AAD")
    func vaultV2TamperAndRecordSwapRejection() async throws {
        let keychain = InMemoryKeychainStorage()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-vault-v2-aad-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vault = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: keychain,
            vaultDirectoryURL: tempDir
        )

        let payload = Data("Authenticated record content".utf8)
        try await vault.save(id: "record-one", plaintext: payload)
        let urlOne = await vault.recordURLForTesting(id: "record-one")
        let validBytes = try Data(contentsOf: urlOne)

        // 1. Copy record-one ciphertext to record-two -> AAD / HKDF ID binding MUST reject!
        let urlTwo = await vault.recordURLForTesting(id: "record-two")
        try validBytes.write(to: urlTwo)
        await #expect(throws: ZDRCryptoError.authenticationFailed) {
            _ = try await vault.load(id: "record-two")
        }

        // 2. Flip a bit inside the 1,088-byte ML-KEM-768 encapsulated ciphertext -> MUST reject!
        var flippedKEM = validBytes
        flippedKEM[100] ^= 0x01
        try flippedKEM.write(to: urlOne)
        await #expect(throws: ZDRCryptoError.authenticationFailed) {
            _ = try await vault.load(id: "record-one")
        }

        // 3. Corrupt u16_be encapsulated length header -> MUST reject!
        var badLen = validBytes
        badLen[5] ^= 0x01
        try badLen.write(to: urlOne)
        await #expect(throws: ZDRCryptoError.authenticationFailed) {
            _ = try await vault.load(id: "record-one")
        }

        // 4. Truncated v2 file -> MUST reject!
        try Data(validBytes.prefix(128)).write(to: urlOne)
        await #expect(throws: ZDRCryptoError.authenticationFailed) {
            _ = try await vault.load(id: "record-one")
        }
    }

    @Test("Vault v1 records (both Build 4 raw and ZDV1-prefixed) transparently decrypt and migrate to ZDV2")
    func vaultV1ToV2TransparentMigration() async throws {
        let keychain = InMemoryKeychainStorage()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-vault-v1-mig-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        // Seed legacy v1 symmetric master key and two v1 records (headerless Build 4 + "ZDV1"-prefixed)
        let v1MasterKey = try zdrRandomBytes(count: 32)
        try keychain.save(
            v1MasterKey,
            service: ZDRKeychainService.localVault,
            account: ZDRVaultKeychainAccount.legacyV1MasterKey
        )

        let secret1 = Data("Legacy Build 4 session transcript".utf8)
        let sealed1 = try ChaChaPoly.seal(
            secret1,
            using: SymmetricKey(data: v1MasterKey),
            authenticating: Data("zdr-vault-v1\0legacy-raw".utf8)
        )
        let url1 = tempDir.appendingPathComponent("legacy-raw.zdrbox")
        try sealed1.combined.write(to: url1)

        let secret2 = Data("Explicit ZDV1 prefixed transcript".utf8)
        let sealed2 = try ChaChaPoly.seal(
            secret2,
            using: SymmetricKey(data: v1MasterKey),
            authenticating: Data("zdr-vault-v1\0legacy-zdv1".utf8)
        )
        var prefixed = Data("ZDV1".utf8)
        prefixed.append(sealed2.combined)
        let url2 = tempDir.appendingPathComponent("legacy-zdv1.zdrbox")
        try prefixed.write(to: url2)

        let vault = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: keychain,
            vaultDirectoryURL: tempDir
        )

        // Loading first v1 record returns exact plaintext and upgrades it to ZDV2 on disk
        #expect(try await vault.load(id: "legacy-raw") == secret1)
        let migrated1 = try Data(contentsOf: url1)
        #expect(migrated1.starts(with: Data("ZDV2".utf8)))
        // Legacy key still present while second v1 record awaits migration
        #expect(try keychain.load(service: ZDRKeychainService.localVault, account: ZDRVaultKeychainAccount.legacyV1MasterKey) != nil)

        // Loading second v1 record migrates it to ZDV2 and retires the legacy v1 symmetric key
        #expect(try await vault.load(id: "legacy-zdv1") == secret2)
        let migrated2 = try Data(contentsOf: url2)
        #expect(migrated2.starts(with: Data("ZDV2".utf8)))
        #expect(try keychain.load(service: ZDRKeychainService.localVault, account: ZDRVaultKeychainAccount.legacyV1MasterKey) == nil)

        // Fresh vault loads both migrated ZDV2 records cleanly without legacy key
        let freshVault = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: keychain,
            vaultDirectoryURL: tempDir
        )
        #expect(try await freshVault.load(id: "legacy-raw") == secret1)
        #expect(try await freshVault.load(id: "legacy-zdv1") == secret2)
    }

    @Test("Vault v2 anti-downgrade tier lock fails closed and NEVER downgrades secure-enclave to software")
    func vaultV2AntiDowngradeLockFailsClosed() async throws {
        let keychain = InMemoryKeychainStorage()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-vault-antidowngrade-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        // Record hardware Secure Enclave tier lock in Keychain with missing/unusable SE blob
        try keychain.save(
            Data(LocalVaultProtectionTier.secureEnclave.rawValue.utf8),
            service: ZDRKeychainService.localVault,
            account: ZDRVaultKeychainAccount.mlkem768Tier
        )

        let lockedVault = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: keychain,
            vaultDirectoryURL: tempDir,
            allowSecureEnclave: false
        )

        await #expect(throws: ZDRCryptoError.hardwareKeyUnavailable) {
            try await lockedVault.prepareKeyIfNeeded()
        }
        await #expect(throws: ZDRCryptoError.hardwareKeyUnavailable) {
            try await lockedVault.save(id: "locked-rec", plaintext: Data("secret".utf8))
        }

        // Write a dummy ZDV2-framed file and confirm load ALSO fails closed (never silent software fallback)
        var fakeV2 = Data("ZDV2".utf8)
        fakeV2.append(contentsOf: [0x04, 0x40]) // 1088
        fakeV2.append(Data(repeating: 0xAA, count: 1_088 + 40))
        try fakeV2.write(to: tempDir.appendingPathComponent("locked-rec.zdrbox"))

        await #expect(throws: ZDRCryptoError.hardwareKeyUnavailable) {
            _ = try await lockedVault.load(id: "locked-rec")
        }

        // Confirm software key was NEVER provisioned and tier lock remains secure-enclave
        #expect(try keychain.load(service: ZDRKeychainService.localVault, account: ZDRVaultKeychainAccount.mlkem768SoftwareIC) == nil)
        let tierBytes = try #require(
            try keychain.load(service: ZDRKeychainService.localVault, account: ZDRVaultKeychainAccount.mlkem768Tier)
        )
        #expect(String(data: tierBytes, encoding: .utf8) == LocalVaultProtectionTier.secureEnclave.rawValue)
    }

    @Test("O(1) Cryptographic Burn permanently shreds pre-burn ZDV2 ciphertexts even if disk bytes are recovered")
    func vaultV2CryptographicBurnIrreversibility() async throws {
        let keychain = InMemoryKeychainStorage()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-vault-burn-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vault = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: keychain,
            vaultDirectoryURL: tempDir
        )
        let burnService = VaultBurnService(vault: vault, keychain: keychain)

        let secret = Data("Top-secret conversation destroyed by Burn".utf8)
        try await vault.save(id: "burned-thread", plaintext: secret)
        let recordURL = await vault.recordURLForTesting(id: "burned-thread")
        let recoveredCiphertext = try Data(contentsOf: recordURL)
        #expect(recoveredCiphertext.starts(with: Data("ZDV2".utf8)))

        // Trigger O(1) cryptographic Burn
        try await burnService.burnLocalSessions()
        #expect(try keychain.listAccounts(service: ZDRKeychainService.localVault).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: tempDir.path))

        // Simulate forensic recovery of raw ciphertext file back onto disk
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try recoveredCiphertext.write(to: recordURL)

        // 1. With key erased, load returns nil (cryptographically shredded)
        #expect(try await vault.load(id: "burned-thread") == nil)

        // 2. Provisioning a brand-new ML-KEM-768 key cannot decrypt the pre-burn ciphertext
        try await vault.save(id: "post-burn-thread", plaintext: Data("new".utf8))
        await #expect(throws: ZDRCryptoError.authenticationFailed) {
            _ = try await vault.load(id: "burned-thread")
        }
    }

    private final class CountingKeychainStorage: KeychainStorage, @unchecked Sendable {
        private let backing = InMemoryKeychainStorage()
        private let lock = NSLock()
        private var loadCounts: [String: Int] = [:]

        func loadCount(service: String, account: String) -> Int {
            lock.lock()
            defer { lock.unlock() }
            return loadCounts["\(service)::\(account)", default: 0]
        }

        func resetLoadCounts() {
            lock.lock()
            defer { lock.unlock() }
            loadCounts.removeAll()
        }

        func save(_ data: Data, service: String, account: String) throws {
            try backing.save(data, service: service, account: account)
        }

        func load(service: String, account: String) throws -> Data? {
            lock.lock()
            loadCounts["\(service)::\(account)", default: 0] += 1
            lock.unlock()
            return try backing.load(service: service, account: account)
        }

        func delete(service: String, account: String) throws {
            try backing.delete(service: service, account: account)
        }

        func listAccounts(service: String) throws -> [String] {
            try backing.listAccounts(service: service)
        }

        func deleteAll(service: String) throws {
            try backing.deleteAll(service: service)
        }
    }

    @Test("EphemeralLocalVault caches ML-KEM-768 key across repeated save/load without redundant Keychain tier reads and resets across burnAll")
    func vaultKEMKeyCachingAndBurnReset() async throws {
        let keychain = CountingKeychainStorage()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-vault-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vault = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: keychain,
            vaultDirectoryURL: tempDir,
            allowSecureEnclave: false
        )

        // First save checks tier lock once (absent), provisions software ML-KEM-768 key, and protects directory once.
        let p1 = Data("payload-one".utf8)
        let p2 = Data("payload-two".utf8)
        let p3 = Data("payload-three".utf8)
        try await vault.save(id: "rec-1", plaintext: p1)
        #expect(keychain.loadCount(service: ZDRKeychainService.localVault, account: ZDRVaultKeychainAccount.mlkem768Tier) == 1)
        #expect(keychain.loadCount(service: ZDRKeychainService.localVault, account: ZDRVaultKeychainAccount.mlkem768SoftwareIC) == 0)
        #expect(await vault.isDirectoryExcludedFromBackup())

        // Repeated saves and loads MUST use cachedKEMKey with ZERO additional Keychain reads.
        try await vault.save(id: "rec-2", plaintext: p2)
        try await vault.save(id: "rec-3", plaintext: p3)
        try await vault.save(id: "rec-1", plaintext: p1)
        #expect(try await vault.load(id: "rec-1") == p1)
        #expect(try await vault.load(id: "rec-2") == p2)
        #expect(try await vault.load(id: "rec-3") == p3)
        #expect(try await vault.load(id: "rec-1") == p1)
        #expect(keychain.loadCount(service: ZDRKeychainService.localVault, account: ZDRVaultKeychainAccount.mlkem768Tier) == 1)
        #expect(keychain.loadCount(service: ZDRKeychainService.localVault, account: ZDRVaultKeychainAccount.mlkem768SoftwareIC) == 0)

        // Cold reopen on a fresh vault actor verifies anti-downgrade tier pinning ONCE on first load, then caches.
        keychain.resetLoadCounts()
        let reopened = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: keychain,
            vaultDirectoryURL: tempDir,
            allowSecureEnclave: false
        )
        #expect(try await reopened.load(id: "rec-1") == p1)
        #expect(try await reopened.load(id: "rec-2") == p2)
        #expect(try await reopened.load(id: "rec-3") == p3)
        try await reopened.save(id: "rec-4", plaintext: Data("payload-four".utf8))
        #expect(try await reopened.load(id: "rec-4") == Data("payload-four".utf8))
        #expect(keychain.loadCount(service: ZDRKeychainService.localVault, account: ZDRVaultKeychainAccount.mlkem768Tier) == 1)
        #expect(keychain.loadCount(service: ZDRKeychainService.localVault, account: ZDRVaultKeychainAccount.mlkem768SoftwareIC) == 1)

        // burnAll() clears cachedKEMKey and directoryProtected so post-burn save re-provisions key & re-protects directory.
        try await vault.burnAll()
        #expect(!FileManager.default.fileExists(atPath: tempDir.path))
        #expect(await vault.activeProtectionTier == nil)

        keychain.resetLoadCounts()
        let postBurnPayload = Data("post-burn-fresh-payload".utf8)
        try await vault.save(id: "after-burn-1", plaintext: postBurnPayload)
        #expect(keychain.loadCount(service: ZDRKeychainService.localVault, account: ZDRVaultKeychainAccount.mlkem768Tier) == 1)
        #expect(await vault.isDirectoryExcludedFromBackup())
        #expect(try await vault.load(id: "after-burn-1") == postBurnPayload)

        // Subsequent post-burn save/load stay cached with zero extra Keychain reads.
        try await vault.save(id: "after-burn-2", plaintext: p2)
        #expect(try await vault.load(id: "after-burn-2") == p2)
        #expect(keychain.loadCount(service: ZDRKeychainService.localVault, account: ZDRVaultKeychainAccount.mlkem768Tier) == 1)
    }

    @Test("VaultBurnService wipes local sessions and credentials cleanly")
    func vaultBurnServiceFullDisconnect() async throws {
        let keychain = InMemoryKeychainStorage()
        let vault = EphemeralLocalVault(mode: .ephemeralInMemory, keychain: keychain)
        try await vault.save(id: "s1", plaintext: Data("hello".utf8))
        try keychain.save(Data("zdr_secret".utf8), service: ZDRKeychainService.cloudCredentials, account: "api-key")
        try keychain.save(Data("paired".utf8), service: ZDRKeychainService.pairedHarnesses, account: "hns-1")
        try keychain.save(Data("tok".utf8), service: ZDRKeychainService.loopbackCredentials, account: "local")

        let burn = VaultBurnService(vault: vault, keychain: keychain)
        try await burn.burnAllAndDisconnect(resetDeviceIdentity: true)

        #expect(try await vault.listIDs().isEmpty)
        #expect(try keychain.listAccounts(service: ZDRKeychainService.cloudCredentials).isEmpty)
        #expect(try keychain.listAccounts(service: ZDRKeychainService.pairedHarnesses).isEmpty)
        #expect(try keychain.listAccounts(service: ZDRKeychainService.loopbackCredentials).isEmpty)
    }

    @Test("ApprovalSanitizer reveals Trojan Source bidi, Unicode tags, zero-width, and ANSI CSI without mutating clean commands")
    func approvalSanitizerDefense() {
        let clean = "git status\n\tcargo test"
        let cleanResult = ApprovalSanitizer.sanitizeForDisplay(clean)
        #expect(cleanResult.displayText == clean)
        #expect(!cleanResult.detectedHiddenCharacters)
        #expect(cleanResult.findingsCount == 0)
        #expect(cleanResult.warningMessage == nil)

        let hostile = "echo \u{202E}safe\u{2069} && \u{1B}[31mrm\u{1B}[0m \u{200B}\u{E0041}-rf /"
        let sanitized = ApprovalSanitizer.sanitizeForDisplay(hostile)
        #expect(sanitized.detectedHiddenCharacters)
        #expect(sanitized.findingsCount >= 5)
        #expect(sanitized.displayText.contains("[U+202E]"))
        #expect(sanitized.displayText.contains("[U+2069]"))
        #expect(sanitized.displayText.contains("[ESC]"))
        #expect(sanitized.displayText.contains("[U+200B]"))
        #expect(sanitized.displayText.contains("[U+E0041]"))
        #expect(sanitized.warningMessage == "Hidden formatting characters were detected and revealed.")
    }

    @Test("SecretScanner redacts API keys, PEM blocks, and Bearer tokens matching zdr-policy")
    func secretScannerRedaction() {
        let input = """
        ZDR: zdr_live_abcdefghijklmnopqrstuvwx
        OpenAI: sk-proj-1234567890abcdefghij1234
        AWS: AKIAIOSFODNN7EXAMPLE
        Header: Authorization: Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9
        """
        let (redacted, kinds) = SecretScanner.redact(input)
        #expect(kinds.contains("zdr-key"))
        #expect(kinds.contains("openai-or-anthropic"))
        #expect(kinds.contains("aws-access-key"))
        #expect(kinds.contains("bearer-header"))
        #expect(!redacted.contains("zdr_live_"))
        #expect(!redacted.contains("sk-proj-"))
        #expect(!redacted.contains("AKIAIOSFODNN7EXAMPLE"))
        #expect(!redacted.contains("eyJhbGci"))
    }

    @Test("SafeURLValidator allows only safe https links and strict zdr.sh Device Login URLs")
    func safeURLValidatorRules() throws {
        let ok = try #require(SafeURLValidator.validateExternalLink("https://zdr.sh/docs"))
        #expect(ok.displayHost == "zdr.sh")
        #expect(!ok.isPunycodeHost)

        let puny = try #require(SafeURLValidator.validateExternalLink("https://xn--80ak6aa92e.com/login"))
        #expect(puny.isPunycodeHost)
        #expect(puny.displayHost == "xn--80ak6aa92e.com")

        let idnHomograph = try #require(SafeURLValidator.validateExternalLink("https://аррӏе.com/login"))
        #expect(idnHomograph.isPunycodeHost)
        #expect(idnHomograph.displayHost == "xn--80ak6aa92e.com")

        for blocked in [
            "http://zdr.sh",
            "javascript:alert(1)",
            "file:///etc/passwd",
            "data:text/html,<h1>hi</h1>",
            "tel:+15551234567",
            "zdr://pair/v1?hid=abc",
            "https://user:pass@zdr.sh/",
            "https://zdr.sh/\u{202E}evil",
            "https://zdr.sh/\u{200E}lrm",
            "https://zdr.sh/\u{200F}rlm",
            "https://zdr.sh/\u{061C}alm",
            "https://zdr.sh/\u{200B}zwsp",
            "https://zdr.sh/\u{FEFF}bom"
        ] {
            #expect(SafeURLValidator.validateExternalLink(blocked) == nil, "Expected \(blocked) to be blocked")
        }

        #expect(SafeURLValidator.validateDeviceLoginVerificationURL(URL(string: "https://zdr.sh/app/device")!))
        #expect(SafeURLValidator.validateDeviceLoginVerificationURL(URL(string: "https://zdr.sh/app/device?code=ZDRX-1234")!))
        #expect(SafeURLValidator.validateDeviceLoginVerificationURL(URL(string: "https://zdr.sh/app/device/confirm")!))

        for badDeviceURL in [
            "http://zdr.sh/app/device?code=ZDRX-1234",
            "https://evil.zdr.sh/app/device",
            "https://zdr.sh/other",
            "https://zdr.sh/app/device-evil",
            "https://zdr.sh/app/device/../../evil",
            "https://zdr.sh/app/device/%2e%2e/evil",
            "https://zdr.sh/app/device/%2E%2E/evil",
            "https://zdr.sh/app/device/%5c..%5cevil",
            "https://user:pass@zdr.sh/app/device",
            "https://zdr.sh:8443/app/device"
        ] {
            let url = try #require(URL(string: badDeviceURL))
            #expect(!SafeURLValidator.validateDeviceLoginVerificationURL(url), "Expected \(badDeviceURL) to be rejected")
        }
    }

    @Test("BiometricApprovalGate succeeds cleanly in Simulator test harness")
    func biometricGateSimulator() async throws {
        let gate = BiometricApprovalGate(allowSimulatorBypassWhenUnenrolled: true)
        let confirmed = try await gate.confirmHighRiskApproval(reason: "Confirm sensitive action")
        #expect(confirmed)
    }

    @Test("PQC compliance: zero banned classical ECC, Ed25519, or insecure primitives across shipping sources")
    func pqcStaticSourceCompliance() throws {
        let testFileURL = URL(fileURLWithPath: #filePath)
        let repoRoot = testFileURL
            .deletingLastPathComponent() // ZDRCryptoTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // ZDRKit
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // zdr-ios
        let roots = [
            repoRoot.appendingPathComponent("Packages/ZDRKit/Sources/ZDRCrypto", isDirectory: true),
            repoRoot.appendingPathComponent("Packages/ZDRKit/Sources/ZDRProtocol", isDirectory: true),
            repoRoot.appendingPathComponent("Packages/ZDRKit/Sources/ZDRDesignSystem", isDirectory: true),
            repoRoot.appendingPathComponent("ZDRApp/App", isDirectory: true),
            repoRoot.appendingPathComponent("ZDRLiveActivityExtension", isDirectory: true)
        ]
        var files: [URL] = []
        for root in roots {
            let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
            while let next = enumerator?.nextObject() as? URL {
                if next.pathExtension == "swift" {
                    files.append(next)
                }
            }
        }
        #expect(!files.isEmpty)

        // Build banned patterns programmatically so this test file itself stays self-consistent.
        let bannedPatterns: [String] = [
            "Curve25519" + ".Signing",
            "SecureEnclave" + ".P256",
            #"\bP256\b"#,
            #"\bP384\b"#,
            #"\bP521\b"#,
            "Insecure" + ".SHA1",
            "Insecure" + ".MD5",
            "TLSv1" + "0",
            "TLSv1" + "1",
            "TLSv1" + "2",
            "dangerFull" + "Access",
            "danger-full-" + "access"
        ]

        for fileURL in files {
            let content = try String(contentsOf: fileURL, encoding: .utf8)
            for pattern in bannedPatterns {
                let regex = try NSRegularExpression(pattern: pattern)
                let range = NSRange(content.startIndex..<content.endIndex, in: content)
                let match = regex.firstMatch(in: content, range: range)
                #expect(match == nil, "Forbidden pattern \(pattern) found in \(fileURL.lastPathComponent)")
            }
        }
    }

    @Test("All ZDRCryptoError descriptions are plain English with zero crypto jargon or banned punctuation")
    func errorDescriptionsNonDisclosureCompliance() {
        let allErrors: [ZDRCryptoError] = [
            .randomGenerationFailed,
            .keychainFailure(status: -1),
            .hardwareKeyUnavailable,
            .invalidEncoding,
            .invalidKeyLength,
            .invalidSignature,
            .authenticationFailed,
            .invalidFrameHeader,
            .frameTooLarge,
            .unexpectedFrameDirection,
            .replayDetected,
            .sessionRekeyRequired,
            .rekeyRateLimited,
            .invalidEpoch,
            .invalidPairingQR,
            .pairingExpired,
            .disallowedLocalAddress,
            .fingerprintMismatch,
            .handshakeClockSkew,
            .deviceRevoked,
            .invalidVaultIdentifier,
            .deviceAuthenticationUnavailable
        ]

        let bannedTerms = [
            "x25519", "xwing", "x-wing", "ml-dsa", "mldsa", "ml-kem", "mlkem",
            "chacha", "poly1305", "hkdf", "sha3", "blake3", "pqc", "post-quantum",
            "fips", "cnsa", "shirudo", "dsh", "dgx", "pico", "—", "→"
        ]

        for err in allErrors {
            let desc = err.errorDescription ?? ""
            #expect(!desc.isEmpty)
            let lower = desc.lowercased()
            for term in bannedTerms {
                #expect(!lower.contains(term), "Banned term '\(term)' leaked in error description: \(desc)")
            }
        }
    }
}
