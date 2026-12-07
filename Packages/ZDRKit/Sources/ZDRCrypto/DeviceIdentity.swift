import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// Recorded protection tier for the device's ML-DSA-65 signing identity.
/// Once provisioned as `.secureEnclave`, loading fails closed and never downgrades silently.
public enum DeviceIdentityTier: String, Codable, Sendable, Equatable {
    case secureEnclave = "secure-enclave"
    case keychainSoftware = "keychain-software"
}

/// Abstract signing identity backed by Secure Enclave ML-DSA-65 (device) or Keychain-sealed ML-DSA-65 (Simulator).
public protocol DeviceSigningIdentity: Sendable {
    var deviceID: String { get }
    var publicKey: MLDSA65.PublicKey { get }
    var publicKeyRaw: Data { get }
    var tier: DeviceIdentityTier { get }

    func sign<D: DataProtocol, C: DataProtocol>(_ data: D, context: C) throws -> Data
}

/// Hardware Secure Enclave ML-DSA-65 signing identity (physical iOS 26+ hardware).
public struct HardwareMLDSA65Identity: DeviceSigningIdentity {
    public let deviceID: String
    public let tier: DeviceIdentityTier = .secureEnclave
    private let privateKey: SecureEnclave.MLDSA65.PrivateKey

    public var publicKey: MLDSA65.PublicKey { privateKey.publicKey }
    public var publicKeyRaw: Data { privateKey.publicKey.rawRepresentation }

    public init(privateKey: SecureEnclave.MLDSA65.PrivateKey) {
        self.privateKey = privateKey
        self.deviceID = DeviceIdentityStore.deriveDeviceID(from: privateKey.publicKey.rawRepresentation)
    }

    public func sign<D: DataProtocol, C: DataProtocol>(_ data: D, context: C) throws -> Data {
        try privateKey.signature(for: data, context: context)
    }
}

/// Keychain-sealed ML-DSA-65 signing identity (Simulator and hardware lacking SEP ML-DSA-65).
public struct SoftwareMLDSA65Identity: DeviceSigningIdentity {
    public let deviceID: String
    public let tier: DeviceIdentityTier = .keychainSoftware
    private let privateKey: MLDSA65.PrivateKey

    public var publicKey: MLDSA65.PublicKey { privateKey.publicKey }
    public var publicKeyRaw: Data { privateKey.publicKey.rawRepresentation }

    public init(privateKey: MLDSA65.PrivateKey) {
        self.privateKey = privateKey
        self.deviceID = DeviceIdentityStore.deriveDeviceID(from: privateKey.publicKey.rawRepresentation)
    }

    public func sign<D: DataProtocol, C: DataProtocol>(_ data: D, context: C) throws -> Data {
        try privateKey.signature(for: data, context: context)
    }
}

