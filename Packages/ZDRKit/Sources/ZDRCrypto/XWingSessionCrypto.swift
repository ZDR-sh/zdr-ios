import CryptoKit
import Foundation

/// Protocol constants for `zdr-remote/v1`.
public enum ZDRRemoteConstants: Sendable {
    public static let protocolVersion = "zdr-remote/v1"
    public static let frameMagic: (UInt8, UInt8) = (0x5A, 0x44) // "ZD"
    public static let wireVersion: UInt8 = 0x01
    public static let headerLength = 17
    public static let tagLength = 16
    public static let maxPlaintextBytes = 524_288 // 512 KiB
    public static let maxFrameBytes = headerLength + maxPlaintextBytes + tagLength
    public static let softRekeyFrameLimit: UInt64 = 50_000
    public static let hardRekeyFrameLimit: UInt64 = 1_000_000
    public static let softRekeyByteLimit: UInt64 = 64 * 1024 * 1024
    public static let softRekeyAgeSeconds: TimeInterval = 30 * 60
    public static let hardRekeyAgeSeconds: TimeInterval = 60 * 60
    public static let rekeyDrainGraceSeconds: TimeInterval = 5.0
    public static let peerRekeyFloodMaxCount = 8
    public static let peerRekeyFloodWindowSeconds: TimeInterval = 10.0
    public static let maxHandshakeClockSkewMs: Int64 = 120_000

    public static let mldsa65PublicKeyLength = 1_952
    public static let mldsa65SignatureLength = 3_309
    public static let xwingPublicKeyLength = 1_216
    public static let xwingCiphertextLength = 1_120

    public static let clientHelloSigContext = Data("zdr-remote-v1-client-hello".utf8)
    public static let serverHelloSigContext = Data("zdr-remote-v1-server-hello".utf8)
    public static let revokeSigContext = Data("zdr-remote-v1-revoke".utf8)
}

public enum ZDRFrameDirection: UInt8, Sendable, Equatable {
    case clientToHarness = 0x01
    case harnessToClient = 0x02
}

public enum ZDRFrameType: UInt8, Sendable, Equatable {
    case clientFinished = 0x01
    case commandEnvelope = 0x02
    case serverEvent = 0x03
    case rekeyRequest = 0x04
    case rekeyResponse = 0x05
    case keepalivePing = 0x06
    case keepalivePong = 0x07
    case sessionClose = 0x08
    case revokePairing = 0x09
}

public enum ZDRSessionRole: Sendable, Equatable {
    case client
    case harness

    public var outboundDirection: ZDRFrameDirection {
        switch self {
        case .client: return .clientToHarness
        case .harness: return .harnessToClient
        }
    }

    public var inboundDirection: ZDRFrameDirection {
        switch self {
        case .client: return .harnessToClient
        case .harness: return .clientToHarness
        }
    }
}

/// 17-byte authenticated binary header passed verbatim as AEAD AAD.
public struct ZDRFrameHeader: Sendable, Equatable {
    public let direction: ZDRFrameDirection
    public let frameType: ZDRFrameType
    public let epoch: UInt32
    public let sequence: UInt64

    public init(direction: ZDRFrameDirection, frameType: ZDRFrameType, epoch: UInt32, sequence: UInt64) {
        self.direction = direction
        self.frameType = frameType
        self.epoch = epoch
        self.sequence = sequence
    }

    internal func withEncodedBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        var buf: (
            UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
        ) = (
            ZDRRemoteConstants.frameMagic.0,
            ZDRRemoteConstants.frameMagic.1,
            ZDRRemoteConstants.wireVersion,
            direction.rawValue,
            frameType.rawValue,
            UInt8(truncatingIfNeeded: epoch >> 24),
            UInt8(truncatingIfNeeded: epoch >> 16),
            UInt8(truncatingIfNeeded: epoch >> 8),
            UInt8(truncatingIfNeeded: epoch),
            UInt8(truncatingIfNeeded: sequence >> 56),
            UInt8(truncatingIfNeeded: sequence >> 48),
            UInt8(truncatingIfNeeded: sequence >> 40),
            UInt8(truncatingIfNeeded: sequence >> 32),
            UInt8(truncatingIfNeeded: sequence >> 24),
            UInt8(truncatingIfNeeded: sequence >> 16),
            UInt8(truncatingIfNeeded: sequence >> 8),
            UInt8(truncatingIfNeeded: sequence)
        )
        return try withUnsafeBytes(of: &buf) { try body($0) }
    }

    public func encode() -> Data {
        withEncodedBytes { Data($0) }
    }

    public static func decode(_ data: Data) throws -> ZDRFrameHeader {
        guard data.count >= ZDRRemoteConstants.headerLength else {
            throw ZDRCryptoError.invalidFrameHeader
        }
        return try data.withUnsafeBytes { raw in
            let b = raw.bindMemory(to: UInt8.self)
            guard b[0] == ZDRRemoteConstants.frameMagic.0,
                  b[1] == ZDRRemoteConstants.frameMagic.1,
                  b[2] == ZDRRemoteConstants.wireVersion,
                  let dir = ZDRFrameDirection(rawValue: b[3]),
                  let type = ZDRFrameType(rawValue: b[4])
            else {
                throw ZDRCryptoError.invalidFrameHeader
            }

            let epoch = raw.loadUnaligned(fromByteOffset: 5, as: UInt32.self).bigEndian
            let seq = raw.loadUnaligned(fromByteOffset: 9, as: UInt64.self).bigEndian
            return ZDRFrameHeader(direction: dir, frameType: type, epoch: epoch, sequence: seq)
        }
    }
}

/// 64-bit sliding anti-replay window.
/// Security invariant: call `canAccept(_:)` before AEAD decryption, and ONLY call `markAccepted(_:)`
/// AFTER `ChaChaPoly.open` succeeds so forged packets can never advance or DoS the window.
public struct ReplayWindow: Sendable, Equatable {
    public private(set) var initialized: Bool = false
    public private(set) var highestSequence: UInt64 = 0
    private var bitmap: UInt64 = 0
    public let strictMonotonic: Bool

