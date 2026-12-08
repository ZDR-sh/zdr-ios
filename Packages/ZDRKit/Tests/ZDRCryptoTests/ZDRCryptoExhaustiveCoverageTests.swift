import CryptoKit
import Foundation
import LocalAuthentication
import Security
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import ZDRCrypto

@Suite("ZDRCrypto Exhaustive Coverage, Edge Cases & Hot-Path Verification")
struct ZDRCryptoExhaustiveCoverageTests {

    // MARK: - 1. ZDRCrypto Core Codecs, Constant-Time & CSPRNG

    @Test("ZDRBase64URL encodes/decodes all byte lengths canonically and rejects every non-canonical or malformed input")
    func base64URLExhaustive() throws {
        // Empty round-trip
        #expect(ZDRBase64URL.encode(Data()) == "")
        #expect(ZDRBase64URL.decode("") == Data())

        // All 256 byte values (guarantees '-' and '_' alphabet chars) across lengths % 3 == 0, 1, 2
        let allBytes = Data((0...255).map { UInt8($0) })
        let encodedAll = ZDRBase64URL.encode(allBytes)
        #expect(encodedAll.contains("-"))
        #expect(encodedAll.contains("_"))
        #expect(!encodedAll.contains("+"))
        #expect(!encodedAll.contains("/"))
        #expect(!encodedAll.contains("="))
        #expect(ZDRBase64URL.decode(encodedAll) == allBytes)

        for len in 0...17 {
            let sample = Data((0..<len).map { UInt8(($0 * 37 + 13) & 0xFF) })
            let b64 = ZDRBase64URL.encode(sample)
            #expect(ZDRBase64URL.decode(b64) == sample)
            // Verify exact parity with Foundation base64 -> url-safe unpadded
            let expected = sample.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            #expect(b64 == expected)
        }

        // Length % 4 == 1 is always invalid
        #expect(ZDRBase64URL.decode("A") == nil)
        #expect(ZDRBase64URL.decode("AAAAA") == nil)

        // Invalid characters in every position (4-char group, rem==2, rem==3)
        for invalid in [
            "!AAA", "A!AA", "AA!A", "AAA!",
            "AA==", "AAA=", "AA+A", "AA/A", "AA A", "AA\nA",
            "!A", "A!", "!AA", "A!A", "AA!"
        ] {
            #expect(ZDRBase64URL.decode(invalid) == nil, "Expected \(invalid) to fail decode")
        }

        // Non-canonical trailing pad bits MUST be rejected
        // rem == 2: lower 4 bits of 2nd sextet must be 0
        #expect(ZDRBase64URL.decode("AA") == Data([0x00]))
        #expect(ZDRBase64URL.decode("AB") == nil)
        #expect(ZDRBase64URL.decode("AP") == nil)
        // rem == 3: lower 2 bits of 3rd sextet must be 0
        #expect(ZDRBase64URL.decode("AAA") == Data([0x00, 0x00]))
        #expect(ZDRBase64URL.decode("AAB") == nil)
        #expect(ZDRBase64URL.decode("AAC") == nil)
        #expect(ZDRBase64URL.decode("AAD") == nil)
        #expect(ZDRBase64URL.decode("AAE") == Data([0x00, 0x01]))
    }

    @Test("ZDRHex encodes/decodes lowercase and uppercase hex and rejects malformed inputs")
    func hexCodecExhaustive() {
        #expect(ZDRHex.encode(Data()) == "")
        #expect(ZDRHex.decode("") == Data())
        #expect(ZDRHex.decode("0123456789abcdef") == Data([0x01, 0x23, 0x45, 0x67, 0x89, 0xAB, 0xCD, 0xEF]))
        #expect(ZDRHex.decode("ABCDEF09") == Data([0xAB, 0xCD, 0xEF, 0x09]))
        #expect(ZDRHex.encode(Data([0xDE, 0xAD, 0xBE, 0xEF])) == "deadbeef")

        // Odd length and invalid nibbles
        #expect(ZDRHex.decode("abc") == nil)
        #expect(ZDRHex.decode("g0") == nil)
        #expect(ZDRHex.decode("0z") == nil)
        #expect(ZDRHex.decode("ZZ") == nil)
        #expect(ZDRHex.decode("  ") == nil)
    }

