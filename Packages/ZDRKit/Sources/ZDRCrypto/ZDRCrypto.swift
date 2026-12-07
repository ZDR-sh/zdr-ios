import CryptoKit
import Foundation
import Security

public enum ZDRCryptoModule: Sendable {
    public static let version = "0.1.0"
}

/// Plain-English user-facing errors (zero cryptographic jargon, em dashes, or emojis).
public enum ZDRCryptoError: Error, LocalizedError, Sendable, Equatable {
    case randomGenerationFailed
    case keychainFailure(status: Int32)
    case hardwareKeyUnavailable
    case invalidEncoding
    case invalidKeyLength
    case invalidSignature
    case authenticationFailed
    case invalidFrameHeader
    case frameTooLarge
    case unexpectedFrameDirection
    case replayDetected
    case sessionRekeyRequired
    case rekeyRateLimited
    case invalidEpoch
    case invalidPairingQR
    case pairingExpired
    case disallowedLocalAddress
    case fingerprintMismatch
    case handshakeClockSkew
    case deviceRevoked
    case invalidVaultIdentifier
    case deviceAuthenticationUnavailable

    public var errorDescription: String? {
        switch self {
        case .randomGenerationFailed:
            return "Could not generate a secure random value."
        case .keychainFailure:
            return "Could not access protected device storage."
        case .hardwareKeyUnavailable:
            return "Device key hardware is unavailable. Unlock your device and try again."
        case .invalidEncoding:
            return "Received data could not be decoded."
        case .invalidKeyLength:
            return "Key data has an unexpected size."
        case .invalidSignature:
            return "Device identity verification failed."
        case .authenticationFailed:
            return "Message verification failed. Connection closed."
        case .invalidFrameHeader:
            return "Received a malformed message from the remote computer."
        case .frameTooLarge:
            return "Message exceeds the maximum allowed size."
        case .unexpectedFrameDirection:
            return "Received an unexpected message direction."
        case .replayDetected:
            return "Duplicate or out-of-order message rejected."
        case .sessionRekeyRequired:
            return "Session key refresh required. Reconnect to continue."
        case .rekeyRateLimited:
            return "Too many session key refreshes. Connection closed."
        case .invalidEpoch:
            return "Session key state is out of sync."
        case .invalidPairingQR:
            return "This pairing code is not valid."
        case .pairingExpired:
            return "This pairing code has expired. Generate a new code on your computer."
        case .disallowedLocalAddress:
            return "Pairing codes may only reference local or private network addresses."
        case .fingerprintMismatch:
            return "Computer identity did not match the scanned pairing code."
        case .handshakeClockSkew:
            return "Device clocks differ too much to complete connection."
        case .deviceRevoked:
            return "This device is no longer paired with that computer."
        case .invalidVaultIdentifier:
            return "Local storage identifier is not valid."
        case .deviceAuthenticationUnavailable:
            return "Face ID, Touch ID, or a device passcode is required to approve this action."
        }
    }
}

/// Strict unpadded RFC 4648 Section 5 Base64URL codec.
public enum ZDRBase64URL: Sendable {
    private static let encodeTable: [UInt8] = Array(
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8
    )

    public static func encode(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }
        let fullGroups = data.count / 3
        let rem = data.count % 3
        let outLen = fullGroups * 4 + (rem == 0 ? 0 : rem + 1)
        var out = [UInt8](repeating: 0, count: outLen)