    public init(strictMonotonic: Bool = false) {
        self.strictMonotonic = strictMonotonic
    }

    public func canAccept(_ seq: UInt64) -> Bool {
        if !initialized {
            return true
        }
        if strictMonotonic {
            return seq > highestSequence
        }
        if seq > highestSequence {
            return true
        }
        let delta = highestSequence - seq
        if delta >= 64 {
            return false
        }
        return (bitmap & (UInt64(1) << delta)) == 0
    }

    public mutating func markAccepted(_ seq: UInt64) {
        if !initialized {
            initialized = true
            highestSequence = seq
            bitmap = 1
            return
        }
        if seq > highestSequence {
            let shift = seq - highestSequence
            if shift >= 64 {
                bitmap = 1
            } else {
                bitmap = (bitmap << shift) | 1
            }
            highestSequence = seq
        } else {
            let delta = highestSequence - seq
            if delta < 64 {
                bitmap |= (UInt64(1) << delta)
            }
        }
    }
}

/// Hybrid XWingMLKEM768X25519 keypair wrapper (bit-for-bit IETF draft-connolly-cfrg-xwing-kem).
public struct XWingKeypair: Sendable {
    public let privateKey: XWingMLKEM768X25519.PrivateKey
    public var publicKey: XWingMLKEM768X25519.PublicKey { privateKey.publicKey }
    public var publicKeyRaw: Data { privateKey.publicKey.rawRepresentation }

    public init() throws {
        self.privateKey = try XWingMLKEM768X25519.PrivateKey.generate()
    }

    public init(seedRepresentation: Data, publicKey: XWingMLKEM768X25519.PublicKey? = nil) throws {
        self.privateKey = try XWingMLKEM768X25519.PrivateKey(
            seedRepresentation: seedRepresentation,
            publicKey: publicKey
        )
    }

    public init(integrityCheckedRepresentation: Data) throws {
        self.privateKey = try XWingMLKEM768X25519.PrivateKey(
            integrityCheckedRepresentation: integrityCheckedRepresentation
        )
    }

    public func decapsulate(_ encapsulated: Data) throws -> Data {
        guard encapsulated.count == ZDRRemoteConstants.xwingCiphertextLength else {
            throw ZDRCryptoError.invalidKeyLength
        }
        let shared = try privateKey.decapsulate(encapsulated)
        return shared.withUnsafeBytes { Data($0) }
    }

    public static func encapsulate(to publicKeyRaw: Data) throws -> (sharedSecret: Data, ciphertext: Data) {
        guard publicKeyRaw.count == ZDRRemoteConstants.xwingPublicKeyLength else {
            throw ZDRCryptoError.invalidKeyLength
        }
        let pub = try XWingMLKEM768X25519.PublicKey(rawRepresentation: publicKeyRaw)
        let result = try pub.encapsulate()
        let ss = result.sharedSecret.withUnsafeBytes { Data($0) }
        return (ss, result.encapsulated)
    }
}

/// Derived symmetric keys for a single `zdr-remote/v1` epoch.
public struct EpochKeyMaterial: Sendable {
    public let epoch: UInt32
    public var keyC2S: Data
    public var ivC2S: Data
    public var keyS2C: Data
    public var ivS2C: Data
    public var rekeySecret: Data
    public var confirmKey: Data?

    public mutating func zeroizeAll() {
        zeroize(&keyC2S)
        zeroize(&ivC2S)
        zeroize(&keyS2C)
        zeroize(&ivS2C)
        zeroize(&rekeySecret)
        if var ck = confirmKey {
            confirmKey = nil
            zeroize(&ck)
        }
    }
}

/// Exact RFC 5869 HKDF-SHA3-256 key schedule & XOR nonce derivation for `zdr-remote/v1`.
public enum ZDRRemoteKeySchedule: Sendable {
    public static func extractPRK(salt: Data, ikm: Data) -> Data {
        let mac = HKDF<SHA3_256>.extract(inputKeyMaterial: SymmetricKey(data: ikm), salt: salt)
        return mac.withUnsafeBytes { Data($0) }
    }

    public static func expand(prk: Data, info: Data, outputByteCount: Int) -> Data {
        let key = HKDF<SHA3_256>.expand(
            pseudoRandomKey: prk,
            info: info,
            outputByteCount: outputByteCount
        )
        return key.withUnsafeBytes { Data($0) }
    }

