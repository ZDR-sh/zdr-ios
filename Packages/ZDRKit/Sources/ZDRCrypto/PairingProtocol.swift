import CryptoKit
import Darwin
import Foundation

/// Validated contents of a `zdr://pair/v1?...` pairing QR code.
public struct PairingQRPayload: Sendable, Equatable {
    public static let hardcodedRelayBaseURL = URL(string: "wss://api.zdr.sh/v1/remote/relay")!
    public static let maxURIBytes = 512

    public let harnessIDRaw: Data
    public let harnessID: String
    public let fingerprint: Data
    public let pairingToken: Data
    public let expiresAt: Date
    public let lanEndpoint: String?
    public let relayRoomID: Data?
    public let displayName: String

    public init(
        harnessIDRaw: Data,
        fingerprint: Data,
        pairingToken: Data,
        expiresAt: Date,
        lanEndpoint: String?,
        relayRoomID: Data?,
        displayName: String
    ) {
        self.harnessIDRaw = harnessIDRaw
        self.harnessID = "hns-" + ZDRHex.encode(harnessIDRaw)
        self.fingerprint = fingerprint
        self.pairingToken = pairingToken
        self.expiresAt = expiresAt
        self.lanEndpoint = lanEndpoint
        self.relayRoomID = relayRoomID
        self.displayName = displayName
    }
}

/// Strict fail-closed parser & builder for `zdr://pair/v1?...` QR URIs.
public enum PairingQRParser: Sendable {
    private static let allowedQueryKeys: Set<String> = [
        "hid", "fp", "pt", "exp", "lan", "relay", "name"
    ]

    public static func parse(
        _ uriString: String,
        now: Date = Date(),
        allowLoopback: Bool = false,
        allowDiscoveryOnly: Bool = false
    ) throws -> PairingQRPayload {
        guard !uriString.isEmpty, uriString.utf8.count <= PairingQRPayload.maxURIBytes else {
            throw ZDRCryptoError.invalidPairingQR
        }
        guard !containsControlOrBidi(uriString) else {
            throw ZDRCryptoError.invalidPairingQR
        }

        guard let components = URLComponents(string: uriString),
              components.scheme?.lowercased() == "zdr",
              components.host?.lowercased() == "pair",
              components.path == "/v1",
              components.user == nil,
              components.password == nil,
              components.port == nil,
              components.fragment == nil,
              let queryItems = components.queryItems,
              !queryItems.isEmpty
        else {
            throw ZDRCryptoError.invalidPairingQR
        }

        var params: [String: String] = [:]
        for item in queryItems {
            guard allowedQueryKeys.contains(item.name),
                  params[item.name] == nil,
                  let value = item.value,
                  !value.isEmpty
            else {
                throw ZDRCryptoError.invalidPairingQR
            }
            params[item.name] = value
        }

        guard let hidStr = params["hid"],
              let fpStr = params["fp"],
              let ptStr = params["pt"],
              let expStr = params["exp"],
              hidStr.utf8.count == 22,
              fpStr.utf8.count == 43,
              ptStr.utf8.count == 43,
              expStr.utf8.count <= 16,
              expStr.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
              let hidRaw = ZDRBase64URL.decode(hidStr),
              let fpRaw = ZDRBase64URL.decode(fpStr),
              let ptRaw = ZDRBase64URL.decode(ptStr),
              hidRaw.count == 16,
              fpRaw.count == 32,
              ptRaw.count == 32,
              let expUnix = Int64(expStr)
        else {
            throw ZDRCryptoError.invalidPairingQR
        }

        let nowUnix = Int64(now.timeIntervalSince1970)
        // Enforce 120s pairing window with small clock-skew allowance (-10s .. +180s).
        if expUnix < nowUnix - 10 {
            throw ZDRCryptoError.pairingExpired
        }
        if expUnix > nowUnix + 180 {
            throw ZDRCryptoError.invalidPairingQR
        }

        var validatedLAN: String? = nil
        if let lanRaw = params["lan"] {
            guard isAllowedLocalEndpoint(lanRaw, allowLoopback: allowLoopback) else {
                throw ZDRCryptoError.disallowedLocalAddress
            }
            validatedLAN = lanRaw
        }

        var relayRoomID: Data? = nil
        if let relayStr = params["relay"] {
            guard relayStr.utf8.count == 22,
                  let decoded = ZDRBase64URL.decode(relayStr),
                  decoded.count == 16
            else {
                throw ZDRCryptoError.invalidPairingQR
            }
            relayRoomID = decoded
        }

        if validatedLAN == nil && relayRoomID == nil && !allowDiscoveryOnly {
            throw ZDRCryptoError.invalidPairingQR
        }

        let displayName: String
        if let rawName = params["name"] {
            let decodedName = rawName.replacingOccurrences(of: "+", with: " ")
            let cleaned = sanitizeDisplayName(decodedName)
            displayName = cleaned.isEmpty ? "Paired computer" : cleaned
        } else {
            displayName = "Paired computer"
        }

        return PairingQRPayload(
            harnessIDRaw: hidRaw,
            fingerprint: fpRaw,
            pairingToken: ptRaw,
            expiresAt: Date(timeIntervalSince1970: TimeInterval(expUnix)),
            lanEndpoint: validatedLAN,
            relayRoomID: relayRoomID,
            displayName: displayName
        )
    }

