import Foundation
import Network

// MARK: - Discovered Bonjour Peer (Untrusted Discovery Hint)

public enum DiscoveredHarnessKind: String, Codable, Sendable, Equatable, Hashable {
    case cli
    case desktop

    public var displayName: String {
        switch self {
        case .cli: "CLI"
        case .desktop: "Desktop"
        }
    }
}

/// An untrusted LAN Bonjour advertisement for `_zdr-harness._tcp.local.`.
/// Always verified via full authenticated handshake against Keychain-pinned keys before trusting.
public struct DiscoveredHarnessPeer: Sendable, Equatable, Identifiable {
    public var id: String { harnessID }
    public let harnessID: String
    public let harnessIDBase64URL: String
    public let fingerprintPrefix8: String
    public let kind: DiscoveredHarnessKind
    public let displayName: String
    public let serviceName: String
    public let endpointDescription: String
    public let endpoint: NWEndpoint?
    public let lastSeenAt: Date

    public init(
        harnessID: String,
        harnessIDBase64URL: String,
        fingerprintPrefix8: String,
        kind: DiscoveredHarnessKind,
        displayName: String,
        serviceName: String,
        endpointDescription: String,
        endpoint: NWEndpoint? = nil,
        lastSeenAt: Date = Date()
    ) {
        self.harnessID = harnessID
        self.harnessIDBase64URL = harnessIDBase64URL
        self.fingerprintPrefix8 = fingerprintPrefix8
        self.kind = kind
        self.displayName = displayName
        self.serviceName = serviceName
        self.endpointDescription = endpointDescription
        self.endpoint = endpoint
        self.lastSeenAt = lastSeenAt
    }

    public static func == (lhs: DiscoveredHarnessPeer, rhs: DiscoveredHarnessPeer) -> Bool {
        lhs.harnessID == rhs.harnessID
            && lhs.harnessIDBase64URL == rhs.harnessIDBase64URL
            && lhs.fingerprintPrefix8 == rhs.fingerprintPrefix8
            && lhs.kind == rhs.kind
            && lhs.displayName == rhs.displayName
            && lhs.serviceName == rhs.serviceName
            && lhs.endpointDescription == rhs.endpointDescription
    }
}

// MARK: - Bonjour Harness Discovery (`_zdr-harness._tcp.local.`)