    public static func deriveKey(ikm: Data, salt: Data, info: Data, outputByteCount: Int) -> Data {
        let key = HKDF<SHA3_256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: ikm),
            salt: salt,
            info: info,
            outputByteCount: outputByteCount
        )
        return key.withUnsafeBytes { Data($0) }
    }

    private static func expandWithLabel(
        prk: Data,
        label: StaticString,
        epochBE: UInt32,
        outputByteCount: Int
    ) -> Data {
        var info = Data(capacity: label.utf8CodeUnitCount + 4)
        label.withUTF8Buffer { info.append(contentsOf: $0) }
        var be = epochBE
        withUnsafeBytes(of: &be) { info.append(contentsOf: $0) }
        return expand(prk: prk, info: info, outputByteCount: outputByteCount)
    }

    public static func deriveEpochKeys(
        prk: Data,
        epoch: UInt32,
        includeConfirmKey: Bool
    ) -> EpochKeyMaterial {
        let epochBE = epoch.bigEndian

        let keyC2S = expandWithLabel(prk: prk, label: "zdr-remote-v1-c2s-key\0", epochBE: epochBE, outputByteCount: 32)
        let ivC2S = expandWithLabel(prk: prk, label: "zdr-remote-v1-c2s-iv\0", epochBE: epochBE, outputByteCount: 12)
        let keyS2C = expandWithLabel(prk: prk, label: "zdr-remote-v1-s2c-key\0", epochBE: epochBE, outputByteCount: 32)
        let ivS2C = expandWithLabel(prk: prk, label: "zdr-remote-v1-s2c-iv\0", epochBE: epochBE, outputByteCount: 12)
        let rekeySecret = expandWithLabel(prk: prk, label: "zdr-remote-v1-rekey\0", epochBE: epochBE, outputByteCount: 32)

        let confirmKey: Data? = if includeConfirmKey {
            expandWithLabel(prk: prk, label: "zdr-remote-v1-confirm\0", epochBE: epochBE, outputByteCount: 32)
        } else {
            nil
        }

        return EpochKeyMaterial(
            epoch: epoch,
            keyC2S: keyC2S,
            ivC2S: ivC2S,
            keyS2C: keyS2C,
            ivS2C: ivS2C,
            rekeySecret: rekeySecret,
            confirmKey: confirmKey
        )
    }

    internal static func deriveEpoch0WithConfirmKey(prk: Data) -> (epoch: EpochKeyMaterial, confirmKey: Data) {
        let epochBE = UInt32(0).bigEndian
        let epoch = deriveEpochKeys(prk: prk, epoch: 0, includeConfirmKey: false)
        let confirmKey = expandWithLabel(prk: prk, label: "zdr-remote-v1-confirm\0", epochBE: epochBE, outputByteCount: 32)
        return (epoch, confirmKey)
    }

    public static func deriveNonce(baseIV: Data, sequence: UInt64) throws -> ChaChaPoly.Nonce {
        guard baseIV.count == 12 else {
            throw ZDRCryptoError.invalidKeyLength
        }
        var nonceTuple: (
            UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8
        ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        return try withUnsafeMutableBytes(of: &nonceTuple) { dst in
            baseIV.copyBytes(to: dst, count: 12)
            let b = dst.bindMemory(to: UInt8.self)
            b[4] ^= UInt8(truncatingIfNeeded: sequence >> 56)
            b[5] ^= UInt8(truncatingIfNeeded: sequence >> 48)
            b[6] ^= UInt8(truncatingIfNeeded: sequence >> 40)
            b[7] ^= UInt8(truncatingIfNeeded: sequence >> 32)
            b[8] ^= UInt8(truncatingIfNeeded: sequence >> 24)
            b[9] ^= UInt8(truncatingIfNeeded: sequence >> 16)
            b[10] ^= UInt8(truncatingIfNeeded: sequence >> 8)
            b[11] ^= UInt8(truncatingIfNeeded: sequence)
            return try ChaChaPoly.Nonce(data: UnsafeRawBufferPointer(dst))
        }
    }

    public static func hmacSHA3_256(key: Data, data: Data) -> Data {
        let mac = HMAC<SHA3_256>.authenticationCode(for: data, using: SymmetricKey(data: key))
        return mac.withUnsafeBytes { Data($0) }
    }

    internal static func hmacSHA3_256(key: Data, prefix: StaticString, _ chunks: Data...) -> Data {
        var mac = HMAC<SHA3_256>(key: SymmetricKey(data: key))
        prefix.withUTF8Buffer { mac.update(data: UnsafeRawBufferPointer($0)) }
        for chunk in chunks {
            mac.update(data: chunk)
        }
        return mac.finalize().withUnsafeBytes { Data($0) }
    }

    public static func sha3_256(_ data: Data) -> Data {
        Data(SHA3_256.hash(data: data))
    }

    internal static func sha3_256(prefix: StaticString, _ chunks: Data...) -> Data {
        var hasher = SHA3_256()
        prefix.withUTF8Buffer { hasher.update(bufferPointer: UnsafeRawBufferPointer($0)) }
        for chunk in chunks {
            hasher.update(data: chunk)
        }
        return Data(hasher.finalize())
    }
}

// MARK: - Handshake Wire Messages

public struct ClientHelloMessage: Codable, Sendable, Equatable {
    public let type: String
    public let version: String
    public let harnessID: String
    public let deviceID: String
    public let clientNonce: String
    public let clientEphKemPK: String
    public let kemCTToHarness: String
    public let clientTsMs: Int64
    public let authTag: String
    public let clientSig: String

    enum CodingKeys: String, CodingKey {
        case type
        case version
        case harnessID = "harness_id"
        case deviceID = "device_id"
        case clientNonce = "client_nonce"
        case clientEphKemPK = "client_eph_kem_pk"
        case kemCTToHarness = "kem_ct_to_harness"
        case clientTsMs = "client_ts_ms"
        case authTag = "auth_tag"
        case clientSig = "client_sig"
    }
}

public struct ServerHelloMessage: Codable, Sendable, Equatable {
    public let type: String
    public let version: String
    public let harnessID: String
    public let serverNonce: String
    public let kemCTToClient: String
    public let serverSig: String
    public let confirmS: String

    enum CodingKeys: String, CodingKey {
        case type
        case version
        case harnessID = "harness_id"
        case serverNonce = "server_nonce"
        case kemCTToClient = "kem_ct_to_client"
        case serverSig = "server_sig"
        case confirmS = "confirm_s"
    }
}

enum HandshakeCanonical {
    static func clientHelloCore(
        harnessIDRaw: Data,
        deviceID: String,
        clientNonce: Data,
        clientEphKemPK: Data,
        kemCTToHarness: Data,
        clientTsMs: Int64
    ) throws -> Data {
        guard harnessIDRaw.count == 16,
              clientNonce.count == 32,
              clientEphKemPK.count == ZDRRemoteConstants.xwingPublicKeyLength,
              kemCTToHarness.count == ZDRRemoteConstants.xwingCiphertextLength
        else {
            throw ZDRCryptoError.invalidKeyLength
        }
        let devBytes = Data(deviceID.utf8)
        guard devBytes.count <= Int(UInt16.max) else {
            throw ZDRCryptoError.invalidEncoding
        }
        var out = Data(
            capacity: 14 + 16 + 2 + devBytes.count + 32
                + ZDRRemoteConstants.xwingPublicKeyLength
                + ZDRRemoteConstants.xwingCiphertextLength + 8
        )
        out.append(contentsOf: "zdr-remote/v1\0".utf8)
        out.append(harnessIDRaw)
        var devLenBE = UInt16(devBytes.count).bigEndian
        withUnsafeBytes(of: &devLenBE) { out.append(contentsOf: $0) }
        out.append(devBytes)
        out.append(clientNonce)
        out.append(clientEphKemPK)
        out.append(kemCTToHarness)
        var tsBE = clientTsMs.bigEndian
        withUnsafeBytes(of: &tsBE) { out.append(contentsOf: $0) }
        return out
    }