    public static func buildURI(
        harnessIDRaw: Data,
        fingerprint: Data,
        pairingToken: Data,
        expiresAtUnixSeconds: Int64,
        lanEndpoint: String? = nil,
        relayRoomID: Data? = nil,
        displayName: String? = nil
    ) throws -> String {
        guard harnessIDRaw.count == 16,
              fingerprint.count == 32,
              pairingToken.count == 32
        else {
            throw ZDRCryptoError.invalidKeyLength
        }
        var items: [URLQueryItem] = [
            URLQueryItem(name: "hid", value: ZDRBase64URL.encode(harnessIDRaw)),
            URLQueryItem(name: "fp", value: ZDRBase64URL.encode(fingerprint)),
            URLQueryItem(name: "pt", value: ZDRBase64URL.encode(pairingToken)),
            URLQueryItem(name: "exp", value: String(expiresAtUnixSeconds))
        ]
        if let lanEndpoint {
            items.append(URLQueryItem(name: "lan", value: lanEndpoint))
        }
        if let relayRoomID {
            guard relayRoomID.count == 16 else { throw ZDRCryptoError.invalidKeyLength }
            items.append(URLQueryItem(name: "relay", value: ZDRBase64URL.encode(relayRoomID)))
        }
        if let displayName {
            let cleaned = sanitizeDisplayName(displayName)
            if !cleaned.isEmpty {
                items.append(URLQueryItem(name: "name", value: cleaned))
            }
        }
        var components = URLComponents()
        components.scheme = "zdr"
        components.host = "pair"
        components.path = "/v1"
        components.queryItems = items
        guard let result = components.string, result.utf8.count <= PairingQRPayload.maxURIBytes else {
            throw ZDRCryptoError.invalidPairingQR
        }
        return result
    }

    public static func isAllowedLocalEndpoint(_ endpoint: String, allowLoopback: Bool) -> Bool {
        guard !endpoint.isEmpty, endpoint.count <= 128, !containsControlOrBidi(endpoint) else {
            return false
        }
        // Reject URL delimiters, backslashes, whitespace, or credentials.
        if endpoint.contains("/") || endpoint.contains("\\") || endpoint.contains("@")
            || endpoint.contains("?") || endpoint.contains("#")
            || endpoint.contains(where: \.isWhitespace) {
            return false
        }

        let host: String
        let portString: String

        if endpoint.hasPrefix("[") {
            // Bracketed IPv6: [fd00::1]:4195
            guard let closingBracket = endpoint.firstIndex(of: "]") else { return false }
            let afterBracket = endpoint.index(after: closingBracket)
            guard afterBracket < endpoint.endIndex, endpoint[afterBracket] == ":" else { return false }
            host = String(endpoint[endpoint.index(after: endpoint.startIndex)..<closingBracket])
            portString = String(endpoint[endpoint.index(after: afterBracket)...])
        } else {
            let parts = endpoint.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2 else { return false }
            host = String(parts[0])
            portString = String(parts[1])
        }

        guard !portString.isEmpty,
              portString.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
              let port = UInt16(portString),
              port >= 1024
        else {
            return false
        }

        return isAllowedPrivateOrLocalHost(host, allowLoopback: allowLoopback)
    }

    private static func isAllowedPrivateOrLocalHost(_ host: String, allowLoopback: Bool) -> Bool {
        // 1. IPv4 check via inet_pton
        var v4 = in_addr()
        if host.withCString({ inet_pton(AF_INET, $0, &v4) }) == 1 {
            let ip = UInt32(bigEndian: v4.s_addr)
            let b0 = UInt8((ip >> 24) & 0xFF)
            let b1 = UInt8((ip >> 16) & 0xFF)
            if b0 == 10 { return true }                              // 10.0.0.0/8 (RFC 1918)
            if b0 == 172 && (16...31).contains(b1) { return true }   // 172.16.0.0/12 (RFC 1918)
            if b0 == 192 && b1 == 168 { return true }                // 192.168.0.0/16 (RFC 1918)
            if b0 == 100 && (64...127).contains(b1) { return true }  // 100.64.0.0/10 (Tailscale / CGNAT)
            if b0 == 169 && b1 == 254 { return true }                // 169.254.0.0/16 (Link-local)
            if allowLoopback && b0 == 127 && b1 == 0 && ((ip >> 8) & 0xFF) == 0 && (ip & 0xFF) == 1 {
                return true                                          // 127.0.0.1 (Simulator debug only)
            }
            return false
        }

        // 2. IPv6 check via inet_pton (zone ID permitted ONLY on link-local fe80::/10)
        let v6Host: String
        let hasZoneID: Bool
        if let pctIdx = host.firstIndex(of: "%") {
            let zone = String(host[host.index(after: pctIdx)...])
            guard !zone.isEmpty,
                  zone.count <= 16,
                  zone.utf8.allSatisfy({ b in
                      (b >= 0x41 && b <= 0x5A)
                          || (b >= 0x61 && b <= 0x7A)
                          || (b >= 0x30 && b <= 0x39)
                          || b == 0x2D || b == 0x5F || b == 0x2E
                  })
            else {
                return false
            }
            v6Host = String(host[..<pctIdx])
            hasZoneID = true
        } else {
            v6Host = host
            hasZoneID = false
        }
        var v6 = in6_addr()
        if v6Host.withCString({ inet_pton(AF_INET6, $0, &v6) }) == 1 {
            return withUnsafeBytes(of: &v6) { raw -> Bool in
                let bytes = raw.bindMemory(to: UInt8.self)
                let isULA = (bytes[0] & 0xFE) == 0xFC                          // fc00::/7
                let isLinkLocal = bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 // fe80::/10
                let isLoopback = bytes[15] == 1 && (0..<15).allSatisfy { bytes[$0] == 0 }
                if hasZoneID {
                    return isLinkLocal
                }
                return isULA || isLinkLocal || (allowLoopback && isLoopback)
            }
        }

        // 3. Bonjour single-label `.local` hostname: ^[A-Za-z0-9-]{1,63}\.local$
        let lower = host.lowercased()
        if lower.hasSuffix(".local") {
            let label = String(lower.dropLast(".local".count))
            guard !label.isEmpty,
                  label.count <= 63,
                  !label.hasPrefix("-"),
                  !label.hasSuffix("-"),
                  label.utf8.allSatisfy({ b in
                      (b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39) || b == 0x2D
                  })
            else {
                return false
            }
            return true
        }

        return false
    }

