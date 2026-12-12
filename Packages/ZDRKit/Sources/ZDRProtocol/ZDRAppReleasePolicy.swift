import Foundation

// MARK: - Semantic App Version + Build Comparison

public struct ZDRAppVersion: Sendable, Equatable, Hashable, Comparable {
    public let shortVersion: String
    public let build: Int

    public init(shortVersion: String, build: Int = 0) {
        self.shortVersion = shortVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        self.build = max(0, build)
    }

    public static var currentBundleVersion: ZDRAppVersion {
        from(bundle: .main)
    }

    public static func from(bundle: Bundle) -> ZDRAppVersion {
        let short = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "0.0.0"
        let rawBuild = (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "0"
        let buildInt = Int(rawBuild) ?? 0
        return ZDRAppVersion(shortVersion: short.isEmpty ? "0.0.0" : short, build: buildInt)
    }

    public var numericSegments: [Int] {
        let parsed = shortVersion
            .split(separator: ".")
            .map { component -> Int in
                let digits = component.prefix(while: { $0.isNumber })
                return Int(digits) ?? 0
            }
        return parsed.isEmpty ? [0] : parsed
    }

    private var canonicalSegments: [Int] {
        var segs = numericSegments
        while segs.count > 1 && segs.last == 0 {
            segs.removeLast()
        }
        return segs
    }

    public var displayString: String {
        build > 0 ? "\(shortVersion) (\(build))" : shortVersion
    }

    public static func == (lhs: ZDRAppVersion, rhs: ZDRAppVersion) -> Bool {
        lhs.canonicalSegments == rhs.canonicalSegments && lhs.build == rhs.build
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(canonicalSegments)
        hasher.combine(build)
    }

    public static func < (lhs: ZDRAppVersion, rhs: ZDRAppVersion) -> Bool {
        let left = lhs.numericSegments
        let right = rhs.numericSegments
        let count = max(left.count, right.count)
        for idx in 0..<count {
            let l = idx < left.count ? left[idx] : 0
            let r = idx < right.count ? right[idx] : 0
            if l != r {
                return l < r
            }
        }
        return lhs.build < rhs.build
    }
}

// MARK: - Release Manifest & Update Status

public struct ZDRAppReleaseManifest: Codable, Sendable, Equatable {
    public let latestVersion: String
    public let latestBuild: Int
    public let minimumVersion: String?
    public let minimumBuild: Int?
    public let graceHours: Int?
    public let releasedAt: String?
    public let enforceAfter: String?
    public let releaseNotes: String?
    public let updateURL: String?

    public init(
        latestVersion: String,
        latestBuild: Int,
        minimumVersion: String? = nil,
        minimumBuild: Int? = nil,
        graceHours: Int? = nil,
        releasedAt: String? = nil,
        enforceAfter: String? = nil,
        releaseNotes: String? = nil,
        updateURL: String? = nil
    ) {
        self.latestVersion = latestVersion
        self.latestBuild = latestBuild
        self.minimumVersion = minimumVersion
        self.minimumBuild = minimumBuild
        self.graceHours = graceHours
        self.releasedAt = releasedAt
        self.enforceAfter = enforceAfter
        self.releaseNotes = releaseNotes
        self.updateURL = updateURL
    }

    public var latestAppVersion: ZDRAppVersion {
        ZDRAppVersion(shortVersion: latestVersion, build: latestBuild)
    }

    public var minimumAppVersion: ZDRAppVersion? {
        guard minimumVersion != nil || minimumBuild != nil else { return nil }
        return ZDRAppVersion(
            shortVersion: minimumVersion ?? latestVersion,
            build: minimumBuild ?? 0
        )
    }

    public var versionKey: String {
        "\(latestVersion)#\(latestBuild)"
    }

    private enum SnakeCodingKeys: String, CodingKey {
        case latestVersion = "latest_version"
        case latestBuild = "latest_build"
        case minimumVersion = "minimum_version"
        case minimumBuild = "minimum_build"
        case graceHours = "grace_hours"
        case releasedAt = "released_at"
        case enforceAfter = "enforce_after"
        case releaseNotes = "release_notes"
        case updateURL = "update_url"
    }

    private enum CamelCodingKeys: String, CodingKey {
        case latestVersion
        case latestBuild
        case minimumVersion
        case minimumBuild
        case graceHours
        case releasedAt
        case enforceAfter
        case releaseNotes
        case updateURL
    }