    static func serverHelloCore(
        harnessIDRaw: Data,
        serverNonce: Data,
        kemCTToClient: Data
    ) throws -> Data {
        guard harnessIDRaw.count == 16,
              serverNonce.count == 32,
              kemCTToClient.count == ZDRRemoteConstants.xwingCiphertextLength
        else {
            throw ZDRCryptoError.invalidKeyLength
        }
        var out = Data(capacity: 14 + 16 + 32 + ZDRRemoteConstants.xwingCiphertextLength)
        out.append(contentsOf: "zdr-remote/v1\0".utf8)
        out.append(harnessIDRaw)
        out.append(serverNonce)
        out.append(kemCTToClient)
        return out
    }

    static func transcriptHash(chCore: Data, shCore: Data) -> Data {
        var h = SHA3_256()
        h.update(data: Data("zdr-remote-v1-th\0".utf8))
        SHA3_256.hash(data: chCore).withUnsafeBytes { h.update(bufferPointer: $0) }
        SHA3_256.hash(data: shCore).withUnsafeBytes { h.update(bufferPointer: $0) }
        return Data(h.finalize())
    }

    static func clientHelloAuthTag(pairPSK: Data, chCore: Data) -> Data {
        ZDRRemoteKeySchedule.hmacSHA3_256(
            key: pairPSK,
            prefix: "zdr-remote-v1-ch-mac\0",
            chCore
        )
    }

    static func clientHelloSignDigest(chCore: Data) -> Data {
        ZDRRemoteKeySchedule.sha3_256(prefix: "zdr-remote-v1-t1\0", chCore)
    }

    static func serverConfirmMAC(confirmKey: Data, transcriptHash: Data) -> Data {
        ZDRRemoteKeySchedule.hmacSHA3_256(
            key: confirmKey,
            prefix: "zdr-remote-v1-server-finished\0",
            transcriptHash
        )
    }

    static func clientConfirmMAC(confirmKey: Data, transcriptHash: Data) -> Data {
        ZDRRemoteKeySchedule.hmacSHA3_256(
            key: confirmKey,
            prefix: "zdr-remote-v1-client-finished\0",
            transcriptHash
        )
    }
}

// MARK: - Client & Server 1-RTT Mutually Authenticated Handshake

/// Client-side initiator for `zdr-remote/v1` 1-RTT mutually authenticated PQC handshake.
public struct XWingClientHandshake: Sendable {
    private let pairedHarness: PairedHarnessRecord
    private var ephemeralKey: XWingKeypair?
    private var ssStatic: Data
    private let chCore: Data

    private init(
        pairedHarness: PairedHarnessRecord,
        ephemeralKey: XWingKeypair,
        ssStatic: Data,
        chCore: Data
    ) {
        self.pairedHarness = pairedHarness
        self.ephemeralKey = ephemeralKey
        self.ssStatic = ssStatic
        self.chCore = chCore
    }

    public static func start(
        identity: any DeviceSigningIdentity,
        pairedHarness: PairedHarnessRecord,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) throws -> (message: ClientHelloMessage, state: XWingClientHandshake) {
        let clientNonce = try zdrRandomBytes(count: 32)
        let eph = try XWingKeypair()
        let (ssStatic, kemCTToHarness) = try XWingKeypair.encapsulate(to: pairedHarness.harnessStaticKemPK)

        let chCore = try HandshakeCanonical.clientHelloCore(
            harnessIDRaw: pairedHarness.harnessIDRaw,
            deviceID: identity.deviceID,
            clientNonce: clientNonce,
            clientEphKemPK: eph.publicKeyRaw,
            kemCTToHarness: kemCTToHarness,
            clientTsMs: nowMs
        )
        let authTag = HandshakeCanonical.clientHelloAuthTag(pairPSK: pairedHarness.pairPSK, chCore: chCore)
        let signDigest = HandshakeCanonical.clientHelloSignDigest(chCore: chCore)
        let sig = try identity.sign(signDigest, context: ZDRRemoteConstants.clientHelloSigContext)

        let message = ClientHelloMessage(
            type: "client-hello",
            version: ZDRRemoteConstants.protocolVersion,
            harnessID: pairedHarness.harnessID,
            deviceID: identity.deviceID,
            clientNonce: ZDRBase64URL.encode(clientNonce),
            clientEphKemPK: ZDRBase64URL.encode(eph.publicKeyRaw),
            kemCTToHarness: ZDRBase64URL.encode(kemCTToHarness),
            clientTsMs: nowMs,
            authTag: ZDRBase64URL.encode(authTag),
            clientSig: ZDRBase64URL.encode(sig)
        )

        let state = XWingClientHandshake(
            pairedHarness: pairedHarness,
            ephemeralKey: eph,
            ssStatic: ssStatic,
            chCore: chCore
        )
        return (message, state)
    }

