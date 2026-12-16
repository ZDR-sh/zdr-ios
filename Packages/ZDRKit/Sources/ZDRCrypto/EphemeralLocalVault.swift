import CryptoKit
import Foundation
import Security

/// On-device Zero-Data-Retention storage mode.
/// Defaults to `.encryptedOnDevice` using per-record post-quantum key encapsulation.
public enum ZDRStorageMode: String, Codable, Sendable, Equatable {
    case ephemeralInMemory = "ephemeral-in-memory"
    case encryptedOnDevice = "encrypted-on-device"
}

/// Recorded protection tier for the on-device encrypted vault's key encapsulation private key.
/// Once provisioned as `.secureEnclave`, loading fails closed and never downgrades silently.
public enum LocalVaultProtectionTier: String, Codable, Sendable, Equatable {
    case secureEnclave = "secure-enclave"
    case keychainSoftware = "keychain-software"
}

/// Zero-Data-Retention local vault storing conversations encrypted on-device by default
/// using Vault Format v2 (`"ZDV2"`) with device-bound ML-KEM-768 encapsulation
/// (`SecureEnclave.MLKEM768.PrivateKey` on hardware, Keychain-sealed `MLKEM768.PrivateKey` fallback),
/// per-record HKDF-SHA3-256 + ChaCha20-Poly1305 AEAD, `NSFileProtectionComplete`,
/// iCloud backup exclusion, and O(1) cryptographic Burn.
public actor EphemeralLocalVault {
    private static let v2Magic = Data("ZDV2".utf8)
    private static let v1Magic = Data("ZDV1".utf8)
    private static let v2InfoPrefix = Data("zdr-vault-v2-record\0".utf8)
    private static let mlkem768CiphertextLength = 1_088
    private static let minChaChaCombinedLength = 12 + 16
    private static let fileExtension = "zdrbox"

    private enum VaultKEMKey: Sendable {
        case secureEnclave(SecureEnclave.MLKEM768.PrivateKey)
        case software(MLKEM768.PrivateKey)

        var tier: LocalVaultProtectionTier {
            switch self {
            case .secureEnclave: return .secureEnclave
            case .software: return .keychainSoftware
            }
        }

        var publicKey: MLKEM768.PublicKey {
            switch self {
            case .secureEnclave(let key): return key.publicKey
            case .software(let key): return key.publicKey
            }
        }

        func decapsulate(_ encapsulated: Data) throws -> SymmetricKey {
            switch self {
            case .secureEnclave(let key):
                return try key.decapsulate(encapsulated)
            case .software(let key):
                return try key.decapsulate(encapsulated)
            }
        }
    }

    public private(set) var mode: ZDRStorageMode
    private let keychain: any KeychainStorage
    private let vaultDirectoryURL: URL
    private let fileManager: FileManager
    private let allowSecureEnclave: Bool
    private var memoryRecords: [String: Data] = [:]
    private var cachedKEMKey: VaultKEMKey?
    private var directoryProtected = false
    private var remainingV1RecordIDs: Set<String>?

    public init(
        mode: ZDRStorageMode = .encryptedOnDevice,
        keychain: any KeychainStorage = SystemKeychainStorage(),
        vaultDirectoryURL: URL? = nil,
        allowSecureEnclave: Bool = true
    ) {
        self.mode = mode
        self.keychain = keychain
        self.fileManager = FileManager.default
        self.allowSecureEnclave = allowSecureEnclave
        if let vaultDirectoryURL {
            self.vaultDirectoryURL = vaultDirectoryURL
        } else {
            let appSupport = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first ?? FileManager.default.temporaryDirectory
            self.vaultDirectoryURL = appSupport.appendingPathComponent("ZDRLocalVault", isDirectory: true)
        }
    }

    /// True when the active vault key protection tier is backed by iPhone Secure Enclave hardware.
    public var isHardwareProtected: Bool {
        if let cachedKEMKey {
            return cachedKEMKey.tier == .secureEnclave
        }
        if let tier = recordedProtectionTier() {
            return tier == .secureEnclave && allowSecureEnclave && SecureEnclave.isAvailable
        }
        return false
    }

    /// Active or recorded protection tier for the local encrypted vault, if provisioned.
    public var activeProtectionTier: LocalVaultProtectionTier? {
        if let cachedKEMKey {
            return cachedKEMKey.tier
        }
        return recordedProtectionTier()
    }

    /// Ensures the vault's ML-KEM-768 keypair is provisioned or loaded when operating on disk.
    public func prepareKeyIfNeeded() throws {
        guard mode == .encryptedOnDevice else { return }
        _ = try loadOrCreateKEMKey()
    }

    /// Switches storage mode. Moving back to `.ephemeralInMemory` immediately burns on-disk data and keys.
    /// Moving from `.ephemeralInMemory` to `.encryptedOnDevice` zeroizes and clears in-memory records.
    public func setMode(_ newMode: ZDRStorageMode) throws {
        guard newMode != mode else { return }
        if newMode == .ephemeralInMemory {
            try burnOnDiskVaultOnly()
        } else if mode == .ephemeralInMemory && newMode == .encryptedOnDevice {
            for key in Array(memoryRecords.keys) {
                if var value = memoryRecords.removeValue(forKey: key) {
                    zeroize(&value)
                }
            }
        }
        mode = newMode
    }

    public func save(id: String, plaintext: Data) throws {
        try validateRecordID(id)
        switch mode {
        case .ephemeralInMemory:
            if var old = memoryRecords.removeValue(forKey: id) {
                zeroize(&old)
            }
            memoryRecords[id] = plaintext

        case .encryptedOnDevice:
            try saveV2(id: id, plaintext: plaintext)
            remainingV1RecordIDs?.remove(id)
        }
    }

    public func contains(id: String) throws -> Bool {
        let fileURL = try safeRecordFileURL(for: id)
        switch mode {
        case .ephemeralInMemory:
            return memoryRecords[id] != nil
        case .encryptedOnDevice:
            return fileManager.fileExists(atPath: fileURL.path)
        }
    }

    public func load(id: String) throws -> Data? {
        let fileURL = try safeRecordFileURL(for: id)
        switch mode {
        case .ephemeralInMemory:
            return memoryRecords[id]

        case .encryptedOnDevice:
            guard fileManager.fileExists(atPath: fileURL.path) else {
                return nil
            }
            let fileData = try Data(contentsOf: fileURL)
            if fileData.starts(with: Self.v2Magic) {
                return try openV2Record(id: id, fileData: fileData)
            }
            return try openAndMigrateV1Record(id: id, fileData: fileData)
        }
    }

    public func listIDs() throws -> [String] {
        switch mode {
        case .ephemeralInMemory:
            return Array(memoryRecords.keys).sorted()

        case .encryptedOnDevice:
            guard fileManager.fileExists(atPath: vaultDirectoryURL.path) else {
                return []
            }
            let items = try fileManager.contentsOfDirectory(
                at: vaultDirectoryURL,
                includingPropertiesForKeys: nil
            )
            return items
                .filter { $0.pathExtension == Self.fileExtension }
                .compactMap { url -> String? in
                    let stem = url.deletingPathExtension().lastPathComponent
                    return (try? validateRecordID(stem)) != nil ? stem : nil
                }
                .sorted()
        }
    }

    public func delete(id: String) throws {
        let fileURL = try safeRecordFileURL(for: id)
        if var mem = memoryRecords.removeValue(forKey: id) {
            zeroize(&mem)
        }
        if fileManager.fileExists(atPath: fileURL.path) {
            try fileManager.removeItem(at: fileURL)
        }
        remainingV1RecordIDs?.remove(id)
    }

    /// Instant O(1) cryptographic Burn:
    /// 1. Zeroes all in-memory buffers.
    /// 2. Deletes ML-KEM-768 Keychain blobs, tier lock, and legacy v1 master key FIRST.
    /// 3. Removes on-disk encrypted vault directory.
    /// 4. Flushes `URLCache.shared`.
    public func burnAll() throws {
        for key in Array(memoryRecords.keys) {
            if var value = memoryRecords.removeValue(forKey: key) {
                zeroize(&value)
            }
        }
        try burnOnDiskVaultOnly()
        URLCache.shared.removeAllCachedResponses()
    }

    public func isDirectoryExcludedFromBackup() -> Bool {
        guard fileManager.fileExists(atPath: vaultDirectoryURL.path) else {
            return false
        }
        let values = try? vaultDirectoryURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        return values?.isExcludedFromBackup == true
    }

    public func recordURLForTesting(id: String) -> URL {
        if let safe = try? safeRecordFileURL(for: id) {
            return safe
        }
        let hashHex = SHA3_256.hash(data: Data(id.utf8)).withUnsafeBytes { raw in
            ZDRHex.encode(UnsafeRawBufferPointer(rebasing: raw.prefix(16)))
        }
        return vaultDirectoryURL
            .standardizedFileURL
            .appendingPathComponent("invalid-\(hashHex).\(Self.fileExtension)", isDirectory: false)
    }

    // MARK: - Vault Format v2 ("ZDV2") Per-Record PQC Encapsulation

    private func saveV2(id: String, plaintext: Data) throws {
        try ensureProtectedDirectory()
        let kemKey = try loadOrCreateKEMKey()

        let encap = try kemKey.publicKey.encapsulate()
        guard encap.encapsulated.count == Self.mlkem768CiphertextLength else {
            throw ZDRCryptoError.invalidKeyLength
        }

        let idUTF8 = Data(id.utf8)
        let idHash = Data(SHA3_256.hash(data: idUTF8))
        let aeadKey = Self.deriveRecordAEADKey(
            sharedSecret: encap.sharedSecret,
            idUTF8: idUTF8,
            idHash: idHash
        )

        let headerLength = 6 + encap.encapsulated.count
        var buffer = Data(
            capacity: headerLength + max(idHash.count, Self.minChaChaCombinedLength + plaintext.count)
        )
        var encapLenBE = UInt16(encap.encapsulated.count).bigEndian
        buffer.append(Self.v2Magic)
        withUnsafeBytes(of: &encapLenBE) { buffer.append(contentsOf: $0) }
        buffer.append(encap.encapsulated)
        buffer.append(idHash)

        let sealed = try ChaChaPoly.seal(
            plaintext,
            using: aeadKey,
            authenticating: buffer
        )

        // Reuse the header bytes in-place: strip the AAD idHash suffix and append the AEAD payload.
        buffer.removeLast(idHash.count)
        buffer.append(sealed.combined)

        let fileURL = try safeRecordFileURL(for: id)
        try buffer.write(to: fileURL, options: [.atomic, .completeFileProtection])
        try excludeFromBackup(fileURL)
    }

    private func openV2Record(id: String, fileData: Data) throws -> Data? {
        guard fileData.count >= 6 + Self.mlkem768CiphertextLength + Self.minChaChaCombinedLength else {
            throw ZDRCryptoError.authenticationFailed
        }

        let base = fileData.startIndex
        let encapLen = Int(UInt16(fileData[base + 4]) << 8 | UInt16(fileData[base + 5]))
        guard encapLen == Self.mlkem768CiphertextLength else {
            throw ZDRCryptoError.authenticationFailed
        }

        guard let kemKey = try loadExistingKEMKey() else {
            // Vault key was burned -> ciphertext is cryptographically erased.
            return nil
        }

        let encapStart = fileData.index(base, offsetBy: 6)
        let headerEnd = fileData.index(base, offsetBy: 6 + encapLen)
        let headerSlice = fileData[base..<headerEnd]
        let encapSlice = fileData[encapStart..<headerEnd]
        let combinedSlice = fileData[headerEnd..<fileData.endIndex]

        let sharedSecret: SymmetricKey
        do {
            sharedSecret = try kemKey.decapsulate(encapSlice)
        } catch {
            throw ZDRCryptoError.authenticationFailed
        }

        let idUTF8 = Data(id.utf8)
        let idHash = Data(SHA3_256.hash(data: idUTF8))
        let aeadKey = Self.deriveRecordAEADKey(
            sharedSecret: sharedSecret,
            idUTF8: idUTF8,
            idHash: idHash
        )

        var aad = Data(capacity: 6 + encapLen + idHash.count)
        aad.append(headerSlice)
        aad.append(idHash)

        do {
            let box = try ChaChaPoly.SealedBox(combined: combinedSlice)
            return try ChaChaPoly.open(box, using: aeadKey, authenticating: aad)
        } catch {
            throw ZDRCryptoError.authenticationFailed
        }
    }

    private static func deriveRecordAEADKey(
        sharedSecret: SymmetricKey,
        idUTF8: Data,
        idHash: Data
    ) -> SymmetricKey {
        var info = Data(capacity: v2InfoPrefix.count + idUTF8.count)
        info.append(v2InfoPrefix)
        info.append(idUTF8)
        return HKDF<SHA3_256>.deriveKey(
            inputKeyMaterial: sharedSecret,
            salt: idHash,
            info: info,
            outputByteCount: 32
        )
    }

    // MARK: - Legacy Vault Format v1 Backwards-Compatible Migration

    private func openAndMigrateV1Record(id: String, fileData: Data) throws -> Data? {
        guard var legacyKey = try keychain.load(
            service: ZDRKeychainService.localVault,
            account: ZDRVaultKeychainAccount.legacyV1MasterKey
        ) else {
            // Legacy v1 master key was burned -> ciphertext is cryptographically erased.
            return nil
        }
        defer { zeroize(&legacyKey) }

        guard legacyKey.count == 32 else {
            throw ZDRCryptoError.invalidKeyLength
        }

        let combined: Data
        if fileData.starts(with: Self.v1Magic) {
            combined = fileData.dropFirst(Self.v1Magic.count)
        } else {
            combined = fileData
        }

        let aad = Data("zdr-vault-v1\0\(id)".utf8)
        let plaintext: Data
        do {
            let box = try ChaChaPoly.SealedBox(combined: combined)
            plaintext = try ChaChaPoly.open(
                box,
                using: SymmetricKey(data: legacyKey),
                authenticating: aad
            )
        } catch {
            throw ZDRCryptoError.authenticationFailed
        }

        // Transparently re-encrypt record into Vault Format v2 ("ZDV2").
        try saveV2(id: id, plaintext: plaintext)
        cleanupLegacyKeyIfMigrationComplete(migratedID: id)
        return plaintext
    }

    private func cleanupLegacyKeyIfMigrationComplete(migratedID: String) {
        if var remaining = remainingV1RecordIDs, remaining.remove(migratedID) != nil {
            if remaining.isEmpty {
                remainingV1RecordIDs = nil
                try? keychain.delete(
                    service: ZDRKeychainService.localVault,
                    account: ZDRVaultKeychainAccount.legacyV1MasterKey
                )
            } else {
                remainingV1RecordIDs = remaining
            }
            return
        }

        guard fileManager.fileExists(atPath: vaultDirectoryURL.path),
              let items = try? fileManager.contentsOfDirectory(
                  at: vaultDirectoryURL,
                  includingPropertiesForKeys: nil
              ) else {
            return
        }
        var remaining: Set<String> = []
        for url in items {
            guard url.pathExtension == Self.fileExtension else {
                continue
            }
            let stem = url.deletingPathExtension().lastPathComponent
            if stem == migratedID {
                continue
            }
            let prefix: Data? = {
                guard let handle = try? FileHandle(forReadingFrom: url) else {
                    return nil
                }
                defer { try? handle.close() }
                return try? handle.read(upToCount: Self.v2Magic.count)
            }()
            if prefix != Self.v2Magic {
                remaining.insert(stem)
            }
        }
        if remaining.isEmpty {
            remainingV1RecordIDs = nil
            try? keychain.delete(
                service: ZDRKeychainService.localVault,
                account: ZDRVaultKeychainAccount.legacyV1MasterKey
            )
        } else {
            remainingV1RecordIDs = remaining
        }
    }

    // MARK: - Persistent Device-Bound ML-KEM-768 Key Provisioning & Anti-Downgrade Lock

    private func recordedProtectionTier() -> LocalVaultProtectionTier? {
        guard let tierData = try? keychain.load(
            service: ZDRKeychainService.localVault,
            account: ZDRVaultKeychainAccount.mlkem768Tier
        ),
              let raw = String(data: tierData, encoding: .utf8) else {
            return nil
        }
        return LocalVaultProtectionTier(rawValue: raw)
    }

    private func loadExistingKEMKey() throws -> VaultKEMKey? {
        if let cachedKEMKey {
            return cachedKEMKey
        }

        guard let tierData = try keychain.load(
            service: ZDRKeychainService.localVault,
            account: ZDRVaultKeychainAccount.mlkem768Tier
        ) else {
            return nil
        }

        guard let tierRaw = String(data: tierData, encoding: .utf8),
              let recordedTier = LocalVaultProtectionTier(rawValue: tierRaw) else {
            cachedKEMKey = nil
            throw ZDRCryptoError.invalidEncoding
        }

        switch recordedTier {
        case .secureEnclave:
            // Fail-closed anti-downgrade invariant: once provisioned on Secure Enclave,
            // NEVER silently downgrade to software on hardware unavailability or load failure.
            guard allowSecureEnclave && SecureEnclave.isAvailable else {
                cachedKEMKey = nil
                throw ZDRCryptoError.hardwareKeyUnavailable
            }
            guard let blob = try keychain.load(
                service: ZDRKeychainService.localVault,
                account: ZDRVaultKeychainAccount.mlkem768SecureEnclaveBlob
            ) else {
                cachedKEMKey = nil
                throw ZDRCryptoError.hardwareKeyUnavailable
            }
            do {
                let seKey = try SecureEnclave.MLKEM768.PrivateKey(dataRepresentation: blob)
                let loaded = VaultKEMKey.secureEnclave(seKey)
                cachedKEMKey = loaded
                return loaded
            } catch {
                cachedKEMKey = nil
                throw ZDRCryptoError.hardwareKeyUnavailable
            }

        case .keychainSoftware:
            guard var icBlob = try keychain.load(
                service: ZDRKeychainService.localVault,
                account: ZDRVaultKeychainAccount.mlkem768SoftwareIC
            ) else {
                cachedKEMKey = nil
                throw ZDRCryptoError.invalidKeyLength
            }
            defer { zeroize(&icBlob) }
            do {
                let swKey = try MLKEM768.PrivateKey(integrityCheckedRepresentation: icBlob)
                let loaded = VaultKEMKey.software(swKey)
                cachedKEMKey = loaded
                return loaded
            } catch {
                cachedKEMKey = nil
                throw ZDRCryptoError.authenticationFailed
            }
        }
    }

    private func loadOrCreateKEMKey() throws -> VaultKEMKey {
        if let existing = try loadExistingKEMKey() {
            return existing
        }

        // Initial provisioning: prefer hardware Secure Enclave ML-KEM-768.
        if allowSecureEnclave && SecureEnclave.isAvailable {
            var cfError: Unmanaged<CFError>?
            if let acl = SecAccessControlCreateWithFlags(
                kCFAllocatorDefault,
                kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                [],
                &cfError
            ),
               let seKey = try? SecureEnclave.MLKEM768.PrivateKey(accessControl: acl) {
                try keychain.save(
                    seKey.dataRepresentation,
                    service: ZDRKeychainService.localVault,
                    account: ZDRVaultKeychainAccount.mlkem768SecureEnclaveBlob
                )
                try keychain.save(
                    Data(LocalVaultProtectionTier.secureEnclave.rawValue.utf8),
                    service: ZDRKeychainService.localVault,
                    account: ZDRVaultKeychainAccount.mlkem768Tier
                )
                let provisioned = VaultKEMKey.secureEnclave(seKey)
                cachedKEMKey = provisioned
                return provisioned
            }
        }

        // Simulator or non-SEP fallback: Keychain-sealed ML-KEM-768 integrityCheckedRepresentation.
        let swKey = try MLKEM768.PrivateKey()
        var icBlob = swKey.integrityCheckedRepresentation
        defer { zeroize(&icBlob) }
        try keychain.save(
            icBlob,
            service: ZDRKeychainService.localVault,
            account: ZDRVaultKeychainAccount.mlkem768SoftwareIC
        )
        try keychain.save(
            Data(LocalVaultProtectionTier.keychainSoftware.rawValue.utf8),
            service: ZDRKeychainService.localVault,
            account: ZDRVaultKeychainAccount.mlkem768Tier
        )
        let provisioned = VaultKEMKey.software(swKey)
        cachedKEMKey = provisioned
        return provisioned
    }

    // MARK: - Helpers

    private func burnOnDiskVaultOnly() throws {
        cachedKEMKey = nil
        directoryProtected = false
        remainingV1RecordIDs = nil
        // Cryptographic erasure FIRST: delete tier lock BEFORE ML-KEM-768 key blobs so a partial
        // failure can never leave a dangling tier marker that bricks the vault with `.hardwareKeyUnavailable`.
        try keychain.delete(
            service: ZDRKeychainService.localVault,
            account: ZDRVaultKeychainAccount.mlkem768Tier
        )
        try keychain.delete(
            service: ZDRKeychainService.localVault,
            account: ZDRVaultKeychainAccount.mlkem768SecureEnclaveBlob
        )
        try keychain.delete(
            service: ZDRKeychainService.localVault,
            account: ZDRVaultKeychainAccount.mlkem768SoftwareIC
        )
        try keychain.delete(
            service: ZDRKeychainService.localVault,
            account: ZDRVaultKeychainAccount.legacyV1MasterKey
        )
        try keychain.deleteAll(service: ZDRKeychainService.localVault)

        if fileManager.fileExists(atPath: vaultDirectoryURL.path) {
            try fileManager.removeItem(at: vaultDirectoryURL)
        }
    }

    private func ensureProtectedDirectory() throws {
        if directoryProtected && fileManager.fileExists(atPath: vaultDirectoryURL.path) {
            return
        }
        directoryProtected = false
        if !fileManager.fileExists(atPath: vaultDirectoryURL.path) {
            try fileManager.createDirectory(
                at: vaultDirectoryURL,
                withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete]
            )
        } else {
            try fileManager.setAttributes(
                [.protectionKey: FileProtectionType.complete],
                ofItemAtPath: vaultDirectoryURL.path
            )
        }
        try excludeFromBackup(vaultDirectoryURL)
        directoryProtected = true
    }

    private func excludeFromBackup(_ url: URL) throws {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try mutableURL.setResourceValues(values)
    }

    private func safeRecordFileURL(for id: String) throws -> URL {
        try validateRecordID(id)
        return try Self.resolveContainedFileURL(
            in: vaultDirectoryURL,
            filename: "\(id).\(Self.fileExtension)"
        )
    }

    internal static func resolveContainedFileURL(in vaultDirectoryURL: URL, filename: String) throws -> URL {
        let canonicalVaultDir = vaultDirectoryURL.standardizedFileURL
        let candidate = canonicalVaultDir
            .appendingPathComponent(filename, isDirectory: false)
            .standardizedFileURL
        guard candidate.deletingLastPathComponent().path == canonicalVaultDir.path,
              candidate.lastPathComponent == filename
        else {
            throw ZDRCryptoError.invalidVaultIdentifier
        }
        return candidate
    }

    private func validateRecordID(_ id: String) throws {
        guard !id.isEmpty, id.count <= 128 else {
            throw ZDRCryptoError.invalidVaultIdentifier
        }
        let valid = id.utf8.allSatisfy { b in
            (b >= 0x41 && b <= 0x5A) ||
            (b >= 0x61 && b <= 0x7A) ||
            (b >= 0x30 && b <= 0x39) ||
            b == 0x2D || b == 0x5F
        }
        guard valid else {
            throw ZDRCryptoError.invalidVaultIdentifier
        }
    }
}

/// High-level burn orchestrator wiping local vault, paired harnesses (optional), and credentials (optional).
public actor VaultBurnService {
    private let vault: EphemeralLocalVault
    private let keychain: any KeychainStorage

    public init(
        vault: EphemeralLocalVault,
        keychain: any KeychainStorage = SystemKeychainStorage()
    ) {
        self.vault = vault
        self.keychain = keychain
    }

    /// Wipes all local conversation data and caches while keeping paired devices & account signed in.
    public func burnLocalSessions() async throws {
        try await vault.burnAll()
    }

    /// Full burn: wipes local vault, deletes paired harness records, cloud API key, and loopback tokens.
    public func burnAllAndDisconnect(resetDeviceIdentity: Bool = false) async throws {
        try await vault.burnAll()
        try keychain.deleteAll(service: ZDRKeychainService.pairedHarnesses)
        try keychain.deleteAll(service: ZDRKeychainService.cloudCredentials)
        try keychain.deleteAll(service: ZDRKeychainService.loopbackCredentials)
        try keychain.deleteAll(service: ZDRKeychainService.adminSession)
        if resetDeviceIdentity {
            try keychain.deleteAll(service: ZDRKeychainService.identity)
        }
        URLCache.shared.removeAllCachedResponses()
    }
}