    public init(from decoder: Decoder) throws {
        let snake = try decoder.container(keyedBy: SnakeCodingKeys.self)
        let camel = try decoder.container(keyedBy: CamelCodingKeys.self)

        if let v = try snake.decodeIfPresent(String.self, forKey: .latestVersion) {
            self.latestVersion = v
        } else {
            self.latestVersion = try camel.decode(String.self, forKey: .latestVersion)
        }

        if let b = try snake.decodeIfPresent(Int.self, forKey: .latestBuild) {
            self.latestBuild = b
        } else {
            self.latestBuild = try camel.decode(Int.self, forKey: .latestBuild)
        }

        self.minimumVersion = try snake.decodeIfPresent(String.self, forKey: .minimumVersion)
            ?? camel.decodeIfPresent(String.self, forKey: .minimumVersion)
        self.minimumBuild = try snake.decodeIfPresent(Int.self, forKey: .minimumBuild)
            ?? camel.decodeIfPresent(Int.self, forKey: .minimumBuild)
        self.graceHours = try snake.decodeIfPresent(Int.self, forKey: .graceHours)
            ?? camel.decodeIfPresent(Int.self, forKey: .graceHours)
        self.releasedAt = try snake.decodeIfPresent(String.self, forKey: .releasedAt)
            ?? camel.decodeIfPresent(String.self, forKey: .releasedAt)
        self.enforceAfter = try snake.decodeIfPresent(String.self, forKey: .enforceAfter)
            ?? camel.decodeIfPresent(String.self, forKey: .enforceAfter)
        self.releaseNotes = try snake.decodeIfPresent(String.self, forKey: .releaseNotes)
            ?? camel.decodeIfPresent(String.self, forKey: .releaseNotes)
        self.updateURL = try snake.decodeIfPresent(String.self, forKey: .updateURL)
            ?? camel.decodeIfPresent(String.self, forKey: .updateURL)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: SnakeCodingKeys.self)
        try container.encode(latestVersion, forKey: .latestVersion)
        try container.encode(latestBuild, forKey: .latestBuild)
        try container.encodeIfPresent(minimumVersion, forKey: .minimumVersion)
        try container.encodeIfPresent(minimumBuild, forKey: .minimumBuild)
        try container.encodeIfPresent(graceHours, forKey: .graceHours)
        try container.encodeIfPresent(releasedAt, forKey: .releasedAt)
        try container.encodeIfPresent(enforceAfter, forKey: .enforceAfter)
        try container.encodeIfPresent(releaseNotes, forKey: .releaseNotes)
        try container.encodeIfPresent(updateURL, forKey: .updateURL)
    }
}

public enum ZDRAppUpdateStatus: Sendable, Equatable {
    case upToDate
    case updateRecommended(manifest: ZDRAppReleaseManifest, graceEndsAt: Date?, updateURL: URL)
    case updateRequired(manifest: ZDRAppReleaseManifest, updateURL: URL)

    public var isUpdateRequired: Bool {
        if case .updateRequired = self { return true }
        return false
    }

    public var manifest: ZDRAppReleaseManifest? {
        switch self {
        case .upToDate:
            return nil
        case .updateRecommended(let manifest, _, _), .updateRequired(let manifest, _):
            return manifest
        }
    }

    public var updateURL: URL? {
        switch self {
        case .upToDate:
            return nil
        case .updateRecommended(_, _, let url), .updateRequired(_, let url):
            return url
        }
    }

    public var graceEndsAt: Date? {
        if case .updateRecommended(_, let endsAt, _) = self {
            return endsAt
        }
        return nil
    }
}

// MARK: - Pure Policy Evaluation & Strict Update URL Allowlist

public enum ZDRAppReleasePolicy: Sendable {
    public static let defaultGraceHours: Int = 48
    public static let graceHoursRange: ClosedRange<Int> = 6...720
    public static let defaultUpdateURL: URL = URL(string: "https://apps.apple.com/app/id6843836238")!
    public static let defaultManifestURL: URL = URL(string: "https://zdr.sh/releases/ios.json")!

    private static let allowedHTTPSHosts: Set<String> = [
        "apps.apple.com",
        "testflight.apple.com",
        "zdr.sh"
    ]

    public static func clampedGraceHours(_ raw: Int?) -> Int {
        min(max(raw ?? defaultGraceHours, graceHoursRange.lowerBound), graceHoursRange.upperBound)
    }