    public mutating func complete(
        serverHello: ServerHelloMessage,
        now: Date = Date()
    ) throws -> (session: XWingSession, clientFinishedFrame: Data) {
        guard let eph = ephemeralKey else {
            throw ZDRCryptoError.invalidKeyLength
        }
        // Destroy ephemeral KEM secret immediately after this scope finishes.
        defer {
            self.ephemeralKey = nil
            zeroize(&self.ssStatic)
        }

        guard serverHello.type == "server-hello",
              serverHello.version == ZDRRemoteConstants.protocolVersion,
              serverHello.harnessID == pairedHarness.harnessID,
              let serverNonce = ZDRBase64URL.decode(serverHello.serverNonce),
              let kemCTToClient = ZDRBase64URL.decode(serverHello.kemCTToClient),
              let serverSig = ZDRBase64URL.decode(serverHello.serverSig),
              let confirmS = ZDRBase64URL.decode(serverHello.confirmS),
              serverNonce.count == 32,
              kemCTToClient.count == ZDRRemoteConstants.xwingCiphertextLength,
              serverSig.count == ZDRRemoteConstants.mldsa65SignatureLength,
              confirmS.count == 32
        else {
            throw ZDRCryptoError.invalidEncoding
        }

        let shCore = try HandshakeCanonical.serverHelloCore(
            harnessIDRaw: pairedHarness.harnessIDRaw,
            serverNonce: serverNonce,
            kemCTToClient: kemCTToClient
        )
        let th = HandshakeCanonical.transcriptHash(chCore: chCore, shCore: shCore)

        let harnessSigPK = try MLDSA65.PublicKey(rawRepresentation: pairedHarness.harnessSigPK)
        guard harnessSigPK.isValidSignature(
            serverSig,
            for: th,
            context: ZDRRemoteConstants.serverHelloSigContext
        ) else {
            throw ZDRCryptoError.invalidSignature
        }

        var ssEph = try eph.decapsulate(kemCTToClient)
        defer { zeroize(&ssEph) }

        var ikm = Data(capacity: 96)
        ikm.append(ssEph)
        ikm.append(ssStatic)
        ikm.append(pairedHarness.pairPSK)
        defer { zeroize(&ikm) }

        var prk0 = ZDRRemoteKeySchedule.extractPRK(salt: th, ikm: ikm)
        defer { zeroize(&prk0) }

        var (epoch0, confirmKey) = ZDRRemoteKeySchedule.deriveEpoch0WithConfirmKey(prk: prk0)
        defer { zeroize(&confirmKey) }

        let expectedConfirmS = HandshakeCanonical.serverConfirmMAC(confirmKey: confirmKey, transcriptHash: th)
        guard ZDRConstantTime.equals(confirmS, expectedConfirmS) else {
            epoch0.zeroizeAll()
            throw ZDRCryptoError.authenticationFailed
        }

        var confirmC = HandshakeCanonical.clientConfirmMAC(confirmKey: confirmKey, transcriptHash: th)
        defer { zeroize(&confirmC) }

        var session = XWingSession(role: .client, epochKeys: epoch0, now: now)
        zeroize(&epoch0.keyC2S)
        zeroize(&epoch0.keyS2C)
        let finishedFrame = try session.seal(frameType: .clientFinished, plaintext: confirmC, now: now)
        return (session, finishedFrame)
    }
}

/// Server-side pending handshake awaiting encrypted `ClientFinished` verification.
public struct XWingServerPendingSession: Sendable {
    private var session: XWingSession
    private var expectedConfirmC: Data

    fileprivate init(session: XWingSession, expectedConfirmC: Data) {
        self.session = session
        self.expectedConfirmC = expectedConfirmC
    }

    public mutating func verifyClientFinished(
        _ frame: Data,
        now: Date = Date()
    ) throws -> XWingSession {
        defer { zeroize(&expectedConfirmC) }
        let (header, plaintext) = try session.open(frame, now: now)
        guard header.epoch == 0,
              header.sequence == 0,
              header.frameType == .clientFinished,
              header.direction == .clientToHarness,
              ZDRConstantTime.equals(plaintext, expectedConfirmC)
        else {
            session.zeroizeKeys()
            throw ZDRCryptoError.authenticationFailed
        }
        return session
    }
}