public actor BonjourHarnessDiscovery {
    public static let serviceType = "_zdr-harness._tcp"
    public static let serviceDomain = "local."

    public nonisolated let peersStream: AsyncStream<[DiscoveredHarnessPeer]>
    private let peersContinuation: AsyncStream<[DiscoveredHarnessPeer]>.Continuation

    private var browser: NWBrowser?
    private let queue = DispatchQueue(label: "sh.zdr.ios.bonjour-discovery", qos: .utility)
    private var peersByHarnessID: [String: DiscoveredHarnessPeer] = [:]
    private var isBrowsing = false

    public init() {
        let (stream, cont) = AsyncStream<[DiscoveredHarnessPeer]>.makeStream()
        self.peersStream = stream
        self.peersContinuation = cont
    }

    deinit {
        browser?.cancel()
    }

    public func currentPeers() -> [DiscoveredHarnessPeer] {
        sortedPeers()
    }

    public func peer(forHarnessID harnessID: String) -> DiscoveredHarnessPeer? {
        peersByHarnessID[harnessID]
    }

    public func start() {
        guard !isBrowsing else { return }
        isBrowsing = true

        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(
            type: Self.serviceType,
            domain: Self.serviceDomain
        )
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = false

        let browser = NWBrowser(for: descriptor, using: parameters)
        self.browser = browser

        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            let now = Date()
            let parsed = results.compactMap { result -> DiscoveredHarnessPeer? in
                guard case .bonjour(let txtRecord) = result.metadata else { return nil }
                return Self.parseServiceRecord(txtRecord: txtRecord, endpoint: result.endpoint, now: now)
            }
            Task { await self.replacePeers(parsed) }
        }

        browser.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .failed, .cancelled:
                Task {
                    await self.handleStopped()
                }
            default:
                break
            }
        }

        browser.start(queue: queue)
    }

    public func stop() {
        browser?.cancel()
        browser = nil
        isBrowsing = false
        peersByHarnessID.removeAll()
        peersContinuation.yield([])
    }

    internal func replacePeers(_ peers: [DiscoveredHarnessPeer]) {
        var next: [String: DiscoveredHarnessPeer] = [:]
        for peer in peers {
            next[peer.harnessID] = peer
        }
        peersByHarnessID = next
        peersContinuation.yield(sortedPeers())
    }

    internal func handleStopped() {
        isBrowsing = false
    }

    private func sortedPeers() -> [DiscoveredHarnessPeer] {
        peersByHarnessID.values.sorted { lhs, rhs in
            if lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) != .orderedSame {
                return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
            }
            return lhs.harnessID < rhs.harnessID
        }
    }

    // MARK: - Strict Zero-Trust TXT Parser

    internal static func parseServiceRecord(
        txtRecord: NWTXTRecord,
        endpoint: NWEndpoint,
        now: Date = Date()
    ) -> DiscoveredHarnessPeer? {
        let serviceName: String
        if case .service(let name, _, _, _) = endpoint {
            serviceName = name
        } else {
            serviceName = endpoint.debugDescription
        }
        let dict = extractTXTDictionary(from: txtRecord)
        return parseTXTRecord(dict, serviceName: serviceName, endpoint: endpoint, now: now)
    }

    internal static func extractTXTDictionary(from record: NWTXTRecord) -> [String: String] {
        var dict: [String: String] = [:]
        let allowedKeys = ["v", "hid", "fp8", "kind", "name"]
        for key in allowedKeys {
            if let value = record[key] {
                dict[key] = value
            }
        }
        return dict
    }

    /// Parses and strictly validates a `_zdr-harness._tcp` TXT dictionary (`v`, `hid`, `fp8`, `kind`, `name`).
    /// Treats all Bonjour data as untrusted; rejects invalid versions, malformed IDs, or spoofing attempts.
    public static func parseTXTRecord(
        _ txt: [String: String],
        serviceName: String = "",
        endpoint: NWEndpoint? = nil,
        now: Date = Date()
    ) -> DiscoveredHarnessPeer? {
        // 1. Protocol version must be strictly "1".
        guard txt["v"] == "1" else { return nil }

        // 2. hid: unpadded base64url decoding to exact 16 bytes -> "hns-<32 hex>".
        guard let rawHid = txt["hid"],
              let hidBytes = decodeUnpaddedBase64URL(rawHid),
              hidBytes.count == 16 else {
            return nil
        }
        let harnessID = "hns-" + hidBytes.map { String(format: "%02x", $0) }.joined()

        // 3. fp8: exact 8 hex characters (first 4 bytes of pairing fingerprint).
        guard let rawFP8 = txt["fp8"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              rawFP8.utf8.count == 8,
              rawFP8.utf8.allSatisfy(isASCIIHexDigit) else {
            return nil
        }
        let fp8 = rawFP8.lowercased()

        // 4. kind: strictly "cli" or "desktop".
        guard let rawKind = txt["kind"],
              let kind = DiscoveredHarnessKind(rawValue: rawKind.lowercased()) else {
            return nil
        }

        // 5. name: optional UTF-8 label sanitized of control/bidi/tag scalars, 1..=32 scalars.
        let sanitizedName = sanitizeLabel(txt["name"]) ?? sanitizeLabel(serviceName) ?? "Paired computer"
        let endpointDesc = endpoint.map { String(describing: $0) } ?? serviceName

        return DiscoveredHarnessPeer(
            harnessID: harnessID,
            harnessIDBase64URL: rawHid,
            fingerprintPrefix8: fp8,
            kind: kind,
            displayName: sanitizedName,
            serviceName: sanitizeLabel(serviceName) ?? sanitizedName,
            endpointDescription: endpointDesc,
            endpoint: endpoint,
            lastSeenAt: now
        )
    }

    private static func decodeUnpaddedBase64URL(_ input: String) -> Data? {
        guard !input.isEmpty,
              input.utf8.count <= 64,
              !input.contains("="),
              !input.contains("+"),
              !input.contains("/") else {
            return nil
        }
        var base64 = input
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 {
            base64.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: base64)
    }

    private static func isASCIIHexDigit(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39)
            || (byte >= 0x41 && byte <= 0x46)
            || (byte >= 0x61 && byte <= 0x66)
    }

    private static func sanitizeLabel(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var scalars: [UnicodeScalar] = []
        scalars.reserveCapacity(min(raw.unicodeScalars.count, 32))
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            // Strip C0/C1 controls, DEL, bidi overrides/isolates, zero-width chars, Unicode tag block.
            if v < 0x20 || (v >= 0x7F && v <= 0x9F) { continue }
            if (v >= 0x202A && v <= 0x202E) || (v >= 0x2066 && v <= 0x2069) { continue }
            if v == 0x200E || v == 0x200F || v == 0x061C { continue }
            if (v >= 0x200B && v <= 0x200D) || v == 0xFEFF || v == 0x00AD || v == 0x2060 { continue }
            if v >= 0xE0000 && v <= 0xE007F { continue }
            scalars.append(scalar)
            if scalars.count == 32 { break }
        }
        let cleaned = String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }
}