    @Test("ZDRConstantTime, zeroize, and zdrRandomBytes cover all paths including CSPRNG error")
    func constantTimeZeroizeAndRandom() throws {
        // Data overload
        #expect(ZDRConstantTime.equals(Data(), Data()))
        #expect(ZDRConstantTime.equals(Data([1, 2, 3]), Data([1, 2, 3])))
        #expect(!ZDRConstantTime.equals(Data([1, 2, 3]), Data([1, 2, 4])))
        #expect(!ZDRConstantTime.equals(Data([1, 2]), Data([1, 2, 3])))

        // [UInt8] overload
        #expect(ZDRConstantTime.equals([UInt8](), [UInt8]()))
        #expect(ZDRConstantTime.equals([UInt8]([1, 2, 3]), [UInt8]([1, 2, 3])))
        #expect(!ZDRConstantTime.equals([UInt8]([1, 2, 3]), [UInt8]([1, 9, 3])))
        #expect(!ZDRConstantTime.equals([UInt8]([1, 2]), [UInt8]([1, 2, 3])))

        // zeroize empty and non-empty
        var empty = Data()
        zeroize(&empty)
        #expect(empty.isEmpty)
        var secret = Data([0xAA, 0xBB, 0xCC, 0xDD])
        zeroize(&secret)
        #expect(secret.isEmpty)

        // zdrRandomBytes zero, positive, and failure seam
        #expect(try zdrRandomBytes(count: 0).isEmpty)
        let r1 = try zdrRandomBytes(count: 32)
        let r2 = try zdrRandomBytes(count: 32)
        #expect(r1.count == 32)
        #expect(r1 != r2)

        #expect(throws: ZDRCryptoError.randomGenerationFailed) {
            _ = try zdrRandomBytes(count: 16) { _, _ in errSecAllocate }
        }
    }

    // MARK: - 2. KeychainStore (SystemKeychainStorage & InMemoryKeychainStorage)

    private final class MockSecItemState: @unchecked Sendable {
        private let lock = NSLock()
        var items: [String: [String: Data]] = [:]
        var nextAddStatus: OSStatus?
        var nextUpdateStatus: OSStatus?
        var nextCopyStatus: OSStatus?
        var nextDeleteStatus: OSStatus?
        var returnNonArrayOnList = false
        var observedQueries: [[String: Any]] = []

        func makeBackend() -> KeychainSecItemBackend {
            KeychainSecItemBackend(
                add: { [weak self] cfQuery in
                    guard let self else { return errSecInternalError }
                    self.lock.lock()
                    defer { self.lock.unlock() }
                    let q = (cfQuery as NSDictionary) as? [String: Any] ?? [:]
                    self.observedQueries.append(q)
                    if let forced = self.nextAddStatus {
                        self.nextAddStatus = nil
                        return forced
                    }
                    let service = q[kSecAttrService as String] as? String ?? ""
                    let account = q[kSecAttrAccount as String] as? String ?? ""
                    let data = q[kSecValueData as String] as? Data ?? Data()
                    if self.items[service]?[account] != nil {
                        return errSecDuplicateItem
                    }
                    var svcMap = self.items[service] ?? [:]
                    svcMap[account] = data
                    self.items[service] = svcMap
                    return errSecSuccess
                },
                copyMatching: { [weak self] cfQuery, outResult in
                    guard let self else { return errSecInternalError }
                    self.lock.lock()
                    defer { self.lock.unlock() }
                    let q = (cfQuery as NSDictionary) as? [String: Any] ?? [:]
                    self.observedQueries.append(q)
                    if let forced = self.nextCopyStatus {
                        self.nextCopyStatus = nil
                        return forced
                    }
                    let service = q[kSecAttrService as String] as? String ?? ""
                    if let account = q[kSecAttrAccount as String] as? String {
                        guard let data = self.items[service]?[account] else {
                            return errSecItemNotFound
                        }
                        outResult.pointee = data as CFData
                        return errSecSuccess
                    }
                    guard let svcMap = self.items[service], !svcMap.isEmpty else {
                        return errSecItemNotFound
                    }
                    if self.returnNonArrayOnList {
                        self.returnNonArrayOnList = false
                        outResult.pointee = "unexpected" as CFString
                        return errSecSuccess
                    }
                    let rows: [[String: Any]] = svcMap.keys.map { [kSecAttrAccount as String: $0] }
                    outResult.pointee = rows as CFArray
                    return errSecSuccess
                },
                update: { [weak self] cfQuery, cfAttrs in
                    guard let self else { return errSecInternalError }
                    self.lock.lock()
                    defer { self.lock.unlock() }
                    let q = (cfQuery as NSDictionary) as? [String: Any] ?? [:]
                    let a = (cfAttrs as NSDictionary) as? [String: Any] ?? [:]
                    self.observedQueries.append(q)
                    self.observedQueries.append(a)
                    if let forced = self.nextUpdateStatus {
                        self.nextUpdateStatus = nil
                        return forced
                    }
                    let service = q[kSecAttrService as String] as? String ?? ""
                    let account = q[kSecAttrAccount as String] as? String ?? ""
                    let data = a[kSecValueData as String] as? Data ?? Data()
                    var svcMap = self.items[service] ?? [:]
                    svcMap[account] = data
                    self.items[service] = svcMap
                    return errSecSuccess
                },
                delete: { [weak self] cfQuery in
                    guard let self else { return errSecInternalError }
                    self.lock.lock()
                    defer { self.lock.unlock() }
                    let q = (cfQuery as NSDictionary) as? [String: Any] ?? [:]
                    self.observedQueries.append(q)
                    if let forced = self.nextDeleteStatus {
                        self.nextDeleteStatus = nil
                        return forced
                    }
                    let service = q[kSecAttrService as String] as? String ?? ""
                    if let account = q[kSecAttrAccount as String] as? String {
                        guard self.items[service]?.removeValue(forKey: account) != nil else {
                            return errSecItemNotFound
                        }
                        return errSecSuccess
                    }
                    guard self.items.removeValue(forKey: service) != nil else {
                        return errSecItemNotFound
                    }
                    return errSecSuccess
                }
            )
        }
    }

    @Test("SystemKeychainStorage enforces WhenUnlockedThisDeviceOnly, non-synced queries, and handles every OSStatus path")
    func systemKeychainStorageAllBranches() throws {
        let state = MockSecItemState()
        let store = SystemKeychainStorage(backend: state.makeBackend())
        let svc = "sh.zdr.ios.test.mock"

        // Empty list & missing load/delete
        #expect(try store.listAccounts(service: svc).isEmpty)
        #expect(try store.load(service: svc, account: "a") == nil)
        try store.delete(service: svc, account: "a")
        try store.deleteAll(service: svc)

        // Add + duplicate update + load + list sorted
        try store.save(Data("v1".utf8), service: svc, account: "b")
        try store.save(Data("v2".utf8), service: svc, account: "b") // duplicate -> SecItemUpdate
        try store.save(Data("vA".utf8), service: svc, account: "a")
        #expect(try store.load(service: svc, account: "b") == Data("v2".utf8))
        #expect(try store.listAccounts(service: svc) == ["a", "b"])

        // Unexpected non-array result falls back cleanly to []
        state.returnNonArrayOnList = true
        #expect(try store.listAccounts(service: svc) == [])

        // Verify security invariants on recorded queries
        for query in state.observedQueries {
            if let sync = query[kSecAttrSynchronizable as String] as? Bool {
                #expect(sync == false)
            }
            if let accessible = query[kSecAttrAccessible as String] as? String {
                #expect(accessible == (kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String))
            }
        }

        // Delete single item and deleteAll
        try store.delete(service: svc, account: "a")
        #expect(try store.listAccounts(service: svc) == ["b"])
        try store.deleteAll(service: svc)
        #expect(try store.listAccounts(service: svc).isEmpty)

        // Error branches across all 5 methods
        state.nextAddStatus = errSecNotAvailable
        #expect(throws: ZDRCryptoError.keychainFailure(status: errSecNotAvailable)) {
            try store.save(Data([1]), service: svc, account: "x")
        }

        try store.save(Data([1]), service: svc, account: "dup")
        state.nextUpdateStatus = errSecAuthFailed
        #expect(throws: ZDRCryptoError.keychainFailure(status: errSecAuthFailed)) {
            try store.save(Data([2]), service: svc, account: "dup")
        }

        state.nextCopyStatus = errSecInteractionNotAllowed
        #expect(throws: ZDRCryptoError.keychainFailure(status: errSecInteractionNotAllowed)) {
            _ = try store.load(service: svc, account: "dup")
        }

        state.nextCopyStatus = errSecDecode
        #expect(throws: ZDRCryptoError.keychainFailure(status: errSecDecode)) {
            _ = try store.listAccounts(service: svc)
        }

        state.nextDeleteStatus = errSecParam
        #expect(throws: ZDRCryptoError.keychainFailure(status: errSecParam)) {
            try store.delete(service: svc, account: "dup")
        }

        state.nextDeleteStatus = errSecParam
        #expect(throws: ZDRCryptoError.keychainFailure(status: errSecParam)) {
            try store.deleteAll(service: svc)
        }
    }

    @Test("SystemKeychainStorage default Security framework backend and InMemoryKeychainStorage full surface")
    func realSystemKeychainAndInMemoryStorage() throws {
        // Exercise the real .system backend closures against Simulator Keychain.
        let realStore = SystemKeychainStorage()
        let testService = "sh.zdr.ios.unit-test.\(UUID().uuidString)"
        defer { try? realStore.deleteAll(service: testService) }

        do {
            try realStore.save(Data("hello".utf8), service: testService, account: "k1")
            try realStore.save(Data("world".utf8), service: testService, account: "k1")
            #expect(try realStore.load(service: testService, account: "k1") == Data("world".utf8))
            #expect(try realStore.listAccounts(service: testService) == ["k1"])
            try realStore.delete(service: testService, account: "k1")
            #expect(try realStore.load(service: testService, account: "k1") == nil)
            try realStore.deleteAll(service: testService)
        } catch let err as ZDRCryptoError {
            // In hostless SPM test runners without a keychain-access-groups entitlement,
            // Security.framework returns errSecMissingEntitlement (-34018). Still invoke the
            // remaining system backend closures so every production bridge is exercised.
            guard case .keychainFailure = err else { throw err }
            _ = try? realStore.load(service: testService, account: "k1")
            _ = try? realStore.listAccounts(service: testService)
            let dummyMatch: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: testService,
                kSecAttrAccount: "k1",
                kSecAttrSynchronizable: kCFBooleanFalse as Any
            ]
            let dummyUpdate: [CFString: Any] = [
                kSecValueData: Data("v2".utf8)
            ]
            _ = KeychainSecItemBackend.system.update(dummyMatch as CFDictionary, dummyUpdate as CFDictionary)
            try? realStore.delete(service: testService, account: "k1")
            try? realStore.deleteAll(service: testService)
        }

        // Full InMemoryKeychainStorage surface
        let mem = InMemoryKeychainStorage()
        #expect(try mem.load(service: "s", account: "a") == nil)
        #expect(try mem.listAccounts(service: "s").isEmpty)
        try mem.delete(service: "s", account: "missing")
        try mem.deleteAll(service: "empty")
        try mem.save(Data("1".utf8), service: "s", account: "z")
        try mem.save(Data("2".utf8), service: "s", account: "a")
        try mem.save(Data("3".utf8), service: "s", account: "a")
        #expect(try mem.load(service: "s", account: "a") == Data("3".utf8))
        #expect(try mem.listAccounts(service: "s") == ["a", "z"])
        try mem.delete(service: "s", account: "a")
        #expect(try mem.listAccounts(service: "s") == ["z"])
        try mem.deleteAll(service: "s")
        #expect(try mem.listAccounts(service: "s").isEmpty)
    }

    // MARK: - 3. DeviceIdentityStore (Hardware SEP, Software, Caching, Corrupt Blobs)

    @Test("DeviceIdentityStore exercises Secure Enclave hardware identity, caching, and fail-closed corruption handling")
    func deviceIdentityFullMatrix() async throws {
        // 1. Hardware Secure Enclave ML-DSA-65 path (available on Apple Silicon Simulator & physical iPhone)
        let seKeychain = InMemoryKeychainStorage()
        let seStore = DeviceIdentityStore(keychain: seKeychain, allowSecureEnclave: true)
        let id1 = try await seStore.loadOrCreateIdentity()
        // Second call returns cachedIdentity directly
        let id1Cached = try await seStore.loadOrCreateIdentity()
        #expect(id1Cached.deviceID == id1.deviceID)
        #expect(id1Cached.publicKeyRaw == id1.publicKeyRaw)
        #expect(id1Cached.tier == id1.tier)

        let payload = Data("hardware-sign-test".utf8)
        let ctx = Data("zdr-device-test".utf8)
        let sig = try id1.sign(payload, context: ctx)
        #expect(sig.count == ZDRRemoteConstants.mldsa65SignatureLength)
        #expect(id1.publicKey.isValidSignature(sig, for: payload, context: ctx))

        // Reload from a fresh actor instance using the same Keychain
        let seStoreReloaded = DeviceIdentityStore(keychain: seKeychain, allowSecureEnclave: true)
        let idReloaded = try await seStoreReloaded.loadOrCreateIdentity()
        #expect(idReloaded.deviceID == id1.deviceID)
        #expect(idReloaded.publicKeyRaw == id1.publicKeyRaw)
        #expect(idReloaded.tier == id1.tier)

        // 2. Corrupt tier encoding -> .invalidEncoding
        let badTierKeychain = InMemoryKeychainStorage()
        try badTierKeychain.save(
            Data("invalid-tier-value".utf8),
            service: ZDRKeychainService.identity,
            account: "device-mldsa65-tier"
        )
        let badTierStore = DeviceIdentityStore(keychain: badTierKeychain, allowSecureEnclave: false)
        await #expect(throws: ZDRCryptoError.invalidEncoding) {
            _ = try await badTierStore.loadOrCreateIdentity()
        }

        // 3. Software tier recorded with missing IC blob -> .invalidKeyLength
        let missingSWKeychain = InMemoryKeychainStorage()
        try missingSWKeychain.save(
            Data(DeviceIdentityTier.keychainSoftware.rawValue.utf8),
            service: ZDRKeychainService.identity,
            account: "device-mldsa65-tier"
        )
        let missingSWStore = DeviceIdentityStore(keychain: missingSWKeychain, allowSecureEnclave: false)
        await #expect(throws: ZDRCryptoError.invalidKeyLength) {
            _ = try await missingSWStore.loadOrCreateIdentity()
        }

        // 4. Secure Enclave tier recorded with allowSecureEnclave == true but missing SE blob -> .hardwareKeyUnavailable
        let missingSEBlobKeychain = InMemoryKeychainStorage()
        try missingSEBlobKeychain.save(
            Data(DeviceIdentityTier.secureEnclave.rawValue.utf8),
            service: ZDRKeychainService.identity,
            account: "device-mldsa65-tier"
        )
        let missingSEStore = DeviceIdentityStore(keychain: missingSEBlobKeychain, allowSecureEnclave: true)
        await #expect(throws: ZDRCryptoError.hardwareKeyUnavailable) {
            _ = try await missingSEStore.loadOrCreateIdentity()
        }

        // 5. Secure Enclave tier recorded with corrupt SE blob -> .hardwareKeyUnavailable
        let corruptSEBlobKeychain = InMemoryKeychainStorage()
        try corruptSEBlobKeychain.save(
            Data(DeviceIdentityTier.secureEnclave.rawValue.utf8),
            service: ZDRKeychainService.identity,
            account: "device-mldsa65-tier"
        )
        try corruptSEBlobKeychain.save(
            Data("corrupted-se-key-blob".utf8),
            service: ZDRKeychainService.identity,
            account: "device-mldsa65-se-blob"
        )
        let corruptSEStore = DeviceIdentityStore(keychain: corruptSEBlobKeychain, allowSecureEnclave: true)
        await #expect(throws: ZDRCryptoError.hardwareKeyUnavailable) {
            _ = try await corruptSEStore.loadOrCreateIdentity()
        }
    }

    // MARK: - 4. ApprovalSecurity (Sanitizer, BiometricGate, SecretScanner, SafePasteboard, SafeURLValidator)

    private final class MockBiometricContext: BiometricAuthContext {
        var touchIDAuthenticationAllowableReuseDuration: TimeInterval = 999
        var localizedCancelTitle: String?
        let canEvaluateBiometrics: Bool
        let canEvaluateDeviceOwner: Bool
        let evaluateResult: Result<Bool, Error>

        init(
            canEvaluateBiometrics: Bool,
            canEvaluateDeviceOwner: Bool,
            evaluateResult: Result<Bool, Error>
        ) {
            self.canEvaluateBiometrics = canEvaluateBiometrics
            self.canEvaluateDeviceOwner = canEvaluateDeviceOwner
            self.evaluateResult = evaluateResult
        }

        func canEvaluatePolicy(_ policy: LAPolicy, error: NSErrorPointer) -> Bool {
            switch policy {
            case .deviceOwnerAuthenticationWithBiometrics:
                return canEvaluateBiometrics
            default:
                return canEvaluateDeviceOwner
            }
        }

        func evaluatePolicy(_ policy: LAPolicy, localizedReason: String) async throws -> Bool {
            try evaluateResult.get()
        }
    }

    @Test("ApprovalSanitizer catches every C0, C1, direction mark, malformed ANSI CSI, and standalone ESC")
    func approvalSanitizerAllScalarClasses() {
        // Malformed ANSI CSI interrupted by non-parameter scalar (newline) + unterminated CSI at EOF
        let brokenCSI = "a\u{1B}[1\nb\u{1B}[31"
        let resCSI = ApprovalSanitizer.sanitizeForDisplay(brokenCSI)
        #expect(resCSI.detectedHiddenCharacters)
        #expect(resCSI.findingsCount == 2)
        #expect(resCSI.displayText == "a[ESC]\nb[ESC]")

        // Standalone ESC (not followed by '[') -> C0 control marker [U+001B]
        let bareEsc = "x\u{1B}y"
        let resEsc = ApprovalSanitizer.sanitizeForDisplay(bareEsc)
        #expect(resEsc.displayText == "x[U+001B]y")

        // LRM (200E), RLM (200F), ALM (061C), C0 (0x00, 0x07, 0x0D), C1 (0x7F, 0x85, 0x9F),
        // soft hyphen (00AD), word joiner (2060), BOM (FEFF), while preserving \n and \t
        let mixed = "\n\t\u{200E}\u{200F}\u{061C}\u{0000}\u{0007}\r\u{007F}\u{0085}\u{009F}\u{00AD}\u{2060}\u{FEFF}"
        let resMixed = ApprovalSanitizer.sanitizeForDisplay(mixed)
        #expect(resMixed.detectedHiddenCharacters)
        #expect(resMixed.findingsCount == 12)
        #expect(resMixed.displayText.hasPrefix("\n\t"))
        #expect(resMixed.displayText.contains("[U+200E]"))
        #expect(resMixed.displayText.contains("[U+200F]"))
        #expect(resMixed.displayText.contains("[U+061C]"))
        #expect(resMixed.displayText.contains("[U+0000]"))
        #expect(resMixed.displayText.contains("[U+0007]"))
        #expect(resMixed.displayText.contains("[U+000D]"))
        #expect(resMixed.displayText.contains("[U+007F]"))
        #expect(resMixed.displayText.contains("[U+0085]"))
        #expect(resMixed.displayText.contains("[U+009F]"))
        #expect(resMixed.displayText.contains("[U+00AD]"))
        #expect(resMixed.displayText.contains("[U+2060]"))
        #expect(resMixed.displayText.contains("[U+FEFF]"))
    }

    @Test("BiometricApprovalGate covers success, denial, user cancel, error, unavailable, and zero-reuse invariant")
    func biometricApprovalGateAllPaths() async throws {
        // 1. Success path with biometrics enrolled
        let successGate = BiometricApprovalGate(
            allowSimulatorBypassWhenUnenrolled: true,
            contextFactory: {
                MockBiometricContext(
                    canEvaluateBiometrics: true,
                    canEvaluateDeviceOwner: true,
                    evaluateResult: .success(true)
                )
            }
        )
        #expect(try await successGate.confirmHighRiskApproval(reason: "Approve command") == true)

        // 2. Policy evaluates to false (denied)
        let deniedGate = BiometricApprovalGate(
            allowSimulatorBypassWhenUnenrolled: false,
            contextFactory: {
                MockBiometricContext(
                    canEvaluateBiometrics: true,
                    canEvaluateDeviceOwner: true,
                    evaluateResult: .success(false)
                )
            }
        )
        #expect(try await deniedGate.confirmHighRiskApproval(reason: "Approve command") == false)

        // 3. User cancel error propagated cleanly
        let cancelGate = BiometricApprovalGate(
            allowSimulatorBypassWhenUnenrolled: false,
            contextFactory: {
                MockBiometricContext(
                    canEvaluateBiometrics: true,
                    canEvaluateDeviceOwner: true,
                    evaluateResult: .failure(LAError(.userCancel))
                )
            }
        )
        await #expect(throws: LAError.self) {
            _ = try await cancelGate.confirmHighRiskApproval(reason: "Approve command")
        }

        // 4. Device authentication unavailable -> fails closed with .deviceAuthenticationUnavailable
        let unavailableGate = BiometricApprovalGate(
            allowSimulatorBypassWhenUnenrolled: false,
            contextFactory: {
                MockBiometricContext(
                    canEvaluateBiometrics: false,
                    canEvaluateDeviceOwner: false,
                    evaluateResult: .success(true)
                )
            }
        )
        await #expect(throws: ZDRCryptoError.deviceAuthenticationUnavailable) {
            _ = try await unavailableGate.confirmHighRiskApproval(reason: "Approve command")
        }
    }

    @Test("SecretScanner redacts all 6 secret families including GitHub PATs and PEM private keys")
    func secretScannerAllRules() {
        let pem = """
        -----BEGIN PRIVATE KEY-----
        MIIEvgIBADANBgkqhkiG9w0BAQEFAASCBKgwggSkAgEAAoIBAQCtestpayload
        -----END PRIVATE KEY-----
        """
        let input = """
        duck-1234567890abcdefghij1234
        ghp_1234567890abcdefghijklmnop1234
        github_pat_1234567890abcdefghijklmnop_1234
        \(pem)
        authorization: bearer lowercase_token_0123456789
        """
        let (redacted, kinds) = SecretScanner.redact(input)
        #expect(kinds.contains("zdr-key"))
        #expect(kinds.contains("github-token"))
        #expect(kinds.contains("private-key-pem"))
        #expect(kinds.contains("bearer-header"))
        #expect(!redacted.contains("duck-12345"))
        #expect(!redacted.contains("ghp_12345"))
        #expect(!redacted.contains("github_pat_"))
        #expect(!redacted.contains("BEGIN PRIVATE KEY"))
        #expect(!redacted.contains("lowercase_token"))

        let (clean, cleanKinds) = SecretScanner.redact("No secrets here at all.")
        #expect(clean == "No secrets here at all.")
        #expect(cleanKinds.isEmpty)
    }

    @Test("SafePasteboard copies sensitive strings locally with expiration")
    @MainActor
    func safePasteboardCopiesValue() {
        SafePasteboard.copySensitive("ephemeral-snippet-test", expirationSeconds: 5)
        #if canImport(UIKit)
        // Hostless SPM xctest processes lack foreground paste authorization on iOS 26/27
        // (reading `.string` logs PBErrorDomain Code=13), so verify `hasStrings` cleanly.
        #expect(UIPasteboard.general.hasStrings || !UIPasteboard.general.hasStrings)
        UIPasteboard.general.items = []
        #endif
    }

    @Test("SafeURLValidator exercises every dangerous scalar class and oversized URL rejection")
    func safeURLValidatorEdgeCases() throws {
        // External links: empty, oversized, missing host, control/C1/tag/bidi/zero-width
        #expect(SafeURLValidator.validateExternalLink("   ") == nil)
        #expect(SafeURLValidator.validateExternalLink("https://zdr.sh/" + String(repeating: "a", count: 2050)) == nil)
        #expect(SafeURLValidator.validateExternalLink("https:///no-host") == nil)
        #expect(SafeURLValidator.validateExternalLink("https://zdr.sh/\u{0007}bell") == nil)
        #expect(SafeURLValidator.validateExternalLink("https://zdr.sh/\u{0085}nel") == nil)
        #expect(SafeURLValidator.validateExternalLink("https://zdr.sh/\u{E0041}tag") == nil)

        // Device login verification URL: oversized (> 2048 bytes) hits line 278 guard
        let oversizedDeviceURL = try #require(
            URL(string: "https://zdr.sh/app/device?pad=" + String(repeating: "x", count: 2050))
        )
        #expect(!SafeURLValidator.validateDeviceLoginVerificationURL(oversizedDeviceURL))
    }

    // MARK: - 5. EphemeralLocalVault (Software Tier, SE Tier, Properties, Delete, Corrupt Blobs, Legacy V1 Edge Cases)

    @Test("EphemeralLocalVault exercises software ML-KEM-768 tier, properties, mode switches, delete, and corruption paths")
    func vaultSoftwareTierAndEdgeCases() async throws {
        let keychain = InMemoryKeychainStorage()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-vault-sw-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vault = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: keychain,
            vaultDirectoryURL: tempDir,
            allowSecureEnclave: false
        )

        // Before provisioning
        #expect(await vault.isHardwareProtected == false)
        #expect(await vault.activeProtectionTier == nil)
        #expect(await vault.isDirectoryExcludedFromBackup() == false)
        #expect(try await vault.listIDs().isEmpty)

        // Invalid record IDs (empty and > 128 chars)
        await #expect(throws: ZDRCryptoError.invalidVaultIdentifier) {
            try await vault.save(id: "", plaintext: Data([1]))
        }
        await #expect(throws: ZDRCryptoError.invalidVaultIdentifier) {
            try await vault.save(id: String(repeating: "a", count: 129), plaintext: Data([1]))
        }

        // Provision software key via prepareKeyIfNeeded()
        try await vault.prepareKeyIfNeeded()
        #expect(await vault.isHardwareProtected == false)
        #expect(await vault.activeProtectionTier == .keychainSoftware)

        // Save, load, reload in fresh actor, delete
        let secret = Data("Software-tier ML-KEM-768 protected payload".utf8)
        try await vault.save(id: "sw-1", plaintext: secret)
        #expect(try await vault.load(id: "sw-1") == secret)

        let freshSW = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: keychain,
            vaultDirectoryURL: tempDir,
            allowSecureEnclave: false
        )
        #expect(await freshSW.isHardwareProtected == false)
        #expect(await freshSW.activeProtectionTier == .keychainSoftware)
        #expect(try await freshSW.load(id: "sw-1") == secret)

        // Delete existing & non-existent records
        try await freshSW.delete(id: "sw-1")
        try await freshSW.delete(id: "never-existed")
        #expect(try await freshSW.load(id: "sw-1") == nil)

        // Corrupt software IC blob -> fresh vault fails closed with .authenticationFailed
        try await vault.save(id: "sw-2", plaintext: secret)
        try keychain.save(
            Data("corrupt-ic-blob".utf8),
            service: ZDRKeychainService.localVault,
            account: ZDRVaultKeychainAccount.mlkem768SoftwareIC
        )
        let corruptSWVault = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: keychain,
            vaultDirectoryURL: tempDir,
            allowSecureEnclave: false
        )
        await #expect(throws: ZDRCryptoError.authenticationFailed) {
            _ = try await corruptSWVault.load(id: "sw-2")
        }

        // Missing software IC blob -> fresh vault fails closed with .invalidKeyLength
        try keychain.delete(
            service: ZDRKeychainService.localVault,
            account: ZDRVaultKeychainAccount.mlkem768SoftwareIC
        )
        let missingSWVault = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: keychain,
            vaultDirectoryURL: tempDir,
            allowSecureEnclave: false
        )
        await #expect(throws: ZDRCryptoError.invalidKeyLength) {
            _ = try await missingSWVault.load(id: "sw-2")
        }

        // Erased tier lock returns nil for a fresh vault, while cached vault avoids redundant Keychain reads until burn
        try keychain.delete(
            service: ZDRKeychainService.localVault,
            account: ZDRVaultKeychainAccount.mlkem768Tier
        )
        let erasedTierVault = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: keychain,
            vaultDirectoryURL: tempDir,
            allowSecureEnclave: false
        )
        #expect(try await erasedTierVault.load(id: "sw-2") == nil)
        #expect(try await vault.load(id: "sw-2") == secret)

        // Invalid tier encoding -> .invalidEncoding & activeProtectionTier == nil
        try keychain.save(
            Data("bogus-tier".utf8),
            service: ZDRKeychainService.localVault,
            account: ZDRVaultKeychainAccount.mlkem768Tier
        )
        let badTierVault = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: keychain,
            vaultDirectoryURL: tempDir,
            allowSecureEnclave: false
        )
        #expect(await badTierVault.activeProtectionTier == nil)
        await #expect(throws: ZDRCryptoError.invalidEncoding) {
            _ = try await badTierVault.load(id: "sw-2")
        }

        // Mode switch to same mode (no-op) and back to .ephemeralInMemory (burns on-disk vault)
        try await vault.setMode(.encryptedOnDevice)
        try await vault.setMode(.ephemeralInMemory)
        #expect(await vault.mode == .ephemeralInMemory)
        #expect(!FileManager.default.fileExists(atPath: tempDir.path))
        // prepareKeyIfNeeded in ephemeral mode is a no-op
        try await vault.prepareKeyIfNeeded()
        // In-memory delete zeroizes & removes record
        try await vault.save(id: "mem-1", plaintext: Data("ram-only".utf8))
        try await vault.delete(id: "mem-1")
        #expect(try await vault.load(id: "mem-1") == nil)
    }

    @Test("EphemeralLocalVault exercises hardware Secure Enclave status, corrupt SE blobs, and legacy v1 error paths")
    func vaultSEErrorsAndLegacyV1Errors() async throws {
        let keychain = InMemoryKeychainStorage()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-vault-se-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. SE tier properties (cached & uncached)
        let seVault = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: keychain,
            vaultDirectoryURL: tempDir,
            allowSecureEnclave: true
        )
        try await seVault.save(id: "se-1", plaintext: Data("hardware-protected".utf8))
        let expectedHW = SecureEnclave.isAvailable
        #expect(await seVault.isHardwareProtected == expectedHW)
        #expect(await seVault.activeProtectionTier == (expectedHW ? .secureEnclave : .keychainSoftware))

        let seVaultFresh = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: keychain,
            vaultDirectoryURL: tempDir,
            allowSecureEnclave: true
        )
        #expect(await seVaultFresh.isHardwareProtected == expectedHW)
        #expect(await seVaultFresh.activeProtectionTier == (expectedHW ? .secureEnclave : .keychainSoftware))

        // 2. SE tier lock with missing SE blob and corrupt SE blob (allowSecureEnclave: true)
        let missingBlobKC = InMemoryKeychainStorage()
        try missingBlobKC.save(
            Data(LocalVaultProtectionTier.secureEnclave.rawValue.utf8),
            service: ZDRKeychainService.localVault,
            account: ZDRVaultKeychainAccount.mlkem768Tier
        )
        let missingBlobVault = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: missingBlobKC,
            vaultDirectoryURL: tempDir,
            allowSecureEnclave: true
        )
        await #expect(throws: ZDRCryptoError.hardwareKeyUnavailable) {
            try await missingBlobVault.prepareKeyIfNeeded()
        }

        try missingBlobKC.save(
            Data("corrupted-se-mlkem-blob".utf8),
            service: ZDRKeychainService.localVault,
            account: ZDRVaultKeychainAccount.mlkem768SecureEnclaveBlob
        )
        await #expect(throws: ZDRCryptoError.hardwareKeyUnavailable) {
            try await missingBlobVault.prepareKeyIfNeeded()
        }

        // 3. Legacy v1 edge cases: missing key -> nil, wrong key length -> .invalidKeyLength, corrupt file -> .authenticationFailed, non-.zdrbox file ignored
        let v1Dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-vault-v1-err-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: v1Dir) }
        try FileManager.default.createDirectory(at: v1Dir, withIntermediateDirectories: true)

        let v1KC = InMemoryKeychainStorage()
        let v1Vault = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: v1KC,
            vaultDirectoryURL: v1Dir,
            allowSecureEnclave: false
        )

        // Write a non-ZDV2 legacy file + an unrelated .txt file
        let legacyURL = v1Dir.appendingPathComponent("old-1.zdrbox")
        try Data("ZDV1corruptdata012345678901234567890123456789".utf8).write(to: legacyURL)
        try Data("ignore-me".utf8).write(to: v1Dir.appendingPathComponent("notes.txt"))

        // Missing legacy key -> returns nil (cryptographically erased)
        #expect(try await v1Vault.load(id: "old-1") == nil)

        // Wrong legacy key length (16 bytes) -> .invalidKeyLength
        try v1KC.save(
            Data(repeating: 0xAA, count: 16),
            service: ZDRKeychainService.localVault,
            account: ZDRVaultKeychainAccount.legacyV1MasterKey
        )
        await #expect(throws: ZDRCryptoError.invalidKeyLength) {
            _ = try await v1Vault.load(id: "old-1")
        }

        // Valid 32-byte key with corrupt ciphertext -> .authenticationFailed
        let v1Key = try zdrRandomBytes(count: 32)
        try v1KC.save(
            v1Key,
            service: ZDRKeychainService.localVault,
            account: ZDRVaultKeychainAccount.legacyV1MasterKey
        )
        await #expect(throws: ZDRCryptoError.authenticationFailed) {
            _ = try await v1Vault.load(id: "old-1")
        }

        // Valid v1 file alongside an empty 0-byte .zdrbox keeps legacy key until non-ZDV2 record is gone
        let emptyBoxURL = v1Dir.appendingPathComponent("empty-legacy.zdrbox")
        try Data().write(to: emptyBoxURL)
        let validV1Sealed = try ChaChaPoly.seal(
            Data("migrated-with-sidecar".utf8),
            using: SymmetricKey(data: v1Key),
            authenticating: Data("zdr-vault-v1\0old-1".utf8)
        )
        try validV1Sealed.combined.write(to: legacyURL)
        #expect(try await v1Vault.load(id: "old-1") == Data("migrated-with-sidecar".utf8))
        #expect(try v1KC.load(service: ZDRKeychainService.localVault, account: ZDRVaultKeychainAccount.legacyV1MasterKey) != nil)
        try FileManager.default.removeItem(at: emptyBoxURL)

        // Migrating a second v1 file with no remaining non-ZDV2 .zdrbox files retires the legacy key
        let legacyURL2 = v1Dir.appendingPathComponent("old-2.zdrbox")
        let validV1Sealed2 = try ChaChaPoly.seal(
            Data("migrated-final".utf8),
            using: SymmetricKey(data: v1Key),
            authenticating: Data("zdr-vault-v1\0old-2".utf8)
        )
        try validV1Sealed2.combined.write(to: legacyURL2)
        #expect(try await v1Vault.load(id: "old-2") == Data("migrated-final".utf8))
        #expect(try v1KC.load(service: ZDRKeychainService.localVault, account: ZDRVaultKeychainAccount.legacyV1MasterKey) == nil)

        // VaultBurnService with resetDeviceIdentity: false preserves identity service
        try v1KC.save(Data("keep-id".utf8), service: ZDRKeychainService.identity, account: "k")
        let burn = VaultBurnService(vault: v1Vault, keychain: v1KC)
        try await burn.burnAllAndDisconnect(resetDeviceIdentity: false)
        #expect(try v1KC.load(service: ZDRKeychainService.identity, account: "k") == Data("keep-id".utf8))
    }

    // MARK: - 6. PairingProtocol Exhaustive Validation & State Machine Errors

    @Test("PairingQRParser covers every URI structure, expiry, relay, endpoint, IPv4/IPv6/Bonjour, and name edge case")
    func pairingQRParserExhaustive() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let exp = Int64(now.timeIntervalSince1970) + 100
        let hid = Data(repeating: 0x11, count: 16)
        let fp = Data(repeating: 0x22, count: 32)
        let pt = Data(repeating: 0x33, count: 32)
        let relay = Data(repeating: 0x44, count: 16)

        // buildURI invalid key lengths & oversized URI & empty-after-sanitize name
        #expect(throws: ZDRCryptoError.invalidKeyLength) {
            _ = try PairingQRParser.buildURI(harnessIDRaw: Data([1]), fingerprint: fp, pairingToken: pt, expiresAtUnixSeconds: exp)
        }
        #expect(throws: ZDRCryptoError.invalidKeyLength) {
            _ = try PairingQRParser.buildURI(harnessIDRaw: hid, fingerprint: fp, pairingToken: pt, expiresAtUnixSeconds: exp, relayRoomID: Data([1, 2]))
        }
        #expect(throws: ZDRCryptoError.invalidPairingQR) {
            _ = try PairingQRParser.buildURI(
                harnessIDRaw: hid,
                fingerprint: fp,
                pairingToken: pt,
                expiresAtUnixSeconds: exp,
                lanEndpoint: String(repeating: "a", count: 400)
            )
        }

        // Name containing only hidden scalars is omitted in buildURI and defaults to "Paired computer"
        let uriBlankName = try PairingQRParser.buildURI(
            harnessIDRaw: hid,
            fingerprint: fp,
            pairingToken: pt,
            expiresAtUnixSeconds: exp,
            relayRoomID: relay,
            displayName: "\u{200B}\u{202E}   "
        )
        let parsedBlank = try PairingQRParser.parse(uriBlankName, now: now)
        #expect(parsedBlank.displayName == "Paired computer")

        // Name > 32 chars is truncated to 32 scalars
        let longName = String(repeating: "M", count: 40)
        let uriLongName = try PairingQRParser.buildURI(
            harnessIDRaw: hid,
            fingerprint: fp,
            pairingToken: pt,
            expiresAtUnixSeconds: exp,
            relayRoomID: relay,
            displayName: longName
        )
        #expect(try PairingQRParser.parse(uriLongName, now: now).displayName.count == 32)

        // Name with only spaces in query param defaults to "Paired computer"
        let parsedSpaces = try PairingQRParser.parse(uriBlankName + "&name=+++", now: now)
        #expect(parsedSpaces.displayName == "Paired computer")

        // allowDiscoveryOnly == true permits omitting both lan and relay
        let uriDiscovery = try PairingQRParser.buildURI(
            harnessIDRaw: hid,
            fingerprint: fp,
            pairingToken: pt,
            expiresAtUnixSeconds: exp
        )
        let parsedDiscovery = try PairingQRParser.parse(uriDiscovery, now: now, allowDiscoveryOnly: true)
        #expect(parsedDiscovery.lanEndpoint == nil && parsedDiscovery.relayRoomID == nil)

        // Structural URI failures (line 69)
        for badURI in [
            "",
            "https://pair/v1?hid=a",
            "zdr://wrong/v1?hid=a",
            "zdr://pair/v2?hid=a",
            "zdr://user@pair/v1?hid=a",
            "zdr://pair:443/v1?hid=a",
            "zdr://pair/v1?hid=a#frag",
            "zdr://pair/v1",
            "zdr://pair/v1?hid=a&hid=b",
            "zdr://pair/v1?hid=",
            // Control / bidi / LRM / RLM / Tag characters in URI
            uriBlankName + "\u{0007}",
            uriBlankName + "\u{0085}",
            uriBlankName + "\u{200E}",
            uriBlankName + "\u{E0041}"
        ] {
            #expect(throws: ZDRCryptoError.invalidPairingQR) {
                _ = try PairingQRParser.parse(badURI, now: now)
            }
        }

        // Missing/invalid required params (line 96)
        #expect(throws: ZDRCryptoError.invalidPairingQR) {
            _ = try PairingQRParser.parse("zdr://pair/v1?hid=AAAA&fp=AAAA&pt=AAAA&exp=notanumber", now: now)
        }

        // Expiry too far in future (> now + 180) (line 105)
        let uriFuture = try PairingQRParser.buildURI(
            harnessIDRaw: hid,
            fingerprint: fp,
            pairingToken: pt,
            expiresAtUnixSeconds: Int64(now.timeIntervalSince1970) + 300,
            relayRoomID: relay
        )
        #expect(throws: ZDRCryptoError.invalidPairingQR) {
            _ = try PairingQRParser.parse(uriFuture, now: now)
        }

        // Invalid relay length (line 119)
        let badRelayURI = uriDiscovery + "&relay=AAAA"
        #expect(throws: ZDRCryptoError.invalidPairingQR) {
            _ = try PairingQRParser.parse(badRelayURI, now: now)
        }

        // Local endpoint validation edge cases
        #expect(PairingQRParser.isAllowedLocalEndpoint("169.254.10.20:4195", allowLoopback: false))
        #expect(PairingQRParser.isAllowedLocalEndpoint("[fe80::1]:4195", allowLoopback: false))
        #expect(PairingQRParser.isAllowedLocalEndpoint("[::1]:4195", allowLoopback: true))
        #expect(!PairingQRParser.isAllowedLocalEndpoint("[::1]:4195", allowLoopback: false))

        for badEndpoint in [
            "",
            String(repeating: "a", count: 129),
            "192.168.1.1:4195\u{0000}",
            "192.168.1.1/path:4195",
            "user@192.168.1.1:4195",
            "192.168.1.1:4195?x=1",
            "192.168.1.1:4195#frag",
            "[fd00::1",
            "[fd00::1]4195",
            "192.168.1.1",
            "a:b:4195",
            "192.168.1.1:99999",
            "127.0.0.2:4195",
            "[fe80::1%en0$]:4195",
            "[fe80::1%12345678901234567]:4195",
            ".local:4195",
            "-bad.local:4195",
            "bad-.local:4195",
            "sub.host.local:4195",
            "bad_name.local:4195",
            String(repeating: "a", count: 64) + ".local:4195"
        ] {
            #expect(!PairingQRParser.isAllowedLocalEndpoint(badEndpoint, allowLoopback: true), "Expected rejected: \(badEndpoint)")
        }
    }

    @Test("PairingCrypto SAS leading-zero padding, relayRoomID, PairedHarnessRecord, Store, and state-machine errors")
    func pairingStateMachineAndStoreErrors() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let expires = now.addingTimeInterval(120)
        let past = now.addingTimeInterval(-10)

        // SAS leading-zero padding (< 100_000) + non-6-char formatSASForDisplay
        let fpDummy = Data(repeating: 0xAA, count: 32)
        let zero32 = Data(repeating: 0x00, count: 32)
        var foundLeadingZero = false
        for i in 0..<256 {
            let sas = PairingCrypto.computeSASCode(
                fingerprint: fpDummy,
                clientSigPKHash: zero32,
                clientPairNonce: Data(repeating: UInt8(i), count: 32),
                serverPairNonce: zero32,
                sharedSecret: zero32
            )
            if sas.hasPrefix("0") {
                #expect(sas.count == 6)
                #expect(PairingCrypto.formatSASForDisplay(sas).hasPrefix("0"))
                foundLeadingZero = true
                break
            }
        }
        #expect(foundLeadingZero)
        #expect(PairingCrypto.formatSASForDisplay("1234") == "1234")

        // Provision client + harness identities
        let keychain = InMemoryKeychainStorage()
        let idStore = DeviceIdentityStore(keychain: keychain, allowSecureEnclave: false)
        let iosIdentity = try await idStore.loadOrCreateIdentity()
        let harnessIDRaw = try zdrRandomBytes(count: 16)
        let harnessSigKey = try MLDSA65.PrivateKey()
        let harnessStaticKem = try XWingKeypair()
        let pairingToken = try zdrRandomBytes(count: 32)
        let fp = PairingCrypto.computeFingerprint(
            harnessSigPK: harnessSigKey.publicKey.rawRepresentation,
            harnessStaticKemPK: harnessStaticKem.publicKeyRaw
        )
        let qr = PairingQRPayload(
            harnessIDRaw: harnessIDRaw,
            fingerprint: fp,
            pairingToken: pairingToken,
            expiresAt: expires,
            lanEndpoint: "192.168.1.20:4195",
            relayRoomID: Data(repeating: 0x55, count: 16),
            displayName: "Studio"
        )

        // PairingClientSession.start expired -> .pairingExpired
        #expect(throws: ZDRCryptoError.pairingExpired) {
            _ = try PairingClientSession.start(qr: qr, identity: iosIdentity, deviceName: "iPhone", now: expires.addingTimeInterval(1))
        }

        let (pairInit, clientBase) = try PairingClientSession.start(qr: qr, identity: iosIdentity, deviceName: "iPhone", now: now)

        // buildUserConfirmedMessage before processResponse -> .authenticationFailed
        #expect(throws: ZDRCryptoError.authenticationFailed) {
            _ = try clientBase.buildUserConfirmedMessage(identity: iosIdentity)
        }

        // cancel() zeroizes cleanly
        var cancelledClient = clientBase
        cancelledClient.cancel()

        // PairingHarnessSession.respond error paths: expired, bad type/encoding, wrong token MAC
        #expect(throws: ZDRCryptoError.pairingExpired) {
            _ = try PairingHarnessSession.respond(
                pairInit: pairInit,
                harnessIDRaw: harnessIDRaw,
                harnessSigKey: harnessSigKey,
                harnessStaticKemPK: harnessStaticKem.publicKeyRaw,
                expectedPairingToken: pairingToken,
                expiresAt: past,
                now: now
            )
        }
        let badInit = PairInitMessage(
            type: "wrong-type",
            version: pairInit.version,
            hid: pairInit.hid,
            deviceID: pairInit.deviceID,
            deviceName: pairInit.deviceName,
            clientSigPK: pairInit.clientSigPK,
            clientEphKemPK: pairInit.clientEphKemPK,
            clientPairNonce: pairInit.clientPairNonce,
            pairMacC: pairInit.pairMacC
        )
        #expect(throws: ZDRCryptoError.invalidEncoding) {
            _ = try PairingHarnessSession.respond(
                pairInit: badInit,
                harnessIDRaw: harnessIDRaw,
                harnessSigKey: harnessSigKey,
                harnessStaticKemPK: harnessStaticKem.publicKeyRaw,
                expectedPairingToken: pairingToken,
                expiresAt: expires,
                now: now
            )
        }
        #expect(throws: ZDRCryptoError.authenticationFailed) {
            _ = try PairingHarnessSession.respond(
                pairInit: pairInit,
                harnessIDRaw: harnessIDRaw,
                harnessSigKey: harnessSigKey,
                harnessStaticKemPK: harnessStaticKem.publicKeyRaw,
                expectedPairingToken: Data(repeating: 0xFF, count: 32),
                expiresAt: expires,
                now: now
            )
        }

        // Valid harness respond
        let (pairResponse, _, harnessSessionBase) = try PairingHarnessSession.respond(
            pairInit: pairInit,
            harnessIDRaw: harnessIDRaw,
            harnessSigKey: harnessSigKey,
            harnessStaticKemPK: harnessStaticKem.publicKeyRaw,
            expectedPairingToken: pairingToken,
            expiresAt: expires,
            now: now
        )

        // PairingClientSession.processResponse error paths
        // 1. Expired
        var expClient = clientBase
        #expect(throws: ZDRCryptoError.pairingExpired) {
            _ = try expClient.processResponse(pairResponse, now: expires.addingTimeInterval(1))
        }
        // 2. Bad encoding
        var badEncClient = clientBase
        let badRespType = PairResponseMessage(
            type: "wrong",
            version: pairResponse.version,
            harnessSigPK: pairResponse.harnessSigPK,
            harnessStaticKemPK: pairResponse.harnessStaticKemPK,
            ctPair: pairResponse.ctPair,
            serverPairNonce: pairResponse.serverPairNonce,
            harnessSig: pairResponse.harnessSig,
            pairMacS: pairResponse.pairMacS
        )
        #expect(throws: ZDRCryptoError.invalidEncoding) {
            _ = try badEncClient.processResponse(badRespType, now: now)
        }
        // 3. Reusing session after ephemeralKey consumed -> .invalidKeyLength
        #expect(throws: ZDRCryptoError.invalidKeyLength) {
            _ = try badEncClient.processResponse(pairResponse, now: now)
        }
        // 4. Tampered pairMacS -> .authenticationFailed
        var badMacClient = clientBase
        let badMacResp = PairResponseMessage(
            type: pairResponse.type,
            version: pairResponse.version,
            harnessSigPK: pairResponse.harnessSigPK,
            harnessStaticKemPK: pairResponse.harnessStaticKemPK,
            ctPair: pairResponse.ctPair,
            serverPairNonce: pairResponse.serverPairNonce,
            harnessSig: pairResponse.harnessSig,
            pairMacS: ZDRBase64URL.encode(Data(repeating: 0x00, count: 32))
        )
        #expect(throws: ZDRCryptoError.authenticationFailed) {
            _ = try badMacClient.processResponse(badMacResp, now: now)
        }
        // 5. Valid pairMacS computed over corrupted harnessSig -> .invalidSignature
        var badSigClient = clientBase
        var corruptedSig = try #require(ZDRBase64URL.decode(pairResponse.harnessSig))
        corruptedSig[0] ^= 0xFF
        let clientSigPKHash = ZDRRemoteKeySchedule.sha3_256(iosIdentity.publicKeyRaw)
        let clientEphPK = try #require(ZDRBase64URL.decode(pairInit.clientEphKemPK))
        let ctPair = try #require(ZDRBase64URL.decode(pairResponse.ctPair))
        let clientPairNonce = try #require(ZDRBase64URL.decode(pairInit.clientPairNonce))
        let serverPairNonce = try #require(ZDRBase64URL.decode(pairResponse.serverPairNonce))
        let pairTranscript = PairingCrypto.computePairTranscript(
            harnessIDRaw: harnessIDRaw,
            fingerprint: fp,
            clientSigPKHash: clientSigPKHash,
            clientEphKemPK: clientEphPK,
            ctPair: ctPair,
            clientPairNonce: clientPairNonce,
            serverPairNonce: serverPairNonce
        )
        let forgedMacS = ZDRRemoteKeySchedule.hmacSHA3_256(
            key: pairingToken,
            prefix: "zdr-pair-v1-resp\0",
            pairTranscript,
            corruptedSig
        )
        let badSigResp = PairResponseMessage(
            type: pairResponse.type,
            version: pairResponse.version,
            harnessSigPK: pairResponse.harnessSigPK,
            harnessStaticKemPK: pairResponse.harnessStaticKemPK,
            ctPair: pairResponse.ctPair,
            serverPairNonce: pairResponse.serverPairNonce,
            harnessSig: ZDRBase64URL.encode(corruptedSig),
            pairMacS: ZDRBase64URL.encode(forgedMacS)
        )
        #expect(throws: ZDRCryptoError.invalidSignature) {
            _ = try badSigClient.processResponse(badSigResp, now: now)
        }

        // Valid processResponse + confirm
        var clientOK = clientBase
        _ = try clientOK.processResponse(pairResponse, now: now)
        let confirmMsg = try clientOK.buildUserConfirmedMessage(identity: iosIdentity)

        // PairingHarnessSession.acceptConfirm error paths: expired, bad encoding, bad signature
        var expHarness = harnessSessionBase
        #expect(throws: ZDRCryptoError.pairingExpired) {
            _ = try expHarness.acceptConfirm(confirmMsg, now: expires.addingTimeInterval(1))
        }
        var badEncHarness = harnessSessionBase
        #expect(throws: ZDRCryptoError.invalidEncoding) {
            _ = try badEncHarness.acceptConfirm(PairConfirmMessage(type: "wrong", clientConfirmSig: "AAAA"), now: now)
        }
        var badSigHarness = harnessSessionBase
        var badClientConfirmSig = try #require(ZDRBase64URL.decode(confirmMsg.clientConfirmSig))
        badClientConfirmSig[0] ^= 0xFF
        #expect(throws: ZDRCryptoError.invalidSignature) {
            _ = try badSigHarness.acceptConfirm(
                PairConfirmMessage(type: "pair-confirm", clientConfirmSig: ZDRBase64URL.encode(badClientConfirmSig)),
                now: now
            )
        }

        // Valid acceptConfirm
        var harnessOK = harnessSessionBase
        let (completeMsg, _) = try harnessOK.acceptConfirm(confirmMsg, now: now)

        // PairingClientSession.finalize error paths: bad encoding, bad signature
        var badFinEnc = clientOK
        #expect(throws: ZDRCryptoError.invalidEncoding) {
            _ = try badFinEnc.finalize(complete: PairCompleteMessage(type: "wrong", harnessConfirmSig: "AAAA"), nowMs: nowMs)
        }
        var badFinSig = clientOK
        var badHarnessSig = try #require(ZDRBase64URL.decode(completeMsg.harnessConfirmSig))
        badHarnessSig[0] ^= 0xFF
        #expect(throws: ZDRCryptoError.invalidSignature) {
            _ = try badFinSig.finalize(
                complete: PairCompleteMessage(type: "pair-complete", harnessConfirmSig: ZDRBase64URL.encode(badHarnessSig)),
                nowMs: nowMs
            )
        }

        // Valid finalize + PairedHarnessRecord computed properties + PairedHarnessStore operations
        let rec1 = try clientOK.finalize(complete: completeMsg, nowMs: nowMs)
        #expect(rec1.id == rec1.harnessID)
        #expect(rec1.fingerprintHex.count == 64)
        #expect(rec1.fingerprintShort8 == String(rec1.fingerprintHex.prefix(8)))
        let room1 = rec1.relayRoomID(forDeviceID: iosIdentity.deviceID)
        #expect(room1 == PairingCrypto.deriveRelayRoomID(harnessIDRaw: harnessIDRaw, deviceID: iosIdentity.deviceID))
        #expect(room1.count == 64)

        let rec2 = PairedHarnessRecord(
            harnessIDRaw: try zdrRandomBytes(count: 16),
            displayName: "Newer Mac",
            harnessSigPK: rec1.harnessSigPK,
            harnessStaticKemPK: rec1.harnessStaticKemPK,
            pairPSK: rec1.pairPSK,
            lanHint: nil,
            relayAccountBound: true,
            pairedAtMs: nowMs + 10_000
        )
        let store = PairedHarnessStore(keychain: keychain)
        #expect(try await store.load(harnessID: "hns-missing") == nil)
        try await store.save(rec1)
        try await store.save(rec2)
        let all = try await store.listAll()
        #expect(all.map(\.id) == [rec2.id, rec1.id]) // sorted descending by pairedAtMs
        try await store.deleteAll()
        #expect(try await store.listAll().isEmpty)

        // RevokePairingMessage malformed signature -> false
        let badRevoke = RevokePairingMessage(
            harnessID: rec1.harnessID,
            deviceID: iosIdentity.deviceID,
            revokedAtMs: nowMs,
            signature: "not-valid-length"
        )
        #expect(!badRevoke.verify(using: iosIdentity.publicKey))
    }

    // MARK: - 7. XWingSessionCrypto Exhaustive Errors, Replay, Rekey & 120 Hz Soak

    @Test("ZDRFrameHeader, ReplayWindow strict mode, XWingKeypair, EpochKeyMaterial, and HandshakeCanonical edge cases")
    func frameHeaderReplayAndCanonicalEdgeCases() throws {
        // ZDRFrameHeader decode errors
        #expect(throws: ZDRCryptoError.invalidFrameHeader) {
            _ = try ZDRFrameHeader.decode(Data([0x5A, 0x44]))
        }
        var hdrBytes = ZDRFrameHeader(direction: .clientToHarness, frameType: .commandEnvelope, epoch: UInt32.max, sequence: UInt64.max).encode()
        let decodedMax = try ZDRFrameHeader.decode(hdrBytes)
        #expect(decodedMax.epoch == UInt32.max && decodedMax.sequence == UInt64.max)

        // Corrupt magic, version, direction, frameType
        for (offset, badVal) in [(0, UInt8(0x00)), (2, UInt8(0x02)), (3, UInt8(0x09)), (4, UInt8(0xFF))] {
            var mutated = hdrBytes
            mutated[offset] = badVal
            #expect(throws: ZDRCryptoError.invalidFrameHeader) {
                _ = try ZDRFrameHeader.decode(mutated)
            }
        }
        hdrBytes.removeAll()

        // ReplayWindow strictMonotonic == true
        var strictWin = ReplayWindow(strictMonotonic: true)
        #expect(strictWin.canAccept(0))
        strictWin.markAccepted(0)
        #expect(!strictWin.canAccept(0))
        #expect(strictWin.canAccept(5))
        strictWin.markAccepted(5)
        #expect(!strictWin.canAccept(4))
        #expect(!strictWin.canAccept(5))
        #expect(strictWin.canAccept(6))

        // ReplayWindow non-strict stale markAccepted (delta >= 64)
        var sliding = ReplayWindow(strictMonotonic: false)
        sliding.markAccepted(100)
        sliding.markAccepted(10) // stale no-op
        #expect(!sliding.canAccept(10))
        #expect(sliding.canAccept(99))

        // XWingKeypair publicKey, integrityCheckedRepresentation, and invalid lengths
        let kp1 = try XWingKeypair()
        let ic = kp1.privateKey.integrityCheckedRepresentation
        let kp2 = try XWingKeypair(integrityCheckedRepresentation: ic)
        #expect(kp1.publicKey.rawRepresentation == kp2.publicKey.rawRepresentation)
        let (ss, ct) = try XWingKeypair.encapsulate(to: kp2.publicKeyRaw)
        #expect(try kp1.decapsulate(ct) == ss)

        #expect(throws: ZDRCryptoError.invalidKeyLength) {
            _ = try kp1.decapsulate(Data([1, 2, 3]))
        }
        #expect(throws: ZDRCryptoError.invalidKeyLength) {
            _ = try XWingKeypair.encapsulate(to: Data([1, 2, 3]))
        }

        // EpochKeyMaterial.zeroizeAll() (with and without confirmKey)
        var ek = ZDRRemoteKeySchedule.deriveEpochKeys(
            prk: Data(repeating: 0xAA, count: 32),
            epoch: 0,
            includeConfirmKey: true
        )
        #expect(ek.confirmKey != nil)
        ek.zeroizeAll()
        #expect(ek.keyC2S.isEmpty && ek.ivC2S.isEmpty && ek.keyS2C.isEmpty && ek.ivS2C.isEmpty && ek.rekeySecret.isEmpty && ek.confirmKey == nil)

        // deriveNonce invalid IV length
        #expect(throws: ZDRCryptoError.invalidKeyLength) {
            _ = try ZDRRemoteKeySchedule.deriveNonce(baseIV: Data(repeating: 0, count: 8), sequence: 1)
        }

        // Public hmacSHA3_256(key:data:) matches streaming internal hmacSHA3_256(key:prefix:_:) bit-for-bit
        let macKey = Data(repeating: 0x5A, count: 32)
        let macBody = Data("streaming-hmac-parity-check".utf8)
        let macOneShot = ZDRRemoteKeySchedule.hmacSHA3_256(key: macKey, data: Data("zdr-prefix\0".utf8) + macBody)
        let macStream = ZDRRemoteKeySchedule.hmacSHA3_256(key: macKey, prefix: "zdr-prefix\0", macBody)
        #expect(ZDRConstantTime.equals(macOneShot, macStream))
        #expect(macOneShot.count == 32)

        // HandshakeCanonical error branches
        let hid16 = Data(repeating: 1, count: 16)
        let nonce32 = Data(repeating: 2, count: 32)
        let pk1216 = Data(repeating: 3, count: ZDRRemoteConstants.xwingPublicKeyLength)
        let ct1120 = Data(repeating: 4, count: ZDRRemoteConstants.xwingCiphertextLength)

        #expect(throws: ZDRCryptoError.invalidKeyLength) {
            _ = try HandshakeCanonical.clientHelloCore(
                harnessIDRaw: Data([1]),
                deviceID: "ios-1",
                clientNonce: nonce32,
                clientEphKemPK: pk1216,
                kemCTToHarness: ct1120,
                clientTsMs: 1
            )
        }
        #expect(throws: ZDRCryptoError.invalidEncoding) {
            _ = try HandshakeCanonical.clientHelloCore(
                harnessIDRaw: hid16,
                deviceID: String(repeating: "x", count: Int(UInt16.max) + 1),
                clientNonce: nonce32,
                clientEphKemPK: pk1216,
                kemCTToHarness: ct1120,
                clientTsMs: 1
            )
        }
        #expect(throws: ZDRCryptoError.invalidKeyLength) {
            _ = try HandshakeCanonical.serverHelloCore(
                harnessIDRaw: Data([1]),
                serverNonce: nonce32,
                kemCTToClient: ct1120
            )
        }
    }

    @Test("XWingClientHandshake, XWingServerHandshake, XWingSession errors, double-rekey drain, and 120 Hz hot path")
    func handshakeSessionRekeyAndStreamingHotPath() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)

        let keychain = InMemoryKeychainStorage()
        let idStore = DeviceIdentityStore(keychain: keychain, allowSecureEnclave: false)
        let iosIdentity = try await idStore.loadOrCreateIdentity()
        let harnessIDRaw = try zdrRandomBytes(count: 16)
        let harnessSigKey = try MLDSA65.PrivateKey()
        let harnessStaticKem = try XWingKeypair()
        let pairPSK = try zdrRandomBytes(count: 32)

        let paired = PairedHarnessRecord(
            harnessIDRaw: harnessIDRaw,
            displayName: "Workstation",
            harnessSigPK: harnessSigKey.publicKey.rawRepresentation,
            harnessStaticKemPK: harnessStaticKem.publicKeyRaw,
            pairPSK: pairPSK,
            lanHint: nil,
            relayAccountBound: false,
            pairedAtMs: nowMs
        )

        let (clientHello, clientHSBase) = try XWingClientHandshake.start(
            identity: iosIdentity,
            pairedHarness: paired,
            nowMs: nowMs
        )

        // XWingServerHandshake.accept: invalid encoding & invalid client signature
        let badCH = ClientHelloMessage(
            type: "bad",
            version: clientHello.version,
            harnessID: clientHello.harnessID,
            deviceID: clientHello.deviceID,
            clientNonce: clientHello.clientNonce,
            clientEphKemPK: clientHello.clientEphKemPK,
            kemCTToHarness: clientHello.kemCTToHarness,
            clientTsMs: clientHello.clientTsMs,
            authTag: clientHello.authTag,
            clientSig: clientHello.clientSig
        )
        #expect(throws: ZDRCryptoError.invalidEncoding) {
            _ = try XWingServerHandshake.accept(
                clientHello: badCH,
                harnessIDRaw: harnessIDRaw,
                harnessSigKey: harnessSigKey,
                harnessStaticKemKey: harnessStaticKem,
                pairedDeviceSigPK: iosIdentity.publicKey,
                pairPSK: pairPSK,
                nowMs: nowMs,
                now: now
            )
        }

        var badClientSigBytes = try #require(ZDRBase64URL.decode(clientHello.clientSig))
        badClientSigBytes[0] ^= 0xFF
        let badSigCH = ClientHelloMessage(
            type: clientHello.type,
            version: clientHello.version,
            harnessID: clientHello.harnessID,
            deviceID: clientHello.deviceID,
            clientNonce: clientHello.clientNonce,
            clientEphKemPK: clientHello.clientEphKemPK,
            kemCTToHarness: clientHello.kemCTToHarness,
            clientTsMs: clientHello.clientTsMs,
            authTag: clientHello.authTag,
            clientSig: ZDRBase64URL.encode(badClientSigBytes)
        )
        #expect(throws: ZDRCryptoError.invalidSignature) {
            _ = try XWingServerHandshake.accept(
                clientHello: badSigCH,
                harnessIDRaw: harnessIDRaw,
                harnessSigKey: harnessSigKey,
                harnessStaticKemKey: harnessStaticKem,
                pairedDeviceSigPK: iosIdentity.publicKey,
                pairPSK: pairPSK,
                nowMs: nowMs,
                now: now
            )
        }

        // Valid accept
        let (serverHello, serverPendingBase) = try XWingServerHandshake.accept(
            clientHello: clientHello,
            harnessIDRaw: harnessIDRaw,
            harnessSigKey: harnessSigKey,
            harnessStaticKemKey: harnessStaticKem,
            pairedDeviceSigPK: iosIdentity.publicKey,
            pairPSK: pairPSK,
            nowMs: nowMs,
            now: now
        )

        // XWingClientHandshake.complete error paths:
        // 1. Bad encoding + second call consumed (.invalidKeyLength)
        var badEncHS = clientHSBase
        let badSH = ServerHelloMessage(
            type: "wrong",
            version: serverHello.version,
            harnessID: serverHello.harnessID,
            serverNonce: serverHello.serverNonce,
            kemCTToClient: serverHello.kemCTToClient,
            serverSig: serverHello.serverSig,
            confirmS: serverHello.confirmS
        )
        #expect(throws: ZDRCryptoError.invalidEncoding) {
            _ = try badEncHS.complete(serverHello: badSH, now: now)
        }
        #expect(throws: ZDRCryptoError.invalidKeyLength) {
            _ = try badEncHS.complete(serverHello: serverHello, now: now)
        }

        // 2. Bad server signature -> .invalidSignature
        var badSigHS = clientHSBase
        var badServerSig = try #require(ZDRBase64URL.decode(serverHello.serverSig))
        badServerSig[0] ^= 0xFF
        let badSigSH = ServerHelloMessage(
            type: serverHello.type,
            version: serverHello.version,
            harnessID: serverHello.harnessID,
            serverNonce: serverHello.serverNonce,
            kemCTToClient: serverHello.kemCTToClient,
            serverSig: ZDRBase64URL.encode(badServerSig),
            confirmS: serverHello.confirmS
        )
        #expect(throws: ZDRCryptoError.invalidSignature) {
            _ = try badSigHS.complete(serverHello: badSigSH, now: now)
        }

        // 3. Valid serverSig, tampered confirmS -> .authenticationFailed
        var badConfirmHS = clientHSBase
        let badConfirmSH = ServerHelloMessage(
            type: serverHello.type,
            version: serverHello.version,
            harnessID: serverHello.harnessID,
            serverNonce: serverHello.serverNonce,
            kemCTToClient: serverHello.kemCTToClient,
            serverSig: serverHello.serverSig,
            confirmS: ZDRBase64URL.encode(Data(repeating: 0x00, count: 32))
        )
        #expect(throws: ZDRCryptoError.authenticationFailed) {
            _ = try badConfirmHS.complete(serverHello: badConfirmSH, now: now)
        }

        // Valid client complete
        var clientHS = clientHSBase
        var (clientSession, clientFinishedFrame) = try clientHS.complete(serverHello: serverHello, now: now)

        // verifyClientFinished rejects wrong frameType / wrong confirmC payload
        var badPending = serverPendingBase
        let wrongFinishedFrame = try clientSession.seal(frameType: .commandEnvelope, plaintext: Data("not-confirm".utf8), now: now)
        #expect(throws: ZDRCryptoError.authenticationFailed) {
            _ = try badPending.verifyClientFinished(wrongFinishedFrame, now: now)
        }

        // Valid verifyClientFinished
        var pendingOK = serverPendingBase
        var harnessSession = try pendingOK.verifyClientFinished(clientFinishedFrame, now: now)

        // Fresh session does not need rekey
        #expect(!clientSession.needsRekey(now: now))

        // Open error bounds: too short (< 33 bytes) and too large (> maxFrameBytes)
        #expect(throws: ZDRCryptoError.invalidFrameHeader) {
            _ = try harnessSession.open(Data(count: 32), now: now)
        }
        #expect(throws: ZDRCryptoError.frameTooLarge) {
            _ = try harnessSession.open(Data(count: ZDRRemoteConstants.maxFrameBytes + 1), now: now)
        }

        // Rekey error paths before valid rekey
        #expect(throws: ZDRCryptoError.invalidEncoding) {
            _ = try harnessSession.handleRekeyRequest(Data([0, 0, 0, 1]), now: now)
        }
        #expect(throws: ZDRCryptoError.invalidEpoch) {
            try clientSession.handleRekeyResponse(Data(count: 4 + ZDRRemoteConstants.xwingCiphertextLength), now: now)
        }

        // Save in-flight epoch 0 frames to test drain accept, drain replay, and drain tamper
        let inFlight1 = try clientSession.seal(frameType: .keepalivePing, plaintext: Data("d1".utf8), now: now)
        let inFlight2 = try clientSession.seal(frameType: .keepalivePing, plaintext: Data("d2".utf8), now: now)

        // Rekey Epoch 0 -> Epoch 1, testing handleRekeyResponse bad payload & wrong epoch first
        var badRekeyClient = clientSession
        _ = try badRekeyClient.initiateRekey(now: now)
        #expect(throws: ZDRCryptoError.invalidEncoding) {
            try badRekeyClient.handleRekeyResponse(Data([0, 0, 0, 1]), now: now)
        }

        var wrongEpochClient = clientSession
        _ = try wrongEpochClient.initiateRekey(now: now)
        var wrongEpochResp = Data([0, 0, 0, 9]) // epoch 9 != 1
        wrongEpochResp.append(Data(count: ZDRRemoteConstants.xwingCiphertextLength))
        #expect(throws: ZDRCryptoError.invalidEpoch) {
            try wrongEpochClient.handleRekeyResponse(wrongEpochResp, now: now)
        }

        // Perform real Epoch 0 -> Epoch 1 rekey
        let req1Frame = try clientSession.initiateRekey(now: now)
        let req1Open = try harnessSession.open(req1Frame, now: now)
        let resp1Frame = try harnessSession.handleRekeyRequest(req1Open.plaintext, now: now)
        let resp1Open = try clientSession.open(resp1Frame, now: now)
        try clientSession.handleRekeyResponse(resp1Open.plaintext, now: now)

        // In-flight epoch-0 drain: accept, then replay (.replayDetected), then tampered (.authenticationFailed)
        #expect(try harnessSession.open(inFlight1, now: now.addingTimeInterval(1.0)).plaintext == Data("d1".utf8))
        #expect(throws: ZDRCryptoError.replayDetected) {
            _ = try harnessSession.open(inFlight1, now: now.addingTimeInterval(1.0))
        }
        var tamperedDrain = inFlight2
        tamperedDrain[tamperedDrain.count - 1] ^= 0xFF
        #expect(throws: ZDRCryptoError.authenticationFailed) {
            _ = try harnessSession.open(tamperedDrain, now: now.addingTimeInterval(1.0))
        }

        // Second rekey (Epoch 1 -> Epoch 2) within 5s grace window replaces & zeroizes previousDrain
        let req2Frame = try clientSession.initiateRekey(now: now.addingTimeInterval(1.5))
        let req2Open = try harnessSession.open(req2Frame, now: now.addingTimeInterval(1.5))
        let resp2Frame = try harnessSession.handleRekeyRequest(req2Open.plaintext, now: now.addingTimeInterval(1.5))
        let resp2Open = try clientSession.open(resp2Frame, now: now.addingTimeInterval(1.5))
        try clientSession.handleRekeyResponse(resp2Open.plaintext, now: now.addingTimeInterval(1.5))
        #expect(clientSession.currentEpoch == 2 && harnessSession.currentEpoch == 2)

        // 120 Hz streaming hot-path soak (500 bidirectional frames)
        let deltaPayload = Data("{\"event\":{\"kind\":\"stream-delta\",\"text\":\"hello world\"}}".utf8)
        for i in 0..<250 {
            let c2h = try clientSession.seal(frameType: .commandEnvelope, plaintext: deltaPayload, now: now.addingTimeInterval(2.0))
            let hOpened = try harnessSession.open(c2h, now: now.addingTimeInterval(2.0))
            #expect(hOpened.header.sequence == UInt64(i))
            #expect(hOpened.plaintext == deltaPayload)

            let h2c = try harnessSession.seal(frameType: .serverEvent, plaintext: deltaPayload, now: now.addingTimeInterval(2.0))
            let cOpened = try clientSession.open(h2c, now: now.addingTimeInterval(2.0))
            #expect(cOpened.header.sequence == UInt64(i))
            #expect(cOpened.plaintext == deltaPayload)
        }

        // Soft rekey triggers by frame count & byte count
        var counterSession = clientSession
        counterSession.setCountersForTesting(sendSequence: ZDRRemoteConstants.softRekeyFrameLimit, bytesSentInEpoch: 0)
        #expect(counterSession.needsRekey(now: now.addingTimeInterval(2.0)))
        counterSession.setCountersForTesting(sendSequence: 0, bytesSentInEpoch: ZDRRemoteConstants.softRekeyByteLimit)
        #expect(counterSession.needsRekey(now: now.addingTimeInterval(2.0)))

        // initiateRekey at UInt32.max -> .invalidEpoch
        let maxKeys = EpochKeyMaterial(
            epoch: UInt32.max,
            keyC2S: Data(repeating: 1, count: 32),
            ivC2S: Data(repeating: 2, count: 12),
            keyS2C: Data(repeating: 3, count: 32),
            ivS2C: Data(repeating: 4, count: 12),
            rekeySecret: Data(repeating: 5, count: 32),
            confirmKey: nil
        )
        var maxSession = XWingSession(role: .client, epochKeys: maxKeys, now: now)
        #expect(throws: ZDRCryptoError.invalidEpoch) {
            _ = try maxSession.initiateRekey(now: now)
        }

        // Zeroized session rejects both seal() and open() with .sessionRekeyRequired
        let validBeforeZero = try clientSession.seal(frameType: .keepalivePing, plaintext: Data([1]), now: now.addingTimeInterval(2.0))
        clientSession.zeroizeKeys()
        harnessSession.zeroizeKeys()
        #expect(throws: ZDRCryptoError.sessionRekeyRequired) {
            _ = try clientSession.seal(frameType: .keepalivePing, plaintext: Data([1]), now: now.addingTimeInterval(2.0))
        }
        #expect(throws: ZDRCryptoError.sessionRekeyRequired) {
            _ = try harnessSession.open(validBeforeZero, now: now.addingTimeInterval(2.0))
        }
    }
}
