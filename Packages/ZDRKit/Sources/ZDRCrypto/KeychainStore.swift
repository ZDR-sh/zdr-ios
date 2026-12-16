import Foundation
import Security

/// Canonical non-synced Keychain service namespaces used by ZDR iOS.
public enum ZDRKeychainService: Sendable {
    public static let identity = "sh.zdr.ios.identity"
    public static let pairedHarnesses = "sh.zdr.ios.paired-harnesses"
    public static let cloudCredentials = "sh.zdr.ios.cloud-credentials"
    public static let localVault = "sh.zdr.ios.local-vault"
    public static let loopbackCredentials = "sh.zdr.ios.loopback"
    public static let adminSession = "sh.zdr.ios.admin-session"
}

/// Canonical Keychain account names inside `ZDRKeychainService.localVault`.
public enum ZDRVaultKeychainAccount: Sendable {
    public static let mlkem768Tier = "vault-mlkem768-tier"
    public static let mlkem768SecureEnclaveBlob = "vault-mlkem768-se-blob"
    public static let mlkem768SoftwareIC = "vault-mlkem768-sw-ic"
    public static let legacyV1MasterKey = "vault-master-key"
}

/// Abstraction over device-local, non-synced Keychain storage for testability.
public protocol KeychainStorage: Sendable {
    func save(_ data: Data, service: String, account: String) throws
    func load(service: String, account: String) throws -> Data?
    func delete(service: String, account: String) throws
    func listAccounts(service: String) throws -> [String]
    func deleteAll(service: String) throws
}

internal struct KeychainSecItemBackend: Sendable {
    let add: @Sendable (CFDictionary) -> OSStatus
    let copyMatching: @Sendable (CFDictionary, UnsafeMutablePointer<CFTypeRef?>) -> OSStatus
    let update: @Sendable (CFDictionary, CFDictionary) -> OSStatus
    let delete: @Sendable (CFDictionary) -> OSStatus

    static let system = KeychainSecItemBackend(
        add: { SecItemAdd($0, nil) },
        copyMatching: { SecItemCopyMatching($0, $1) },
        update: { SecItemUpdate($0, $1) },
        delete: { SecItemDelete($0) }
    )
}

/// Production iOS Keychain wrapper strictly enforcing:
/// - `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`
/// - `kSecAttrSynchronizable = kCFBooleanFalse` (zero iCloud Keychain sync)
public final class SystemKeychainStorage: KeychainStorage, Sendable {
    private let backend: KeychainSecItemBackend

    public convenience init() {
        self.init(backend: .system)
    }

    internal init(backend: KeychainSecItemBackend) {
        self.backend = backend
    }

    public func save(_ data: Data, service: String, account: String) throws {
        let addQuery: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrSynchronizable: kCFBooleanFalse as Any,
            kSecValueData: data
        ]

        let addStatus = backend.add(addQuery as CFDictionary)
        if addStatus == errSecSuccess {
            return
        }

        if addStatus == errSecDuplicateItem {
            let matchQuery: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: service,
                kSecAttrAccount: account,
                kSecAttrSynchronizable: kCFBooleanFalse as Any
            ]
            let updateAttrs: [CFString: Any] = [
                kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                kSecValueData: data
            ]
            let updateStatus = backend.update(matchQuery as CFDictionary, updateAttrs as CFDictionary)
            guard updateStatus == errSecSuccess else {
                throw ZDRCryptoError.keychainFailure(status: updateStatus)
            }
            return
        }

        throw ZDRCryptoError.keychainFailure(status: addStatus)
    }

    public func load(service: String, account: String) throws -> Data? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecAttrSynchronizable: kCFBooleanFalse as Any,
            kSecMatchLimit: kSecMatchLimitOne,
            kSecReturnData: kCFBooleanTrue as Any
        ]

        var result: CFTypeRef?
        let status = backend.copyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw ZDRCryptoError.keychainFailure(status: status)
        }
        return result as? Data
    }

    public func delete(service: String, account: String) throws {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecAttrSynchronizable: kCFBooleanFalse as Any
        ]
        let status = backend.delete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ZDRCryptoError.keychainFailure(status: status)
        }
    }

    public func listAccounts(service: String) throws -> [String] {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrSynchronizable: kCFBooleanFalse as Any,
            kSecMatchLimit: kSecMatchLimitAll,
            kSecReturnAttributes: kCFBooleanTrue as Any,
            kSecReturnData: kCFBooleanFalse as Any
        ]

        var result: CFTypeRef?
        let status = backend.copyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return []
        }
        guard status == errSecSuccess else {
            throw ZDRCryptoError.keychainFailure(status: status)
        }

        let items = (result as? [[String: Any]]) ?? []
        let accountKey = kSecAttrAccount as String
        return items.compactMap { $0[accountKey] as? String }.sorted()
    }

    public func deleteAll(service: String) throws {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrSynchronizable: kCFBooleanFalse as Any
        ]
        let status = backend.delete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ZDRCryptoError.keychainFailure(status: status)
        }
    }
}

/// Thread-safe in-memory Keychain double for deterministic unit testing and Simulator previews.
public final class InMemoryKeychainStorage: KeychainStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var store: [String: [String: Data]] = [:]

    public init() {}

    public func save(_ data: Data, service: String, account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        var serviceMap = store[service] ?? [:]
        if var previous = serviceMap.removeValue(forKey: account) {
            zeroize(&previous)
        }
        serviceMap[account] = data
        store[service] = serviceMap
    }

    public func load(service: String, account: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return store[service]?[account]
    }

    public func delete(service: String, account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        if var old = store[service]?.removeValue(forKey: account) {
            zeroize(&old)
        }
    }

    public func listAccounts(service: String) throws -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return Array((store[service] ?? [:]).keys).sorted()
    }

    public func deleteAll(service: String) throws {
        lock.lock()
        defer { lock.unlock() }
        if var entries = store.removeValue(forKey: service) {
            for key in entries.keys {
                if var val = entries.removeValue(forKey: key) {
                    zeroize(&val)
                }
            }
        }
    }
}
