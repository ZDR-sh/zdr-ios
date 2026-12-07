import Foundation
import Testing
@testable import ZDRCrypto

@Suite("ZDRCrypto Vault, Approval Security, Secret Scanner & Compliance Gates")
struct ZDRCryptoVaultAndSecurityTests {

    @Test("EphemeralLocalVault defaults to RAM-only and encrypts/excludes-from-backup/burns cleanly when opted in")
    func ephemeralAndEncryptedLocalVault() async throws {
        let keychain = InMemoryKeychainStorage()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-vault-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vault = EphemeralLocalVault(
            mode: .ephemeralInMemory,
            keychain: keychain,
            vaultDirectoryURL: tempDir
        )

        // Default ephemeral mode NEVER creates disk directory
        let secretPayload = Data("Zero-data-retention secret transcript".utf8)
        try await vault.save(id: "thread-1", plaintext: secretPayload)
        #expect(try await vault.load(id: "thread-1") == secretPayload)
        #expect(!FileManager.default.fileExists(atPath: tempDir.path))

        // Invalid path traversal IDs MUST fail closed
        await #expect(throws: ZDRCryptoError.invalidVaultIdentifier) {
            try await vault.save(id: "../escape", plaintext: secretPayload)
        }

        // Opt-in encrypted on-device vault
        try await vault.setMode(.encryptedOnDevice)
        try await vault.save(id: "thread-2", plaintext: secretPayload)
        #expect(await vault.isDirectoryExcludedFromBackup())

        let fileURL = await vault.recordURLForTesting(id: "thread-2")
        let onDiskBytes = try Data(contentsOf: fileURL)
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

        // Burn destroys Keychain master key FIRST and removes directory
        try await vault.burnAll()
        #expect(!FileManager.default.fileExists(atPath: tempDir.path))
        #expect(try keychain.listAccounts(service: ZDRKeychainService.localVault).isEmpty)
        #expect(try await vault.load(id: "thread-1") == nil)
        #expect(try await vault.load(id: "thread-2") == nil)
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

    @Test("PQCComplianceTests: Zero banned classical ECC, Ed25519, or insecure primitives in ZDRCrypto sources")
    func pqcStaticSourceCompliance() throws {
        let testFileURL = URL(fileURLWithPath: #filePath)
        let sourcesDir = testFileURL
            .deletingLastPathComponent() // ZDRCryptoTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // ZDRKit
            .appendingPathComponent("Sources/ZDRCrypto", isDirectory: true)

        let files = try FileManager.default.contentsOfDirectory(
            at: sourcesDir,
            includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "swift" }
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
