import CryptoKit
import Foundation
import Testing
@testable import ZDRCrypto

@Suite("Build 20 ZDRCrypto Perf & Vault Tests")
struct Build20CryptoPerfAndVaultTests {

    @Test("SecretScanner ASCII pre-filter preserves exact redaction semantics across short, clean, near-miss, and all 6 rules")
    func secretScannerPreFilterExactness() {
        // 1. Short (< 20 bytes) fast-exit
        let shortResult = SecretScanner.redact("hello world")
        #expect(shortResult.redacted == "hello world")
        #expect(shortResult.matchedKinds.isEmpty)

        // 2. Long clean text with zero trigger literals fast-exit
        let longClean = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 20)
        let cleanResult = SecretScanner.redact(longClean)
        #expect(cleanResult.redacted == longClean)
        #expect(cleanResult.matchedKinds.isEmpty)

        // 3. Trigger literals present as near-misses without full secret match
        let nearMiss = "Note about zdr and duck-short and sk-12345 and ghp_short and github_pat_123 and AKIA123 and PRIVATE KEY and bearer short."
        let nearMissResult = SecretScanner.redact(nearMiss)
        #expect(nearMissResult.redacted == nearMiss)
        #expect(nearMissResult.matchedKinds.isEmpty)

        // 4. Every single rule matches accurately (including mixed-case Bearer header)
        let allSecrets = """
        k1=zdr_live_1234567890123456789012
        k2=duck-1234567890123456789012
        k3=sk-1234567890123456789012
        k4=ghp_12345678901234567890123456
        k5=github_pat_12345678901234567890123456
        k6=AKIA1234567890ABCDEF
        -----BEGIN RSA PRIVATE KEY-----
        MIIEowIBAAKCAQEAtestpayload
        -----END RSA PRIVATE KEY-----
        AUTHORIZATION: BEARER tok_12345678901234567890
        """
        let redacted = SecretScanner.redact(allSecrets)
        #expect(redacted.matchedKinds == [
            "zdr-key",
            "openai-or-anthropic",
            "github-token",
            "aws-access-key",
            "private-key-pem",
            "bearer-header"
        ])
        #expect(!redacted.redacted.contains("zdr_live_"))
        #expect(!redacted.redacted.contains("duck-1234"))
        #expect(!redacted.redacted.contains("sk-1234"))
        #expect(!redacted.redacted.contains("ghp_1234"))
        #expect(!redacted.redacted.contains("github_pat_1234"))
        #expect(!redacted.redacted.contains("AKIA1234"))
        #expect(!redacted.redacted.contains("MIIEowIBAAKCAQEA"))
        #expect(!redacted.redacted.contains("tok_12345678901234567890"))
    }

    @Test("EphemeralLocalVault.contains(id:) and O(N) multi-record v1-to-v2 migration cache")
    func vaultContainsAndLinearV1Migration() async throws {
        // 1. Ephemeral in-memory contains(id:)
        let memVault = EphemeralLocalVault(mode: .ephemeralInMemory, keychain: InMemoryKeychainStorage())
        #expect(try await memVault.contains(id: "media-1") == false)
        try await memVault.save(id: "media-1", plaintext: Data([1, 2, 3]))
        #expect(try await memVault.contains(id: "media-1") == true)
        try await memVault.delete(id: "media-1")
        #expect(try await memVault.contains(id: "media-1") == false)
        await #expect(throws: ZDRCryptoError.invalidVaultIdentifier) {
            _ = try await memVault.contains(id: "../escape")
        }

        // 2. On-disk contains(id:) + O(N) 5-record v1->v2 migration
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-b20-v1-linear-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let keychain = InMemoryKeychainStorage()
        let v1Key = try zdrRandomBytes(count: 32)
        try keychain.save(
            v1Key,
            service: ZDRKeychainService.localVault,
            account: ZDRVaultKeychainAccount.legacyV1MasterKey
        )

        // Seed 4 v1 records + 1 non-zdrbox file so directory scan exercises both paths
        try Data("ignore".utf8).write(to: dir.appendingPathComponent("notes.txt"))
        for idx in 1...4 {
            let id = "v1-rec-\(idx)"
            let sealed = try ChaChaPoly.seal(
                Data("payload-\(idx)".utf8),
                using: SymmetricKey(data: v1Key),
                authenticating: Data("zdr-vault-v1\0\(id)".utf8)
            )
            var prefixed = Data("ZDV1".utf8)
            prefixed.append(sealed.combined)
            try prefixed.write(to: dir.appendingPathComponent("\(id).zdrbox"))
        }

        let vault = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: keychain,
            vaultDirectoryURL: dir,
            allowSecureEnclave: false
        )
        #expect(try await vault.contains(id: "v1-rec-1") == true)
        #expect(try await vault.contains(id: "missing-rec") == false)

        // 1st load populates remainingV1RecordIDs = {v1-rec-2, v1-rec-3, v1-rec-4}
        #expect(try await vault.load(id: "v1-rec-1") == Data("payload-1".utf8))
        #expect(try keychain.load(service: ZDRKeychainService.localVault, account: ZDRVaultKeychainAccount.legacyV1MasterKey) != nil)

        // 2nd load hits O(1) fast path with non-empty remaining set
        #expect(try await vault.load(id: "v1-rec-2") == Data("payload-2".utf8))
        #expect(try keychain.load(service: ZDRKeychainService.localVault, account: ZDRVaultKeychainAccount.legacyV1MasterKey) != nil)

        // Overwrite v1-rec-3 via direct save and delete nothing; then load v1-rec-4 via fast path
        // (Wait: saving v1-rec-3 directly removes it from remainingV1RecordIDs!)
        try await vault.save(id: "v1-rec-3", plaintext: Data("upgraded-3".utf8))
        #expect(try await vault.load(id: "v1-rec-4") == Data("payload-4".utf8))
        // Last remaining v1 record migrated -> legacy key retired immediately!
        #expect(try keychain.load(service: ZDRKeychainService.localVault, account: ZDRVaultKeychainAccount.legacyV1MasterKey) == nil)
        #expect(try await vault.load(id: "v1-rec-3") == Data("upgraded-3".utf8))
    }
}
