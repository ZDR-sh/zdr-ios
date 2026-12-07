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
    public static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func decode(_ string: String) -> Data? {
        guard !string.isEmpty else { return Data() }
        // Reject padding, whitespace, or non-base64url bytes strictly.
        for byte in string.utf8 {
            let isAlphaNum =
                (byte >= 0x41 && byte <= 0x5A) ||
                (byte >= 0x61 && byte <= 0x7A) ||
                (byte >= 0x30 && byte <= 0x39)
            if !isAlphaNum && byte != 0x2D && byte != 0x5F {
                return nil
            }
        }
        let remainder = string.count % 4
        if remainder == 1 {
            return nil
        }
        var standard = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        if remainder > 0 {
            standard.append(String(repeating: "=", count: 4 - remainder))
        }
        guard let decoded = Data(base64Encoded: standard) else {
            return nil
        }
        // Enforce canonical encoding (no non-zero trailing pad bits).
        guard encode(decoded) == string else {
            return nil
        }
        return decoded
    }
}

/// Strict lowercase hexadecimal codec.
public enum ZDRHex: Sendable {
    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    public static func encode(_ data: Data) -> String {
        var out = [UInt8]()
        out.reserveCapacity(data.count * 2)
        for byte in data {
            out.append(hexDigits[Int(byte >> 4)])
            out.append(hexDigits[Int(byte & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    public static func decode(_ string: String) -> Data? {
        let utf8 = Array(string.utf8)
        guard utf8.count % 2 == 0 else { return nil }
        var out = Data(capacity: utf8.count / 2)
        var i = 0
        while i < utf8.count {
            guard let hi = nibble(utf8[i]), let lo = nibble(utf8[i + 1]) else {
                return nil
            }
            out.append((hi << 4) | lo)
            i += 2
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
            guard let base = rawBuffer.baseAddress else { return }
            _ = memset_s(base, rawBuffer.count, 0, rawBuffer.count)
        }
        data.removeAll(keepingCapacity: false)
    }
}

/// Generates cryptographically secure random bytes from the OS CSPRNG.
public func zdrRandomBytes(count: Int) throws -> Data {
    precondition(count >= 0, "count must be non-negative")
    if count == 0 { return Data() }
    var data = Data(count: count)
    let status = data.withUnsafeMutableBytes { rawPtr -> OSStatus in
        guard let base = rawPtr.baseAddress else { return errSecParam }
        return SecRandomCopyBytes(kSecRandomDefault, count, base)
    }
    guard status == errSecSuccess else {
        throw ZDRCryptoError.randomGenerationFailed
    }
    return data
}