/// Server-side responder for `zdr-remote/v1` (enables full in-process & cross-language testing).
public enum XWingServerHandshake: Sendable {
    public static func accept(
        clientHello: ClientHelloMessage,
        harnessIDRaw: Data,
        harnessSigKey: MLDSA65.PrivateKey,
        harnessStaticKemKey: XWingKeypair,
        pairedDeviceSigPK: MLDSA65.PublicKey,
        pairPSK: Data,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        now: Date = Date()
    ) throws -> (message: ServerHelloMessage, pending: XWingServerPendingSession) {
        let expectedHarnessID = "hns-" + ZDRHex.encode(harnessIDRaw)
        guard clientHello.type == "client-hello",
              clientHello.version == ZDRRemoteConstants.protocolVersion,
              clientHello.harnessID == expectedHarnessID,
              let clientNonce = ZDRBase64URL.decode(clientHello.clientNonce),
              let clientEphPK = ZDRBase64URL.decode(clientHello.clientEphKemPK),
              let kemCTToHarness = ZDRBase64URL.decode(clientHello.kemCTToHarness),
              let authTag = ZDRBase64URL.decode(clientHello.authTag),
              let clientSig = ZDRBase64URL.decode(clientHello.clientSig),
              clientNonce.count == 32,
              clientEphPK.count == ZDRRemoteConstants.xwingPublicKeyLength,
              kemCTToHarness.count == ZDRRemoteConstants.xwingCiphertextLength,
              authTag.count == 32,
              clientSig.count == ZDRRemoteConstants.mldsa65SignatureLength
        else {
            throw ZDRCryptoError.invalidEncoding
        }

        // Reject excessive clock skew before lattice operations (overflow-safe across full Int64 range).
        let skewMs: UInt64 = nowMs >= clientHello.clientTsMs
            ? UInt64(bitPattern: nowMs &- clientHello.clientTsMs)
            : UInt64(bitPattern: clientHello.clientTsMs &- nowMs)
        if skewMs > UInt64(ZDRRemoteConstants.maxHandshakeClockSkewMs) {
            throw ZDRCryptoError.handshakeClockSkew
        }

        let chCore = try HandshakeCanonical.clientHelloCore(
            harnessIDRaw: harnessIDRaw,
            deviceID: clientHello.deviceID,
            clientNonce: clientNonce,
            clientEphKemPK: clientEphPK,
            kemCTToHarness: kemCTToHarness,
            clientTsMs: clientHello.clientTsMs
        )

        // Cheap constant-time PSK MAC check BEFORE lattice verification/decapsulation.
        let expectedTag = HandshakeCanonical.clientHelloAuthTag(pairPSK: pairPSK, chCore: chCore)
        guard ZDRConstantTime.equals(authTag, expectedTag) else {
            throw ZDRCryptoError.authenticationFailed
        }

        let signDigest = HandshakeCanonical.clientHelloSignDigest(chCore: chCore)
        guard pairedDeviceSigPK.isValidSignature(
            clientSig,
            for: signDigest,
            context: ZDRRemoteConstants.clientHelloSigContext
        ) else {
            throw ZDRCryptoError.invalidSignature
        }

        var ssStatic = try harnessStaticKemKey.decapsulate(kemCTToHarness)
        defer { zeroize(&ssStatic) }

        var (ssEph, kemCTToClient) = try XWingKeypair.encapsulate(to: clientEphPK)
        defer { zeroize(&ssEph) }

        let serverNonce = try zdrRandomBytes(count: 32)
        let shCore = try HandshakeCanonical.serverHelloCore(
            harnessIDRaw: harnessIDRaw,
            serverNonce: serverNonce,
            kemCTToClient: kemCTToClient
        )
        let th = HandshakeCanonical.transcriptHash(chCore: chCore, shCore: shCore)
        let serverSig = try harnessSigKey.signature(for: th, context: ZDRRemoteConstants.serverHelloSigContext)

        var ikm = Data(capacity: 96)
        ikm.append(ssEph)
        ikm.append(ssStatic)
        ikm.append(pairPSK)
        defer { zeroize(&ikm) }

        var prk0 = ZDRRemoteKeySchedule.extractPRK(salt: th, ikm: ikm)
        defer { zeroize(&prk0) }

        var (epoch0, confirmKey) = ZDRRemoteKeySchedule.deriveEpoch0WithConfirmKey(prk: prk0)
        defer { zeroize(&confirmKey) }

        let confirmS = HandshakeCanonical.serverConfirmMAC(confirmKey: confirmKey, transcriptHash: th)
        let expectedConfirmC = HandshakeCanonical.clientConfirmMAC(confirmKey: confirmKey, transcriptHash: th)

        let serverHello = ServerHelloMessage(
            type: "server-hello",
            version: ZDRRemoteConstants.protocolVersion,
            harnessID: expectedHarnessID,
            serverNonce: ZDRBase64URL.encode(serverNonce),
            kemCTToClient: ZDRBase64URL.encode(kemCTToClient),
            serverSig: ZDRBase64URL.encode(serverSig),
            confirmS: ZDRBase64URL.encode(confirmS)
        )

        let session = XWingSession(role: .harness, epochKeys: epoch0, now: now)
        zeroize(&epoch0.keyC2S)
        zeroize(&epoch0.keyS2C)
        let pending = XWingServerPendingSession(session: session, expectedConfirmC: expectedConfirmC)
        return (serverHello, pending)
    }
}

// MARK: - Authenticated Bidirectional AEAD Session + Post-Compromise PQC Rekey

private struct PreviousEpochDrain: Sendable {
    let epoch: UInt32
    var recvKey: SymmetricKey?
    var recvIV: Data
    var recvWindow: ReplayWindow
    let expiresAt: Date

    mutating func zeroizeAll() {
        recvKey = nil
        zeroize(&recvIV)
    }
}

private struct PendingRekeyState: Sendable {
    let targetEpoch: UInt32
    let ephemeralKey: XWingKeypair
}

/// Established bidirectional ChaCha20-Poly1305 session with deterministic monotonic XOR nonces,
/// post-auth 64-bit replay protection, and in-session post-compromise X-Wing rekeying.
public struct XWingSession: Sendable {
    public let role: ZDRSessionRole
    public private(set) var currentEpoch: UInt32
    public private(set) var sendSequence: UInt64 = 0
    public private(set) var bytesSentInEpoch: UInt64 = 0
    public private(set) var epochStartedAt: Date

    private var sendSymmetricKey: SymmetricKey?
    private var sendIV: Data
    private var recvSymmetricKey: SymmetricKey?
    private var recvIV: Data
    private var rekeySecret: Data
    private var recvWindow: ReplayWindow
    private var previousDrain: PreviousEpochDrain?
    private var pendingRekey: PendingRekeyState?
    private var peerRekeyTimestamps: [Date] = []

    public init(
        role: ZDRSessionRole,
        epochKeys: EpochKeyMaterial,
        strictMonotonicReplay: Bool = false,
        now: Date = Date()
    ) {
        self.role = role
        self.currentEpoch = epochKeys.epoch
        self.epochStartedAt = now
        self.rekeySecret = epochKeys.rekeySecret
        self.recvWindow = ReplayWindow(strictMonotonic: strictMonotonicReplay)

        switch role {
        case .client:
            self.sendSymmetricKey = epochKeys.keyC2S.isEmpty ? nil : SymmetricKey(data: epochKeys.keyC2S)
            self.sendIV = epochKeys.ivC2S
            self.recvSymmetricKey = epochKeys.keyS2C.isEmpty ? nil : SymmetricKey(data: epochKeys.keyS2C)
            self.recvIV = epochKeys.ivS2C
        case .harness:
            self.sendSymmetricKey = epochKeys.keyS2C.isEmpty ? nil : SymmetricKey(data: epochKeys.keyS2C)
            self.sendIV = epochKeys.ivS2C
            self.recvSymmetricKey = epochKeys.keyC2S.isEmpty ? nil : SymmetricKey(data: epochKeys.keyC2S)
            self.recvIV = epochKeys.ivC2S
        }
    }

    internal mutating func setCountersForTesting(sendSequence: UInt64, bytesSentInEpoch: UInt64) {
        self.sendSequence = sendSequence
        self.bytesSentInEpoch = bytesSentInEpoch
    }