    private static func containsControlOrBidi(_ value: String) -> Bool {
        for scalar in value.unicodeScalars {
            let v = scalar.value
            if v <= 0x1F || (v >= 0x7F && v <= 0x9F) { return true }
            if (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v) { return true }
            if v == 0x200E || v == 0x200F || v == 0x061C { return true }
            if (0x200B...0x200D).contains(v) || v == 0xFEFF || v == 0x00AD || v == 0x2060 { return true }
            if (0xE0000...0xE007F).contains(v) { return true }
        }
        return false
    }

    internal static func sanitizeDisplayName(_ raw: String) -> String {
        let view = raw.unicodeScalars
        var scalars: [UnicodeScalar] = []
        scalars.reserveCapacity(min(view.count, 32))
        var idx = view.startIndex
        while idx < view.endIndex && scalars.count < 32 {
            let scalar = view[idx]
            let v = scalar.value
            if v == 0x1B {
                let next = view.index(after: idx)
                if next < view.endIndex && view[next].value == 0x5B {
                    var j = view.index(after: next)
                    while j < view.endIndex {
                        let cj = view[j].value
                        if cj >= 0x40 && cj <= 0x7E {
                            j = view.index(after: j)
                            break
                        }
                        if !(cj >= 0x20 && cj <= 0x3F) {
                            break
                        }
                        j = view.index(after: j)
                    }
                    idx = j
                    continue
                }
                if next < view.endIndex && view[next].value == 0x5D {
                    var j = view.index(after: next)
                    while j < view.endIndex {
                        let cj = view[j].value
                        if cj == 0x07 || cj == 0x9C {
                            j = view.index(after: j)
                            break
                        }
                        if cj == 0x1B {
                            let afterEsc = view.index(after: j)
                            if afterEsc < view.endIndex && view[afterEsc].value == 0x5C {
                                j = view.index(after: afterEsc)
                                break
                            }
                        }
                        j = view.index(after: j)
                    }
                    idx = j
                    continue
                }
            }
            idx = view.index(after: idx)
            if v <= 0x1F || (v >= 0x7F && v <= 0x9F) { continue }
            if (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v) { continue }
            if v == 0x200E || v == 0x200F || v == 0x061C { continue }
            if (0x200B...0x200D).contains(v) || v == 0xFEFF || v == 0x00AD || v == 0x2060 { continue }
            if (0xE0000...0xE007F).contains(v) { continue }
            scalars.append(scalar)
        }
        return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - Pairing Crypto Primitives

public enum PairingCrypto: Sendable {
    public static let respSigContext = Data("zdr-pair-v1-resp".utf8)
    public static let confirmSigContext = Data("zdr-pair-v1-confirm".utf8)
    public static let completeSigContext = Data("zdr-pair-v1-complete".utf8)

    public static func computeFingerprint(harnessSigPK: Data, harnessStaticKemPK: Data) -> Data {
        var hasher = SHA3_256()
        hasher.update(data: harnessSigPK)
        hasher.update(data: harnessStaticKemPK)
        return Data(hasher.finalize())
    }

    public static func computeSASCode(
        fingerprint: Data,
        clientSigPKHash: Data,
        clientPairNonce: Data,
        serverPairNonce: Data,
        sharedSecret: Data
    ) -> String {
        var hasher = SHA3_256()
        hasher.update(data: Data("zdr-pair-v1-sas\0".utf8))
        hasher.update(data: fingerprint)
        hasher.update(data: clientSigPKHash)
        hasher.update(data: clientPairNonce)
        hasher.update(data: serverPairNonce)
        hasher.update(data: sharedSecret)
        let value = hasher.finalize().withUnsafeBytes { raw -> UInt32 in
            raw.loadUnaligned(as: UInt32.self).bigEndian
        }
        let mod = value % 1_000_000
        let raw = String(mod)
        if raw.count < 6 {
            return String(repeating: "0", count: 6 - raw.count) + raw
        }
        return raw
    }

    public static func formatSASForDisplay(_ sixDigitCode: String) -> String {
        guard sixDigitCode.count == 6 else { return sixDigitCode }
        let idx = sixDigitCode.index(sixDigitCode.startIndex, offsetBy: 3)
        return "\(sixDigitCode[..<idx]) \(sixDigitCode[idx...])"
    }

    public static func derivePairPSK(
        sharedSecret: Data,
        pairingToken: Data,
        transcript: Data,
        harnessIDRaw: Data,
        deviceID: String
    ) -> Data {
        var ikm = Data(capacity: sharedSecret.count + pairingToken.count)
        ikm.append(sharedSecret)
        ikm.append(pairingToken)
        defer { zeroize(&ikm) }

        var info = Data("zdr-pair-v1-psk\0".utf8)
        info.append(harnessIDRaw)
        info.append(Data(deviceID.utf8))

        return ZDRRemoteKeySchedule.deriveKey(
            ikm: ikm,
            salt: transcript,
            info: info,
            outputByteCount: 32
        )
    }

    public static func deriveRelayRoomID(harnessIDRaw: Data, deviceID: String) -> String {
        var hasher = SHA3_256()
        hasher.update(data: Data("zdr-relay-room-v1\0".utf8))
        hasher.update(data: harnessIDRaw)
        hasher.update(data: Data(deviceID.utf8))
        return hasher.finalize().withUnsafeBytes { ZDRHex.encode($0) }
    }

    static func canonicalPairInitBytes(
        harnessIDRaw: Data,
        deviceID: String,
        deviceName: String,
        clientSigPK: Data,
        clientEphKemPK: Data,
        clientPairNonce: Data
    ) -> Data {
        let devIDBytes = Data(deviceID.utf8)
        let devNameBytes = Data(deviceName.utf8)
        var out = Data(
            capacity: harnessIDRaw.count
                + 2 + devIDBytes.count
                + 2 + devNameBytes.count
                + clientSigPK.count
                + clientEphKemPK.count
                + clientPairNonce.count
        )
        out.append(harnessIDRaw)
        appendLengthPrefixed(&out, devIDBytes)
        appendLengthPrefixed(&out, devNameBytes)
        out.append(clientSigPK)
        out.append(clientEphKemPK)
        out.append(clientPairNonce)
        return out
    }

    static func computePairTranscript(
        harnessIDRaw: Data,
        fingerprint: Data,
        clientSigPKHash: Data,
        clientEphKemPK: Data,
        ctPair: Data,
        clientPairNonce: Data,
        serverPairNonce: Data
    ) -> Data {
        var h = SHA3_256()
        h.update(data: Data("zdr-pair-v1-transcript\0".utf8))
        h.update(data: harnessIDRaw)
        h.update(data: fingerprint)
        h.update(data: clientSigPKHash)
        h.update(data: clientEphKemPK)
        h.update(data: ctPair)
        h.update(data: clientPairNonce)
        h.update(data: serverPairNonce)
        return Data(h.finalize())
    }

    private static func appendLengthPrefixed(_ out: inout Data, _ bytes: Data) {
        var lenBE = UInt16(min(bytes.count, Int(UInt16.max))).bigEndian
        withUnsafeBytes(of: &lenBE) { out.append(contentsOf: $0) }
        out.append(bytes.prefix(Int(UInt16.max)))
    }
}

// MARK: - Pairing Wire Messages

public struct PairInitMessage: Codable, Sendable, Equatable {
    public let type: String
    public let version: String
    public let hid: String
    public let deviceID: String
    public let deviceName: String
    public let clientSigPK: String
    public let clientEphKemPK: String
    public let clientPairNonce: String
    public let pairMacC: String

    enum CodingKeys: String, CodingKey {
        case type
        case version
        case hid
        case deviceID = "device_id"
        case deviceName = "device_name"
        case clientSigPK = "client_sig_pk"
        case clientEphKemPK = "client_eph_pk"
        case clientPairNonce = "client_pair_nonce"
        case pairMacC = "pair_mac_c"
    }
}

public struct PairResponseMessage: Codable, Sendable, Equatable {
    public let type: String
    public let version: String
    public let harnessSigPK: String
    public let harnessStaticKemPK: String
    public let ctPair: String
    public let serverPairNonce: String
    public let harnessSig: String
    public let pairMacS: String

    enum CodingKeys: String, CodingKey {
        case type
        case version
        case harnessSigPK = "harness_sig_pk"
        case harnessStaticKemPK = "harness_static_kem_pk"
        case ctPair = "ct_pair"
        case serverPairNonce = "server_pair_nonce"
        case harnessSig = "harness_sig"
        case pairMacS = "pair_mac_s"
    }
}

public struct PairConfirmMessage: Codable, Sendable, Equatable {
    public let type: String
    public let clientConfirmSig: String

    enum CodingKeys: String, CodingKey {
        case type
        case clientConfirmSig = "client_confirm_sig"
    }
}

public struct PairCompleteMessage: Codable, Sendable, Equatable {
    public let type: String
    public let harnessConfirmSig: String

    enum CodingKeys: String, CodingKey {
        case type
        case harnessConfirmSig = "harness_confirm_sig"
    }
}

// MARK: - Pairing State Machines (Client & Harness)

public struct PairingClientSession: Sendable {
    private let qr: PairingQRPayload
    private let deviceID: String
    private let clientSigPKHash: Data
    private let clientPairNonce: Data
    private var ephemeralKey: XWingKeypair?
    private var pairingToken: Data

    private var harnessSigPK: Data?
    private var harnessStaticKemPK: Data?
    private var sharedSecret: Data = Data()
    private var transcript: Data = Data()

    public static func start(
        qr: PairingQRPayload,
        identity: any DeviceSigningIdentity,
        deviceName: String,
        now: Date = Date()
    ) throws -> (message: PairInitMessage, session: PairingClientSession) {
        guard now <= qr.expiresAt else {
            throw ZDRCryptoError.pairingExpired
        }
        let eph = try XWingKeypair()
        let clientPairNonce = try zdrRandomBytes(count: 32)
        let cleanedName = PairingQRParser.sanitizeDisplayName(deviceName)
        let trimmedName = cleanedName.isEmpty ? "iPhone" : cleanedName

        let initCanonical = PairingCrypto.canonicalPairInitBytes(
            harnessIDRaw: qr.harnessIDRaw,
            deviceID: identity.deviceID,
            deviceName: trimmedName,
            clientSigPK: identity.publicKeyRaw,
            clientEphKemPK: eph.publicKeyRaw,
            clientPairNonce: clientPairNonce
        )
        let pairMacC = ZDRRemoteKeySchedule.hmacSHA3_256(
            key: qr.pairingToken,
            prefix: "zdr-pair-v1-init\0",
            initCanonical
        )

        let msg = PairInitMessage(
            type: "pair-init",
            version: ZDRRemoteConstants.protocolVersion,
            hid: ZDRBase64URL.encode(qr.harnessIDRaw),
            deviceID: identity.deviceID,
            deviceName: trimmedName,
            clientSigPK: ZDRBase64URL.encode(identity.publicKeyRaw),
            clientEphKemPK: ZDRBase64URL.encode(eph.publicKeyRaw),
            clientPairNonce: ZDRBase64URL.encode(clientPairNonce),
            pairMacC: ZDRBase64URL.encode(pairMacC)
        )

        let session = PairingClientSession(
            qr: qr,
            deviceID: identity.deviceID,
            clientSigPKHash: ZDRRemoteKeySchedule.sha3_256(identity.publicKeyRaw),
            clientPairNonce: clientPairNonce,
            ephemeralKey: eph,
            pairingToken: qr.pairingToken
        )
        return (msg, session)
    }

    /// Verifies QR fingerprint commitment, MAC, and harness signature, returning the 6-digit verification code.
    public mutating func processResponse(
        _ response: PairResponseMessage,
        now: Date = Date()
    ) throws -> (sasCode: String, formattedSAS: String) {
        guard now <= qr.expiresAt else {
            throw ZDRCryptoError.pairingExpired
        }
        guard let eph = ephemeralKey else {
            throw ZDRCryptoError.invalidKeyLength
        }
        defer { self.ephemeralKey = nil }

        guard response.type == "pair-response",
              response.version == ZDRRemoteConstants.protocolVersion,
              let hSigPK = ZDRBase64URL.decode(response.harnessSigPK),
              let hStaticKemPK = ZDRBase64URL.decode(response.harnessStaticKemPK),
              let ctPair = ZDRBase64URL.decode(response.ctPair),
              let serverPairNonce = ZDRBase64URL.decode(response.serverPairNonce),
              let harnessSig = ZDRBase64URL.decode(response.harnessSig),
              let pairMacS = ZDRBase64URL.decode(response.pairMacS),
              hSigPK.count == ZDRRemoteConstants.mldsa65PublicKeyLength,
              hStaticKemPK.count == ZDRRemoteConstants.xwingPublicKeyLength,
              ctPair.count == ZDRRemoteConstants.xwingCiphertextLength,
              serverPairNonce.count == 32,
              harnessSig.count == ZDRRemoteConstants.mldsa65SignatureLength,
              pairMacS.count == 32
        else {
            throw ZDRCryptoError.invalidEncoding
        }

        // Pinning check: constant-time verification against QR SHA3-256 commitment.
        let computedFP = PairingCrypto.computeFingerprint(
            harnessSigPK: hSigPK,
            harnessStaticKemPK: hStaticKemPK
        )
        guard ZDRConstantTime.equals(computedFP, qr.fingerprint) else {
            throw ZDRCryptoError.fingerprintMismatch
        }

        let transcript = PairingCrypto.computePairTranscript(
            harnessIDRaw: qr.harnessIDRaw,
            fingerprint: qr.fingerprint,
            clientSigPKHash: clientSigPKHash,
            clientEphKemPK: eph.publicKeyRaw,
            ctPair: ctPair,
            clientPairNonce: clientPairNonce,
            serverPairNonce: serverPairNonce
        )

        let expectedMacS = ZDRRemoteKeySchedule.hmacSHA3_256(
            key: pairingToken,
            prefix: "zdr-pair-v1-resp\0",
            transcript,
            harnessSig
        )
        guard ZDRConstantTime.equals(pairMacS, expectedMacS) else {
            throw ZDRCryptoError.authenticationFailed
        }

        let verifier = try MLDSA65.PublicKey(rawRepresentation: hSigPK)
        guard verifier.isValidSignature(harnessSig, for: transcript, context: PairingCrypto.respSigContext) else {
            throw ZDRCryptoError.invalidSignature
        }

        // Validate static KEM public key parses cleanly before persisting.
        _ = try XWingMLKEM768X25519.PublicKey(rawRepresentation: hStaticKemPK)

        let ssPair = try eph.decapsulate(ctPair)
        self.harnessSigPK = hSigPK
        self.harnessStaticKemPK = hStaticKemPK
        self.sharedSecret = ssPair
        self.transcript = transcript

        let sas = PairingCrypto.computeSASCode(
            fingerprint: qr.fingerprint,
            clientSigPKHash: clientSigPKHash,
            clientPairNonce: clientPairNonce,
            serverPairNonce: serverPairNonce,
            sharedSecret: ssPair
        )
        return (sas, PairingCrypto.formatSASForDisplay(sas))
    }

    /// Call ONLY after the user visually confirms the 6-digit verification code matches their computer.
    public func buildUserConfirmedMessage(
        identity: any DeviceSigningIdentity
    ) throws -> PairConfirmMessage {
        guard !transcript.isEmpty else {
            throw ZDRCryptoError.authenticationFailed
        }
        let confirmPayload = transcript + Data("confirm".utf8)
        let sig = try identity.sign(confirmPayload, context: PairingCrypto.confirmSigContext)
        return PairConfirmMessage(
            type: "pair-confirm",
            clientConfirmSig: ZDRBase64URL.encode(sig)
        )
    }

    public mutating func finalize(
        complete: PairCompleteMessage,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) throws -> PairedHarnessRecord {
        defer {
            zeroize(&sharedSecret)
            zeroize(&pairingToken)
        }
        guard complete.type == "pair-complete",
              let hSigPK = harnessSigPK,
              let hStaticKemPK = harnessStaticKemPK,
              !transcript.isEmpty,
              !sharedSecret.isEmpty,
              let harnessConfirmSig = ZDRBase64URL.decode(complete.harnessConfirmSig),
              harnessConfirmSig.count == ZDRRemoteConstants.mldsa65SignatureLength
        else {
            throw ZDRCryptoError.invalidEncoding
        }

        let verifier = try MLDSA65.PublicKey(rawRepresentation: hSigPK)
        let completePayload = transcript + Data("complete".utf8)
        guard verifier.isValidSignature(
            harnessConfirmSig,
            for: completePayload,
            context: PairingCrypto.completeSigContext
        ) else {
            throw ZDRCryptoError.invalidSignature
        }

        let pairPSK = PairingCrypto.derivePairPSK(
            sharedSecret: sharedSecret,
            pairingToken: pairingToken,
            transcript: transcript,
            harnessIDRaw: qr.harnessIDRaw,
            deviceID: deviceID
        )

        return PairedHarnessRecord(
            harnessIDRaw: qr.harnessIDRaw,
            displayName: qr.displayName,
            harnessSigPK: hSigPK,
            harnessStaticKemPK: hStaticKemPK,
            pairPSK: pairPSK,
            lanHint: qr.lanEndpoint,
            relayAccountBound: qr.relayRoomID != nil,
            pairedAtMs: nowMs
        )
    }

    public mutating func cancel() {
        ephemeralKey = nil
        zeroize(&sharedSecret)
        zeroize(&pairingToken)
    }
}

/// Harness-side pairing responder (enables complete end-to-end pairing tests).
public struct PairingHarnessSession: Sendable {
    public struct PairedClientResult: Sendable, Equatable {
        public let deviceID: String
        public let deviceName: String
        public let clientSigPK: Data
        public let pairPSK: Data
    }

    private let harnessIDRaw: Data
    private let harnessSigKey: MLDSA65.PrivateKey
    private let deviceID: String
    private let deviceName: String
    private let clientSigPK: Data
    private var pairingToken: Data
    private var sharedSecret: Data
    private let transcript: Data
    private let expiresAt: Date

    public static func respond(
        pairInit: PairInitMessage,
        harnessIDRaw: Data,
        harnessSigKey: MLDSA65.PrivateKey,
        harnessStaticKemPK: Data,
        expectedPairingToken: Data,
        expiresAt: Date,
        now: Date = Date()
    ) throws -> (response: PairResponseMessage, sasCode: String, session: PairingHarnessSession) {
        guard now <= expiresAt else {
            throw ZDRCryptoError.pairingExpired
        }
        guard pairInit.type == "pair-init",
              pairInit.version == ZDRRemoteConstants.protocolVersion,
              let hid = ZDRBase64URL.decode(pairInit.hid),
              ZDRConstantTime.equals(hid, harnessIDRaw),
              let clientSigPK = ZDRBase64URL.decode(pairInit.clientSigPK),
              let clientEphKemPK = ZDRBase64URL.decode(pairInit.clientEphKemPK),
              let clientPairNonce = ZDRBase64URL.decode(pairInit.clientPairNonce),
              let pairMacC = ZDRBase64URL.decode(pairInit.pairMacC),
              clientSigPK.count == ZDRRemoteConstants.mldsa65PublicKeyLength,
              clientEphKemPK.count == ZDRRemoteConstants.xwingPublicKeyLength,
              clientPairNonce.count == 32,
              pairMacC.count == 32
        else {
            throw ZDRCryptoError.invalidEncoding
        }

        let initCanonical = PairingCrypto.canonicalPairInitBytes(
            harnessIDRaw: harnessIDRaw,
            deviceID: pairInit.deviceID,
            deviceName: pairInit.deviceName,
            clientSigPK: clientSigPK,
            clientEphKemPK: clientEphKemPK,
            clientPairNonce: clientPairNonce
        )
        let expectedMacC = ZDRRemoteKeySchedule.hmacSHA3_256(
            key: expectedPairingToken,
            prefix: "zdr-pair-v1-init\0",
            initCanonical
        )
        guard ZDRConstantTime.equals(pairMacC, expectedMacC) else {
            throw ZDRCryptoError.authenticationFailed
        }

        // Validate client ML-DSA-65 public key parses cleanly.
        _ = try MLDSA65.PublicKey(rawRepresentation: clientSigPK)

        let (ssPair, ctPair) = try XWingKeypair.encapsulate(to: clientEphKemPK)
        let serverPairNonce = try zdrRandomBytes(count: 32)
        let hSigPK = harnessSigKey.publicKey.rawRepresentation
        let fp = PairingCrypto.computeFingerprint(harnessSigPK: hSigPK, harnessStaticKemPK: harnessStaticKemPK)
        let clientSigPKHash = ZDRRemoteKeySchedule.sha3_256(clientSigPK)

        let transcript = PairingCrypto.computePairTranscript(
            harnessIDRaw: harnessIDRaw,
            fingerprint: fp,
            clientSigPKHash: clientSigPKHash,
            clientEphKemPK: clientEphKemPK,
            ctPair: ctPair,
            clientPairNonce: clientPairNonce,
            serverPairNonce: serverPairNonce
        )

        let harnessSig = try harnessSigKey.signature(for: transcript, context: PairingCrypto.respSigContext)
        let pairMacS = ZDRRemoteKeySchedule.hmacSHA3_256(
            key: expectedPairingToken,
            prefix: "zdr-pair-v1-resp\0",
            transcript,
            harnessSig
        )

        let response = PairResponseMessage(
            type: "pair-response",
            version: ZDRRemoteConstants.protocolVersion,
            harnessSigPK: ZDRBase64URL.encode(hSigPK),
            harnessStaticKemPK: ZDRBase64URL.encode(harnessStaticKemPK),
            ctPair: ZDRBase64URL.encode(ctPair),
            serverPairNonce: ZDRBase64URL.encode(serverPairNonce),
            harnessSig: ZDRBase64URL.encode(harnessSig),
            pairMacS: ZDRBase64URL.encode(pairMacS)
        )

        let sas = PairingCrypto.computeSASCode(
            fingerprint: fp,
            clientSigPKHash: clientSigPKHash,
            clientPairNonce: clientPairNonce,
            serverPairNonce: serverPairNonce,
            sharedSecret: ssPair
        )

        let session = PairingHarnessSession(
            harnessIDRaw: harnessIDRaw,
            harnessSigKey: harnessSigKey,
            deviceID: pairInit.deviceID,
            deviceName: pairInit.deviceName,
            clientSigPK: clientSigPK,
            pairingToken: expectedPairingToken,
            sharedSecret: ssPair,
            transcript: transcript,
            expiresAt: expiresAt
        )
        return (response, sas, session)
    }

    public mutating func acceptConfirm(
        _ confirm: PairConfirmMessage,
        now: Date = Date()
    ) throws -> (complete: PairCompleteMessage, pairedClient: PairedClientResult) {
        defer {
            zeroize(&sharedSecret)
            zeroize(&pairingToken)
        }
        guard now <= expiresAt else {
            throw ZDRCryptoError.pairingExpired
        }
        guard confirm.type == "pair-confirm",
              let clientSig = ZDRBase64URL.decode(confirm.clientConfirmSig),
              clientSig.count == ZDRRemoteConstants.mldsa65SignatureLength
        else {
            throw ZDRCryptoError.invalidEncoding
        }

        let clientVerifier = try MLDSA65.PublicKey(rawRepresentation: clientSigPK)
        let confirmPayload = transcript + Data("confirm".utf8)
        guard clientVerifier.isValidSignature(
            clientSig,
            for: confirmPayload,
            context: PairingCrypto.confirmSigContext
        ) else {
            throw ZDRCryptoError.invalidSignature
        }

        let completePayload = transcript + Data("complete".utf8)
        let harnessConfirmSig = try harnessSigKey.signature(
            for: completePayload,
            context: PairingCrypto.completeSigContext
        )
        let pairPSK = PairingCrypto.derivePairPSK(
            sharedSecret: sharedSecret,
            pairingToken: pairingToken,
            transcript: transcript,
            harnessIDRaw: harnessIDRaw,
            deviceID: deviceID
        )

        let complete = PairCompleteMessage(
            type: "pair-complete",
            harnessConfirmSig: ZDRBase64URL.encode(harnessConfirmSig)
        )
        let result = PairedClientResult(
            deviceID: deviceID,
            deviceName: deviceName,
            clientSigPK: clientSigPK,
            pairPSK: pairPSK
        )
        return (complete, result)
    }
}

// MARK: - Paired Harness Persistence & Revocation

public struct PairedHarnessRecord: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { harnessID }
    public let harnessID: String
    public let harnessIDRaw: Data
    public let displayName: String
    public let harnessSigPK: Data
    public let harnessStaticKemPK: Data
    public let pairPSK: Data
    public let lanHint: String?
    public let relayAccountBound: Bool
    public let pairedAtMs: Int64
    public let fingerprintHex: String
    public let fingerprintShort8: String

    private enum CodingKeys: String, CodingKey {
        case harnessID
        case harnessIDRaw
        case displayName
        case harnessSigPK
        case harnessStaticKemPK
        case pairPSK
        case lanHint
        case relayAccountBound
        case pairedAtMs
    }

    public init(
        harnessIDRaw: Data,
        displayName: String,
        harnessSigPK: Data,
        harnessStaticKemPK: Data,
        pairPSK: Data,
        lanHint: String?,
        relayAccountBound: Bool,
        pairedAtMs: Int64
    ) {
        self.harnessIDRaw = harnessIDRaw
        self.harnessID = "hns-" + ZDRHex.encode(harnessIDRaw)
        self.displayName = displayName
        self.harnessSigPK = harnessSigPK
        self.harnessStaticKemPK = harnessStaticKemPK
        self.pairPSK = pairPSK
        self.lanHint = lanHint
        self.relayAccountBound = relayAccountBound
        self.pairedAtMs = pairedAtMs
        let computedHex = Self.computeFingerprintHex(
            harnessSigPK: harnessSigPK,
            harnessStaticKemPK: harnessStaticKemPK
        )
        self.fingerprintHex = computedHex
        self.fingerprintShort8 = String(computedHex.prefix(8))
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.harnessID = try container.decode(String.self, forKey: .harnessID)
        self.harnessIDRaw = try container.decode(Data.self, forKey: .harnessIDRaw)
        self.displayName = try container.decode(String.self, forKey: .displayName)
        self.harnessSigPK = try container.decode(Data.self, forKey: .harnessSigPK)
        self.harnessStaticKemPK = try container.decode(Data.self, forKey: .harnessStaticKemPK)
        self.pairPSK = try container.decode(Data.self, forKey: .pairPSK)
        self.lanHint = try container.decodeIfPresent(String.self, forKey: .lanHint)
        self.relayAccountBound = try container.decode(Bool.self, forKey: .relayAccountBound)
        self.pairedAtMs = try container.decode(Int64.self, forKey: .pairedAtMs)
        let computedHex = Self.computeFingerprintHex(
            harnessSigPK: harnessSigPK,
            harnessStaticKemPK: harnessStaticKemPK
        )
        self.fingerprintHex = computedHex
        self.fingerprintShort8 = String(computedHex.prefix(8))
    }

    private static func computeFingerprintHex(
        harnessSigPK: Data,
        harnessStaticKemPK: Data
    ) -> String {
        ZDRHex.encode(
            PairingCrypto.computeFingerprint(
                harnessSigPK: harnessSigPK,
                harnessStaticKemPK: harnessStaticKemPK
            )
        )
    }

    public func relayRoomID(forDeviceID deviceID: String) -> String {
        PairingCrypto.deriveRelayRoomID(harnessIDRaw: harnessIDRaw, deviceID: deviceID)
    }
}

public actor PairedHarnessStore {
    private let keychain: any KeychainStorage
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(keychain: any KeychainStorage = SystemKeychainStorage()) {
        self.keychain = keychain
    }

    public func save(_ record: PairedHarnessRecord) throws {
        var encoded = try encoder.encode(record)
        defer { zeroize(&encoded) }
        try keychain.save(
            encoded,
            service: ZDRKeychainService.pairedHarnesses,
            account: record.harnessID
        )
    }

    public func load(harnessID: String) throws -> PairedHarnessRecord? {
        guard var data = try keychain.load(
            service: ZDRKeychainService.pairedHarnesses,
            account: harnessID
        ) else {
            return nil
        }
        defer { zeroize(&data) }
        return try decoder.decode(PairedHarnessRecord.self, from: data)
    }

    public func listAll() throws -> [PairedHarnessRecord] {
        let accounts = try keychain.listAccounts(service: ZDRKeychainService.pairedHarnesses)
        var records: [PairedHarnessRecord] = []
        records.reserveCapacity(accounts.count)
        for account in accounts {
            if let record = try load(harnessID: account) {
                records.append(record)
            }
        }
        return records.sorted { $0.pairedAtMs > $1.pairedAtMs }
    }

    public func delete(harnessID: String) throws {
        try keychain.delete(service: ZDRKeychainService.pairedHarnesses, account: harnessID)
    }

    public func deleteAll() throws {
        try keychain.deleteAll(service: ZDRKeychainService.pairedHarnesses)
    }
}

/// ML-DSA-65 signed one-tap pairing revocation payload (carried inside encrypted frame type `0x09`).
public struct RevokePairingMessage: Codable, Sendable, Equatable {
    public let harnessID: String
    public let deviceID: String
    public let revokedAtMs: Int64
    public let signature: String