    /// Strictly allows ONLY `https://apps.apple.com/...`, `https://testflight.apple.com/...`,
    /// `itms-apps://...`, `itms-beta://...`, or `https://zdr.sh/...`; otherwise returns `defaultUpdateURL`.
    public static func validatedUpdateURL(_ raw: String?) -> URL {
        guard let raw else { return defaultUpdateURL }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              components.user == nil,
              components.password == nil,
              let scheme = components.scheme?.lowercased(),
              let url = components.url else {
            return defaultUpdateURL
        }

        switch scheme {
        case "https":
            guard let host = components.host?.lowercased(),
                  allowedHTTPSHosts.contains(host) else {
                return defaultUpdateURL
            }
            return url
        case "itms-apps", "itms-beta":
            let hasHost = !(components.host ?? "").isEmpty
            let hasPath = !components.path.isEmpty
            guard hasHost || hasPath else {
                return defaultUpdateURL
            }
            return url
        default:
            return defaultUpdateURL
        }
    }

    public static func parseISO8601Date(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = fractional.date(from: trimmed) {
            return parsed
        }

        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: trimmed)
    }

    public static func evaluate(
        current: ZDRAppVersion,
        manifest: ZDRAppReleaseManifest,
        now: Date = Date(),
        firstObservedNewerAt: Date? = nil
    ) -> ZDRAppUpdateStatus {
        let latest = manifest.latestAppVersion
        if current >= latest {
            return .upToDate
        }

        let url = validatedUpdateURL(manifest.updateURL)
        let graceSeconds = TimeInterval(clampedGraceHours(manifest.graceHours) * 3600)

        if let minimum = manifest.minimumAppVersion, current >= minimum {
            return .updateRecommended(manifest: manifest, graceEndsAt: nil, updateURL: url)
        }

        let deadline: Date
        if let enforceDate = parseISO8601Date(manifest.enforceAfter) {
            deadline = enforceDate
        } else if let releasedDate = parseISO8601Date(manifest.releasedAt) {
            deadline = releasedDate.addingTimeInterval(graceSeconds)
        } else {
            deadline = (firstObservedNewerAt ?? now).addingTimeInterval(graceSeconds)
        }

        if now >= deadline {
            return .updateRequired(manifest: manifest, updateURL: url)
        }
        return .updateRecommended(manifest: manifest, graceEndsAt: deadline, updateURL: url)
    }
}

// MARK: - Ephemeral Fail-Open Manifest Fetcher

public protocol ZDRAppReleaseFetching: Sendable {
    func fetchReleaseManifest() async throws -> ZDRAppReleaseManifest?
}

/// Fetches `https://zdr.sh/releases/ios.json` over an ephemeral TLS 1.3 `URLSession`
/// with zero cache, zero cookies, zero auth headers, redirect blocking, 10s timeout,
/// and 32 KiB body ceiling. Always fails open (`nil`) on 404/network/malformed responses
/// so offline users and App Review are never blocked.
public final class ZDRHTTPAppReleaseFetcher: ZDRAppReleaseFetching, @unchecked Sendable {
    public static let maxResponseBytes: Int = 32 * 1024
    public static let requestTimeoutSeconds: TimeInterval = 10

    private let manifestURL: URL
    private let session: URLSession
    private let ownsSession: Bool

    public init(
        manifestURL: URL = ZDRAppReleasePolicy.defaultManifestURL,
        session: URLSession? = nil
    ) {
        self.manifestURL = manifestURL
        if let session {
            self.session = session
            self.ownsSession = false
        } else {
            self.session = ZDRURLSessionFactory.makeEphemeralTLS13Session(
                timeoutIntervalForRequest: Self.requestTimeoutSeconds,
                timeoutIntervalForResource: Self.requestTimeoutSeconds
            )
            self.ownsSession = true
        }
    }

    deinit {
        if ownsSession {
            session.invalidateAndCancel()
        }
    }

    internal var usesHardenedEphemeralSession: Bool {
        session.configuration.urlCache == nil
            && session.configuration.httpCookieStorage == nil
            && session.configuration.httpShouldSetCookies == false
            && session.configuration.tlsMinimumSupportedProtocolVersion == .TLSv13
            && session.delegate is ZDRRedirectBlockingDelegate
    }

    public func fetchReleaseManifest() async throws -> ZDRAppReleaseManifest? {
        var request = URLRequest(
            url: manifestURL,
            cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
            timeoutInterval: Self.requestTimeoutSeconds
        )
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            return nil
        }

        guard let httpResponse = response as? HTTPURLResponse,
              httpResponse.statusCode == 200,
              !data.isEmpty,
              data.count <= Self.maxResponseBytes else {
            return nil
        }

        guard let manifest = try? JSONDecoder().decode(ZDRAppReleaseManifest.self, from: data),
              !manifest.latestVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              manifest.latestBuild >= 0 else {
            return nil
        }

        return manifest
    }
}