        data.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: UInt8.self)
            var inIdx = 0
            var outIdx = 0
            let fullBytes = fullGroups * 3
            while inIdx < fullBytes {
                let b0 = src[inIdx]
                let b1 = src[inIdx + 1]
                let b2 = src[inIdx + 2]
                out[outIdx] = encodeTable[Int(b0 >> 2)]
                out[outIdx + 1] = encodeTable[Int(((b0 & 0x03) << 4) | (b1 >> 4))]
                out[outIdx + 2] = encodeTable[Int(((b1 & 0x0F) << 2) | (b2 >> 6))]
                out[outIdx + 3] = encodeTable[Int(b2 & 0x3F)]
                inIdx += 3
                outIdx += 4
            }
            if rem == 1 {
                let b0 = src[inIdx]
                out[outIdx] = encodeTable[Int(b0 >> 2)]
                out[outIdx + 1] = encodeTable[Int((b0 & 0x03) << 4)]
            } else if rem == 2 {
                let b0 = src[inIdx]
                let b1 = src[inIdx + 1]
                out[outIdx] = encodeTable[Int(b0 >> 2)]
                out[outIdx + 1] = encodeTable[Int(((b0 & 0x03) << 4) | (b1 >> 4))]
                out[outIdx + 2] = encodeTable[Int((b1 & 0x0F) << 2)]
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    public static func decode(_ string: String) -> Data? {
        let utf8 = string.utf8
        let count = utf8.count
        guard count > 0 else { return Data() }
        let rem = count & 3
        guard rem != 1 else { return nil }

        let outLen = (count >> 2) * 3 + (rem == 0 ? 0 : rem - 1)
        var out = Data(count: outLen)

        let ok = out.withUnsafeMutableBytes { dstRaw -> Bool in
            let dst = dstRaw.bindMemory(to: UInt8.self)
            var iter = utf8.makeIterator()
            var outIdx = 0
            let fullGroups = count >> 2

            for _ in 0..<fullGroups {
                guard let c0 = iter.next(), let v0 = decodeSextet(c0),
                      let c1 = iter.next(), let v1 = decodeSextet(c1),
                      let c2 = iter.next(), let v2 = decodeSextet(c2),
                      let c3 = iter.next(), let v3 = decodeSextet(c3)
                else {
                    return false
                }
                dst[outIdx] = (v0 << 2) | (v1 >> 4)
                dst[outIdx + 1] = ((v1 & 0x0F) << 4) | (v2 >> 2)
                dst[outIdx + 2] = ((v2 & 0x03) << 6) | v3
                outIdx += 3
            }

            if rem == 2 {
                guard let c0 = iter.next(), let v0 = decodeSextet(c0),
                      let c1 = iter.next(), let v1 = decodeSextet(c1),
                      (v1 & 0x0F) == 0 // Enforce canonical encoding (zero trailing pad bits).
                else {
                    return false
                }
                dst[outIdx] = (v0 << 2) | (v1 >> 4)
            } else if rem == 3 {
                guard let c0 = iter.next(), let v0 = decodeSextet(c0),
                      let c1 = iter.next(), let v1 = decodeSextet(c1),
                      let c2 = iter.next(), let v2 = decodeSextet(c2),
                      (v2 & 0x03) == 0 // Enforce canonical encoding (zero trailing pad bits).
                else {
                    return false
                }
                dst[outIdx] = (v0 << 2) | (v1 >> 4)
                dst[outIdx + 1] = ((v1 & 0x0F) << 4) | (v2 >> 2)
            }
            return true
        }
        return ok ? out : nil
    }

    @inline(__always)
    private static func decodeSextet(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x41...0x5A: return byte - 0x41         // A-Z
        case 0x61...0x7A: return byte - 0x61 + 26    // a-z
        case 0x30...0x39: return byte - 0x30 + 52    // 0-9
        case 0x2D: return 62                         // -
        case 0x5F: return 63                         // _
        default: return nil
        }
    }
}

/// Strict lowercase hexadecimal codec.
public enum ZDRHex: Sendable {
    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    public static func encode(_ data: Data) -> String {
        data.withUnsafeBytes { encode($0) }
    }

    internal static func encode(_ raw: UnsafeRawBufferPointer) -> String {
        let bytes = raw.bindMemory(to: UInt8.self)
        var out = [UInt8](repeating: 0, count: bytes.count * 2)
        for idx in 0..<bytes.count {
            let byte = bytes[idx]
            out[idx * 2] = hexDigits[Int(byte >> 4)]
            out[idx * 2 + 1] = hexDigits[Int(byte & 0x0F)]
        }
        return String(decoding: out, as: UTF8.self)
    }

    public static func decode(_ string: String) -> Data? {
        let utf8 = string.utf8
        guard utf8.count % 2 == 0 else { return nil }
        var out = Data(capacity: utf8.count / 2)
        var iter = utf8.makeIterator()
        while let hiByte = iter.next(), let loByte = iter.next() {
            guard let hi = nibble(hiByte), let lo = nibble(loByte) else {
                return nil
            }
            out.append((hi << 4) | lo)
        }
        return out
    }

    private static func nibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x61...0x66: return byte - 0x61 + 10
        case 0x41...0x46: return byte - 0x41 + 10
        default: return nil
        }
    }
}

/// Constant-time equality checks for cryptographic secrets, digests, and tags.
public enum ZDRConstantTime: Sendable {
    public static func equals(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        lhs.withUnsafeBytes { lPtr in
            rhs.withUnsafeBytes { rPtr in
                let lBytes = lPtr.bindMemory(to: UInt8.self)
                let rBytes = rPtr.bindMemory(to: UInt8.self)
                for idx in 0..<lBytes.count {
                    diff |= lBytes[idx] ^ rBytes[idx]
                }
            }
        }
        return diff == 0
    }

    public static func equals(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for idx in 0..<lhs.count {
            diff |= lhs[idx] ^ rhs[idx]
        }
        return diff == 0
    }
}

/// Best-effort in-place zeroization of mutable secret buffers.
public func zeroize(_ data: inout Data) {
    if !data.isEmpty {
        data.withUnsafeMutableBytes { rawBuffer in
            if let base = rawBuffer.baseAddress {
                _ = memset_s(base, rawBuffer.count, 0, rawBuffer.count)
            }
        }
        data.removeAll(keepingCapacity: false)
    }
}

/// Generates cryptographically secure random bytes from the OS CSPRNG.
public func zdrRandomBytes(count: Int) throws -> Data {
    try zdrRandomBytes(count: count) { byteCount, base in
        SecRandomCopyBytes(kSecRandomDefault, byteCount, base)
    }
}

internal func zdrRandomBytes(
    count: Int,
    generator: (Int, UnsafeMutableRawPointer) -> OSStatus
) throws -> Data {
    precondition(count >= 0, "count must be non-negative")
    if count == 0 { return Data() }
    var data = Data(count: count)
    let status = data.withUnsafeMutableBytes { rawPtr -> OSStatus in
        rawPtr.baseAddress.map { generator(count, $0) } ?? errSecParam
    }
    guard status == errSecSuccess else {
        throw ZDRCryptoError.randomGenerationFailed
    }
    return data
}