/// Manages persistent ML-DSA-65 device identity provisioning and anti-downgrade loading.
public actor DeviceIdentityStore {
    private static let tierAccount = "device-mldsa65-tier"
    private static let secureEnclaveBlobAccount = "device-mldsa65-se-blob"
    private static let softwareIntegrityCheckedAccount = "device-mldsa65-sw-ic"

    private let keychain: any KeychainStorage
    private let allowSecureEnclave: Bool
    private var cachedIdentity: (any DeviceSigningIdentity)?

    public init(
        keychain: any KeychainStorage = SystemKeychainStorage(),
        allowSecureEnclave: Bool = true
    ) {
        self.keychain = keychain
        self.allowSecureEnclave = allowSecureEnclave
    }

    /// Deterministically derives branded `ios-<32hex>` ID from the 1,952-byte ML-DSA-65 public key.
    public static func deriveDeviceID(from publicKeyRaw: Data) -> String {
        var hasher = SHA3_256()
        hasher.update(data: Data("zdr-device-id-v1\0".utf8))
        hasher.update(data: publicKeyRaw)
        return hasher.finalize().withUnsafeBytes { raw in
            "ios-" + ZDRHex.encode(UnsafeRawBufferPointer(rebasing: raw.prefix(16)))
        }
    }

    /// Loads the existing identity (failing closed on hardware tier mismatch) or provisions a new one.
    public func loadOrCreateIdentity() throws -> any DeviceSigningIdentity {
        if let cachedIdentity {
            return cachedIdentity
        }

        if let tierData = try keychain.load(service: ZDRKeychainService.identity, account: Self.tierAccount) {
            guard
                let tierRaw = String(data: tierData, encoding: .utf8),
                let recordedTier = DeviceIdentityTier(rawValue: tierRaw)
            else {
                throw ZDRCryptoError.invalidEncoding
            }

            switch recordedTier {
            case .secureEnclave:
                // Anti-downgrade invariant: once provisioned on Secure Enclave, NEVER fall back to software.
                guard allowSecureEnclave && SecureEnclave.isAvailable else {
                    throw ZDRCryptoError.hardwareKeyUnavailable
                }
                guard let blob = try keychain.load(
                    service: ZDRKeychainService.identity,
                    account: Self.secureEnclaveBlobAccount
                ) else {
                    throw ZDRCryptoError.hardwareKeyUnavailable
                }
                do {
                    let seKey = try SecureEnclave.MLDSA65.PrivateKey(dataRepresentation: blob)
                    let identity = HardwareMLDSA65Identity(privateKey: seKey)
                    cachedIdentity = identity
                    return identity
                } catch {
                    throw ZDRCryptoError.hardwareKeyUnavailable
                }

            case .keychainSoftware:
                guard var icBlob = try keychain.load(
                    service: ZDRKeychainService.identity,
                    account: Self.softwareIntegrityCheckedAccount
                ) else {
                    throw ZDRCryptoError.invalidKeyLength
                }
                defer { zeroize(&icBlob) }
                let swKey = try MLDSA65.PrivateKey(integrityCheckedRepresentation: icBlob)
                let identity = SoftwareMLDSA65Identity(privateKey: swKey)
                cachedIdentity = identity
                return identity
            }
        }

        // Initial provisioning path.
        if allowSecureEnclave && SecureEnclave.isAvailable {
            var cfError: Unmanaged<CFError>?
            if let acl = SecAccessControlCreateWithFlags(
                kCFAllocatorDefault,
                kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                [],
                &cfError
            ) {
                if let seKey = try? SecureEnclave.MLDSA65.PrivateKey(accessControl: acl) {
                    try keychain.save(
                        seKey.dataRepresentation,
                        service: ZDRKeychainService.identity,
                        account: Self.secureEnclaveBlobAccount
                    )
                    try keychain.save(
                        Data(DeviceIdentityTier.secureEnclave.rawValue.utf8),
                        service: ZDRKeychainService.identity,
                        account: Self.tierAccount
                    )
                    let identity = HardwareMLDSA65Identity(privateKey: seKey)
                    cachedIdentity = identity
                    return identity
                }
            }
        }

        // Simulator or non-SEP fallback: Keychain-sealed ML-DSA-65 integrityCheckedRepresentation.
        let swKey = try MLDSA65.PrivateKey()
        var icBlob = swKey.integrityCheckedRepresentation
        defer { zeroize(&icBlob) }
        try keychain.save(
            icBlob,
            service: ZDRKeychainService.identity,
            account: Self.softwareIntegrityCheckedAccount
        )
        try keychain.save(
            Data(DeviceIdentityTier.keychainSoftware.rawValue.utf8),
            service: ZDRKeychainService.identity,
            account: Self.tierAccount
        )
        let identity = SoftwareMLDSA65Identity(privateKey: swKey)
        cachedIdentity = identity
        return identity
    }

    /// Permanently removes the persisted identity (for explicit full device burn/reset).
    public func resetIdentity() throws {
        cachedIdentity = nil
        try keychain.deleteAll(service: ZDRKeychainService.identity)
    }
}