    /// True when soft rekey limits have been reached (`50k` frames, `64 MiB`, or `30 min`).
    public func needsRekey(now: Date = Date()) -> Bool {
        if sendSequence >= ZDRRemoteConstants.softRekeyFrameLimit {
            return true
        }
        if bytesSentInEpoch >= ZDRRemoteConstants.softRekeyByteLimit {
            return true
        }
        if now.timeIntervalSince(epochStartedAt) >= ZDRRemoteConstants.softRekeyAgeSeconds {
            return true
        }
        return false
    }

    public mutating func seal(
        frameType: ZDRFrameType,
        plaintext: Data,
        now: Date = Date()
    ) throws -> Data {
        guard plaintext.count <= ZDRRemoteConstants.maxPlaintextBytes else {
            throw ZDRCryptoError.frameTooLarge
        }
        guard sendSequence < ZDRRemoteConstants.hardRekeyFrameLimit,
              now.timeIntervalSince(epochStartedAt) < ZDRRemoteConstants.hardRekeyAgeSeconds
        else {
            throw ZDRCryptoError.sessionRekeyRequired
        }
        guard let sendSymmetricKey, !sendIV.isEmpty else {
            throw ZDRCryptoError.sessionRekeyRequired
        }

        let seq = sendSequence
        let header = ZDRFrameHeader(
            direction: role.outboundDirection,
            frameType: frameType,
            epoch: currentEpoch,
            sequence: seq
        )
        let nonce = try ZDRRemoteKeySchedule.deriveNonce(baseIV: sendIV, sequence: seq)
        let frame = try header.withEncodedBytes { aadBytes -> Data in
            let box = try ChaChaPoly.seal(
                plaintext,
                using: sendSymmetricKey,
                nonce: nonce,
                authenticating: aadBytes
            )
            var out = Data(capacity: ZDRRemoteConstants.headerLength + box.ciphertext.count + ZDRRemoteConstants.tagLength)
            out.append(contentsOf: aadBytes)
            out.append(box.ciphertext)
            out.append(box.tag)
            return out
        }

        sendSequence = seq &+ 1
        bytesSentInEpoch = bytesSentInEpoch &+ UInt64(plaintext.count)
        return frame
    }

    public mutating func open(
        _ frameData: Data,
        now: Date = Date()
    ) throws -> (header: ZDRFrameHeader, plaintext: Data) {
        purgeExpiredDrain(now: now)

        guard frameData.count >= ZDRRemoteConstants.headerLength + ZDRRemoteConstants.tagLength else {
            throw ZDRCryptoError.invalidFrameHeader
        }
        guard frameData.count <= ZDRRemoteConstants.maxFrameBytes else {
            throw ZDRCryptoError.frameTooLarge
        }

        let header = try ZDRFrameHeader.decode(frameData)
        guard header.direction == role.inboundDirection else {
            throw ZDRCryptoError.unexpectedFrameDirection
        }

        let aad = frameData.prefix(ZDRRemoteConstants.headerLength)
        let bodyStart = frameData.index(frameData.startIndex, offsetBy: ZDRRemoteConstants.headerLength)
        let tagStart = frameData.index(frameData.endIndex, offsetBy: -ZDRRemoteConstants.tagLength)
        let ciphertext = frameData[bodyStart..<tagStart]
        let tag = frameData[tagStart..<frameData.endIndex]

        if header.epoch == currentEpoch {
            guard let recvSymmetricKey, !recvIV.isEmpty else {
                throw ZDRCryptoError.sessionRekeyRequired
            }
            guard recvWindow.canAccept(header.sequence) else {
                throw ZDRCryptoError.replayDetected
            }
            let nonce = try ZDRRemoteKeySchedule.deriveNonce(baseIV: recvIV, sequence: header.sequence)
            let sealedBox = try ChaChaPoly.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            let plaintext: Data
            do {
                plaintext = try ChaChaPoly.open(
                    sealedBox,
                    using: recvSymmetricKey,
                    authenticating: aad
                )
            } catch {
                // CRITICAL: Do NOT advance recvWindow when AEAD authentication fails.
                throw ZDRCryptoError.authenticationFailed
            }
            recvWindow.markAccepted(header.sequence)
            return (header, plaintext)
        }

        if var drain = previousDrain,
           let drainKey = drain.recvKey,
           header.epoch == drain.epoch,
           now <= drain.expiresAt {
            guard drain.recvWindow.canAccept(header.sequence) else {
                throw ZDRCryptoError.replayDetected
            }
            let nonce = try ZDRRemoteKeySchedule.deriveNonce(baseIV: drain.recvIV, sequence: header.sequence)
            let sealedBox = try ChaChaPoly.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            let plaintext: Data
            do {
                plaintext = try ChaChaPoly.open(
                    sealedBox,
                    using: drainKey,
                    authenticating: aad
                )
            } catch {
                throw ZDRCryptoError.authenticationFailed
            }
            drain.recvWindow.markAccepted(header.sequence)
            previousDrain = drain
            return (header, plaintext)
        }

        throw ZDRCryptoError.invalidEpoch
    }

    /// Initiates in-session post-compromise PQC key rotation (`RekeyRequest`, `0x04`).
    public mutating func initiateRekey(now: Date = Date()) throws -> Data {
        guard currentEpoch < UInt32.max else {
            throw ZDRCryptoError.invalidEpoch
        }
        let targetEpoch = currentEpoch + 1
        let eph = try XWingKeypair()
        pendingRekey = PendingRekeyState(targetEpoch: targetEpoch, ephemeralKey: eph)

        var payload = Data(capacity: 4 + ZDRRemoteConstants.xwingPublicKeyLength)
        var nextBE = targetEpoch.bigEndian
        withUnsafeBytes(of: &nextBE) { payload.append(contentsOf: $0) }
        payload.append(eph.publicKeyRaw)

        return try seal(frameType: .rekeyRequest, plaintext: payload, now: now)
    }