    enum CodingKeys: String, CodingKey {
        case harnessID = "harness_id"
        case deviceID = "device_id"
        case revokedAtMs = "revoked_at_ms"
        case signature = "sig"
    }

    public static func createSigned(
        harnessID: String,
        identity: any DeviceSigningIdentity,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) throws -> RevokePairingMessage {
        let payload = canonicalBytes(harnessID: harnessID, deviceID: identity.deviceID, revokedAtMs: nowMs)
        let sig = try identity.sign(payload, context: ZDRRemoteConstants.revokeSigContext)
        return RevokePairingMessage(
            harnessID: harnessID,
            deviceID: identity.deviceID,
            revokedAtMs: nowMs,
            signature: ZDRBase64URL.encode(sig)
        )
    }

    public func verify(using signerPublicKey: MLDSA65.PublicKey) -> Bool {
        guard let sigBytes = ZDRBase64URL.decode(signature),
              sigBytes.count == ZDRRemoteConstants.mldsa65SignatureLength
        else {
            return false
        }
        let payload = Self.canonicalBytes(harnessID: harnessID, deviceID: deviceID, revokedAtMs: revokedAtMs)
        return signerPublicKey.isValidSignature(sigBytes, for: payload, context: ZDRRemoteConstants.revokeSigContext)
    }

    private static func canonicalBytes(harnessID: String, deviceID: String, revokedAtMs: Int64) -> Data {
        let prefix = "zdr-revoke-v1\0"
        var out = Data(capacity: prefix.utf8.count + harnessID.utf8.count + 1 + deviceID.utf8.count + 1 + 8)
        out.append(contentsOf: prefix.utf8)
        out.append(contentsOf: harnessID.utf8)
        out.append(0x00)
        out.append(contentsOf: deviceID.utf8)
        out.append(0x00)
        var tsLE = revokedAtMs.littleEndian
        withUnsafeBytes(of: &tsLE) { out.append(contentsOf: $0) }
        return out
    }
}
