import CryptoKit
import Foundation

/// On-device Zero-Data-Retention storage mode.
/// Defaults to `.ephemeralInMemory` (zero bytes written to disk).
public enum ZDRStorageMode: String, Codable, Sendable, Equatable {
    case ephemeralInMemory = "ephemeral-in-memory"
    case encryptedOnDevice = "encrypted-on-device"
}

/// Zero-Data-Retention local store supporting RAM-only ephemeral operation by default
/// and opt-in authenticated on-device encryption excluded from iCloud backups.
public actor EphemeralLocalVault {
    private static let masterKeyAccount = "vault-master-key"
    private static let fileExtension = "zdrbox"

    public private(set) var mode: ZDRStorageMode
    private let keychain: any KeychainStorage
    private let vaultDirectoryURL: URL
    private let fileManager: FileManager
    private var memoryRecords: [String: Data] = [:]

    public init(
        mode: ZDRStorageMode = .ephemeralInMemory,
        keychain: any KeychainStorage = SystemKeychainStorage(),
        vaultDirectoryURL: URL? = nil
    ) {
        self.mode = mode
        self.keychain = keychain
        self.fileManager = FileManager.default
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

    /// Switches storage mode. Moving back to `.ephemeralInMemory` immediately burns on-disk data and key.
    public func setMode(_ newMode: ZDRStorageMode) throws {
        guard newMode != mode else { return }
        if newMode == .ephemeralInMemory {
            try burnOnDiskVaultOnly()
        }
        mode = newMode
    }

    public func save(id: String, plaintext: Data) throws {
        try validateRecordID(id)
        switch mode {
        case .ephemeralInMemory:
            memoryRecords[id] = plaintext

        case .encryptedOnDevice:
            try ensureProtectedDirectory()
            var keyData = try loadOrCreateMasterKey()
            defer { zeroize(&keyData) }

            let aad = Data("zdr-vault-v1\0\(id)".utf8)
            let sealed = try ChaChaPoly.seal(
                plaintext,
                using: SymmetricKey(data: keyData),
                authenticating: aad
            )
            let fileURL = recordFileURL(for: id)
            try sealed.combined.write(to: fileURL, options: [.atomic, .completeFileProtection])
            try excludeFromBackup(fileURL)
        }
    }

    public func load(id: String) throws -> Data? {
        try validateRecordID(id)
        switch mode {
        case .ephemeralInMemory:
            return memoryRecords[id]

        case .encryptedOnDevice:
            let fileURL = recordFileURL(for: id)
            guard fileManager.fileExists(atPath: fileURL.path) else {
                return nil
            }
            guard var keyData = try keychain.load(
                service: ZDRKeychainService.localVault,
                account: Self.masterKeyAccount
            ) else {
                // Master key was burned -> ciphertext is cryptographically erased.
                return nil
            }
            defer { zeroize(&keyData) }

            let combined = try Data(contentsOf: fileURL)
            let box = try ChaChaPoly.SealedBox(combined: combined)
            let aad = Data("zdr-vault-v1\0\(id)".utf8)
            do {
                return try ChaChaPoly.open(
                    box,
                    using: SymmetricKey(data: keyData),
                    authenticating: aad
                )
            } catch {
                throw ZDRCryptoError.authenticationFailed
            }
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
                .map { $0.deletingPathExtension().lastPathComponent }
                .sorted()
        }
    }

    public func delete(id: String) throws {
        try validateRecordID(id)
        if var mem = memoryRecords.removeValue(forKey: id) {
            zeroize(&mem)
        }
        let fileURL = recordFileURL(for: id)
        if fileManager.fileExists(atPath: fileURL.path) {
            try fileManager.removeItem(at: fileURL)
        }
    }

    /// Instant one-tap Burn / Clear All:
    /// 1. Zeroes all in-memory buffers.
    /// 2. Deletes Keychain master key FIRST (instant cryptographic erasure).
    /// 3. Removes on-disk directory.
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
        recordFileURL(for: id)
    }

    // MARK: - Helpers

    private func burnOnDiskVaultOnly() throws {
        // Cryptographic erasure FIRST: destroy master key before removing files.
        try keychain.delete(service: ZDRKeychainService.localVault, account: Self.masterKeyAccount)
        if fileManager.fileExists(atPath: vaultDirectoryURL.path) {
            try fileManager.removeItem(at: vaultDirectoryURL)
        }
    }

    private func loadOrCreateMasterKey() throws -> Data {
        if let existing = try keychain.load(
            service: ZDRKeychainService.localVault,
            account: Self.masterKeyAccount
        ), existing.count == 32 {
            return existing
        }
        let key = try zdrRandomBytes(count: 32)
        try keychain.save(
            key,
            service: ZDRKeychainService.localVault,
            account: Self.masterKeyAccount
        )
        return key
    }

    private func ensureProtectedDirectory() throws {
        if !fileManager.fileExists(atPath: vaultDirectoryURL.path) {
            try fileManager.createDirectory(
                at: vaultDirectoryURL,
                withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete]
            )
        }
        try excludeFromBackup(vaultDirectoryURL)
    }

    private func excludeFromBackup(_ url: URL) throws {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try mutableURL.setResourceValues(values)
    }

    private func recordFileURL(for id: String) -> URL {
        vaultDirectoryURL.appendingPathComponent("\(id).\(Self.fileExtension)", isDirectory: false)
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
        if resetDeviceIdentity {
            try keychain.deleteAll(service: ZDRKeychainService.identity)
        }
        URLCache.shared.removeAllCachedResponses()
    }
}