    /// Handles peer `RekeyRequest (0x04)` plaintext, sends encrypted `RekeyResponse (0x05)` under the
    /// current epoch, then promotes the session to `epoch + 1` with a 5-second drain window for `epoch`.
    public mutating func handleRekeyRequest(
        _ payload: Data,
        now: Date = Date()
    ) throws -> Data {
        guard payload.count == 4 + ZDRRemoteConstants.xwingPublicKeyLength else {
            throw ZDRCryptoError.invalidEncoding
        }
        let requestedEpoch = payload.withUnsafeBytes { raw -> UInt32 in
            raw.loadUnaligned(as: UInt32.self).bigEndian
        }
        guard currentEpoch < UInt32.max, requestedEpoch == currentEpoch + 1 else {
            throw ZDRCryptoError.invalidEpoch
        }
        let windowStart = now.addingTimeInterval(-ZDRRemoteConstants.peerRekeyFloodWindowSeconds)
        peerRekeyTimestamps.removeAll { $0 < windowStart }
        guard peerRekeyTimestamps.count < ZDRRemoteConstants.peerRekeyFloodMaxCount else {
            throw ZDRCryptoError.rekeyRateLimited
        }
        let peerEphPK = Data(payload.dropFirst(4))
        var (ssRekey, ctRekey) = try XWingKeypair.encapsulate(to: peerEphPK)
        defer { zeroize(&ssRekey) }

        var responsePayload = Data(capacity: 4 + ZDRRemoteConstants.xwingCiphertextLength)
        var nextBE = requestedEpoch.bigEndian
        withUnsafeBytes(of: &nextBE) { responsePayload.append(contentsOf: $0) }
        responsePayload.append(ctRekey)

        // Encrypt RekeyResponse under current epoch BEFORE promoting keys.
        let responseFrame = try seal(frameType: .rekeyResponse, plaintext: responsePayload, now: now)
        peerRekeyTimestamps.append(now)
        promoteEpoch(nextEpoch: requestedEpoch, ssRekey: ssRekey, now: now)
        return responseFrame
    }

    /// Completes initiator-side key rotation upon receiving decrypted `RekeyResponse (0x05)`.
    public mutating func handleRekeyResponse(
        _ payload: Data,
        now: Date = Date()
    ) throws {
        guard let pending = pendingRekey else {
            throw ZDRCryptoError.invalidEpoch
        }
        defer { pendingRekey = nil }

        guard payload.count == 4 + ZDRRemoteConstants.xwingCiphertextLength else {
            throw ZDRCryptoError.invalidEncoding
        }
        let responseEpoch = payload.withUnsafeBytes { raw -> UInt32 in
            raw.loadUnaligned(as: UInt32.self).bigEndian
        }
        guard currentEpoch < UInt32.max,
              responseEpoch == pending.targetEpoch,
              responseEpoch == currentEpoch + 1
        else {
            throw ZDRCryptoError.invalidEpoch
        }
        let ctRekey = Data(payload.dropFirst(4))
        var ssRekey = try pending.ephemeralKey.decapsulate(ctRekey)
        defer { zeroize(&ssRekey) }

        promoteEpoch(nextEpoch: responseEpoch, ssRekey: ssRekey, now: now)
    }

    public mutating func zeroizeKeys() {
        sendSymmetricKey = nil
        zeroize(&sendIV)
        recvSymmetricKey = nil
        zeroize(&recvIV)
        zeroize(&rekeySecret)
        if var drain = previousDrain {
            previousDrain = nil
            drain.zeroizeAll()
        }
        pendingRekey = nil
        peerRekeyTimestamps.removeAll()
    }

    private mutating func promoteEpoch(nextEpoch: UInt32, ssRekey: Data, now: Date) {
        pendingRekey = nil
        var prkNext = ZDRRemoteKeySchedule.extractPRK(salt: rekeySecret, ikm: ssRekey)
        defer { zeroize(&prkNext) }

        var nextKeys = ZDRRemoteKeySchedule.deriveEpochKeys(
            prk: prkNext,
            epoch: nextEpoch,
            includeConfirmKey: false
        )

        // Retain old receive keys for 5 seconds so already-in-flight frames decrypt cleanly.
        if var drain = previousDrain {
            previousDrain = nil
            drain.zeroizeAll()
        }
        previousDrain = PreviousEpochDrain(
            epoch: currentEpoch,
            recvKey: recvSymmetricKey,
            recvIV: recvIV,
            recvWindow: recvWindow,
            expiresAt: now.addingTimeInterval(ZDRRemoteConstants.rekeyDrainGraceSeconds)
        )

        sendSymmetricKey = nil
        zeroize(&sendIV)
        zeroize(&rekeySecret)

        currentEpoch = nextEpoch
        sendSequence = 0
        bytesSentInEpoch = 0
        epochStartedAt = now
        rekeySecret = nextKeys.rekeySecret
        recvWindow = ReplayWindow(strictMonotonic: recvWindow.strictMonotonic)

        switch role {
        case .client:
            sendSymmetricKey = SymmetricKey(data: nextKeys.keyC2S)
            sendIV = nextKeys.ivC2S
            recvSymmetricKey = SymmetricKey(data: nextKeys.keyS2C)
            recvIV = nextKeys.ivS2C
        case .harness:
            sendSymmetricKey = SymmetricKey(data: nextKeys.keyS2C)
            sendIV = nextKeys.ivS2C
            recvSymmetricKey = SymmetricKey(data: nextKeys.keyC2S)
            recvIV = nextKeys.ivC2S
        }
        zeroize(&nextKeys.keyC2S)
        zeroize(&nextKeys.keyS2C)
    }

    private mutating func purgeExpiredDrain(now: Date) {
        if let expiresAt = previousDrain?.expiresAt, now > expiresAt {
            if var drain = previousDrain {
                previousDrain = nil
                drain.zeroizeAll()
            }
        }
    }
}
