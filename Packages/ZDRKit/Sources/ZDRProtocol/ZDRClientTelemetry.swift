import Foundation
import ZDRCrypto

// MARK: - Telemetry Categories & Release Channel

public enum ZDRTelemetryCategory: String, Codable, Sendable, CaseIterable {
    case updater
    case crash
    case auth
    case runtime
    case tool
    case network
    case ui
}

public enum ZDRTelemetryChannel: String, Codable, Sendable, CaseIterable {
    case stable
    case beta

    public static func detectCurrent(
        bundle: Bundle = .main,
        isDebug: Bool = {
            #if DEBUG
            return true
            #else
            return false
            #endif
        }(),
        receiptURL: URL? = nil,
        hasEmbeddedProvisioningProfile: Bool? = nil
    ) -> ZDRTelemetryChannel {
        if isDebug {
            return .beta
        }
        let resolvedReceiptURL = receiptURL ?? (bundle.value(forKey: "appStoreReceiptURL") as? URL)
        if resolvedReceiptURL?.lastPathComponent == "sandboxReceipt" {
            return .beta
        }
        let embeddedProfile = hasEmbeddedProvisioningProfile
            ?? (bundle.url(forResource: "embedded", withExtension: "mobileprovision") != nil)
        return embeddedProfile ? .beta : .stable
    }
}

public enum ZDRClientTelemetryEnvironment: Sendable {
    public static func isAutomatedTestOrQARun(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> Bool {
        if environment["XCTestConfigurationFilePath"] != nil {
            return true
        }
        return arguments.contains("--qa-scene")
    }
}

// MARK: - Flat Primitive Context Values

public enum ZDRTelemetryContextValue: Equatable, Sendable, Encodable {
    case string(String)
    case bool(Bool)
    case int(Int64)
    case double(Double)

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value):
            try container.encode(value)
        case .bool(let value):
            try container.encode(value)
        case .int(let value):
            try container.encode(value)
        case .double(let value):
            try container.encode(value.isFinite ? value : 0.0)
        }
    }
}

// MARK: - Privacy-First Scrubber & Wire Validators

public enum ZDRTelemetryScrubber: Sendable {
    private static let bearerRegex = try! NSRegularExpression(
        pattern: #"\bBearer\s+[A-Za-z0-9._~+/=-]+"#,
        options: [.caseInsensitive]
    )
    private static let emailRegex = try! NSRegularExpression(
        pattern: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#,
        options: []
    )
    private static let ipv4Regex = try! NSRegularExpression(
        pattern: #"(?<![0-9.])(?:25[0-5]|2[0-4][0-9]|1?[0-9]{1,2})(?:\.(?:25[0-5]|2[0-4][0-9]|1?[0-9]{1,2})){3}(?![0-9.])"#,
        options: []
    )
    private static let pathRegex = try! NSRegularExpression(
        pattern: #"(?:/private/var|/var/mobile|/Users)/[^\s"'<>|;,)\]]*"#,
        options: []
    )

    private static let maxErrorCodeLength = 64
    private static let maxVersionRunes = 48
    private static let maxContextKeys = 16
    private static let maxContextKeyLength = 48
    private static let maxContextStringRunes = 128

    public static func scrubText(_ raw: String, maxRunes: Int) -> String {
        guard maxRunes > 0 else { return "" }
        var current = SecretScanner.redact(raw).redacted
        current = replacingMatches(in: current, regex: bearerRegex, template: "Bearer [redacted]")
        current = replacingMatches(in: current, regex: emailRegex, template: "[redacted-email]")
        current = replacingMatches(in: current, regex: ipv4Regex, template: "[redacted-ip]")
        current = replacingMatches(in: current, regex: pathRegex, template: "/[redacted-path]")
        return stripUnsafeScalarsAndTrim(current, maxRunes: maxRunes)
    }

    public static func sanitizeErrorCode(_ raw: String) -> String {
        var out = String.UnicodeScalarView()
        out.reserveCapacity(min(raw.unicodeScalars.count, maxErrorCodeLength))
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            let allowed = (v >= 0x61 && v <= 0x7A)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x30 && v <= 0x39)
                || v == 0x5F || v == 0x2E || v == 0x3A || v == 0x2F || v == 0x2D
            if allowed {
                out.append(scalar)
                if out.count == maxErrorCodeLength {
                    break
                }
            }
        }
        return out.isEmpty ? "unknown_error" : String(out)
    }

    public static func sanitizeVersion(_ raw: String) -> String {
        let cleaned = stripUnsafeScalarsAndTrim(raw, maxRunes: maxVersionRunes)
        return cleaned.isEmpty ? "0.1.0" : cleaned
    }

    public static func sanitizeContext(
        _ raw: [String: ZDRTelemetryContextValue]
    ) -> [String: ZDRTelemetryContextValue] {
        var result: [String: ZDRTelemetryContextValue] = [:]
        result.reserveCapacity(min(raw.count, maxContextKeys))

        for key in raw.keys.sorted() {
            if result.count >= maxContextKeys {
                break
            }
            guard isValidContextKey(key), let value = raw[key] else {
                continue
            }
            switch value {
            case .string(let text):
                result[key] = .string(scrubText(text, maxRunes: maxContextStringRunes))
            case .bool:
                result[key] = value
            case .int:
                result[key] = value
            case .double(let number):
                if number.isFinite {
                    result[key] = .double(number)
                }
            }
        }
        return result
    }

    internal static func stripUnsafeScalarsAndTrim(_ raw: String, maxRunes: Int? = nil) -> String {
        var out = String.UnicodeScalarView()
        out.reserveCapacity(min(raw.unicodeScalars.count, maxRunes ?? raw.unicodeScalars.count))
        var pendingSpace = false

        for scalar in raw.unicodeScalars {
            let category = scalar.properties.generalCategory
            if category == .format {
                continue
            }
            if scalar.properties.isWhitespace {
                if !out.isEmpty {
                    pendingSpace = true
                }
                continue
            }
            if category == .control {
                continue
            }
            if pendingSpace {
                if let limit = maxRunes, out.count + 1 >= limit {
                    break
                }
                out.append(" ")
                pendingSpace = false
            }
            if let limit = maxRunes, out.count >= limit {
                break
            }
            out.append(scalar)
        }
        return String(out)
    }

    private static func replacingMatches(
        in text: String,
        regex: NSRegularExpression,
        template: String
    ) -> String {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }

    private static func isValidContextKey(_ key: String) -> Bool {
        let scalars = key.unicodeScalars
        guard !scalars.isEmpty, scalars.count <= maxContextKeyLength else {
            return false
        }
        for scalar in scalars {
            let v = scalar.value
            let allowed = (v >= 0x61 && v <= 0x7A)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x30 && v <= 0x39)
                || v == 0x5F || v == 0x2E || v == 0x2D
            if !allowed {
                return false
            }
        }
        return true
    }
}

// MARK: - Wire Error Event (`POST /v1/telemetry/errors`)

public struct ZDRTelemetryErrorEvent: Encodable, Equatable, Sendable {
    public let app: String
    public let version: String
    public let os: String
    public let arch: String
    public let channel: ZDRTelemetryChannel
    public let category: ZDRTelemetryCategory
    public let errorCode: String
    public let errorSummary: String
    public let context: [String: ZDRTelemetryContextValue]?
    public let occurredAtMS: Int64

    private enum CodingKeys: String, CodingKey {
        case app
        case version
        case os
        case arch
        case channel
        case category
        case errorCode = "error_code"
        case errorSummary = "error_summary"
        case context
        case occurredAtMS = "occurred_at_ms"
    }

    public init(
        app: String = "zdr-ios",
        version: String = ZDRTelemetryErrorEvent.currentAppVersion(),
        os: String = "ios",
        arch: String = ZDRTelemetryErrorEvent.currentArch,
        channel: ZDRTelemetryChannel = ZDRTelemetryChannel.detectCurrent(),
        category: ZDRTelemetryCategory,
        errorCode: String,
        errorSummary: String,
        context: [String: ZDRTelemetryContextValue] = [:],
        occurredAtMS: Int64
    ) {
        self.app = app
        self.version = ZDRTelemetryScrubber.sanitizeVersion(version)
        self.os = os
        self.arch = arch
        self.channel = channel
        self.category = category
        self.errorCode = ZDRTelemetryScrubber.sanitizeErrorCode(errorCode)
        self.errorSummary = ZDRTelemetryScrubber.scrubText(errorSummary, maxRunes: 512)
        let cleanContext = ZDRTelemetryScrubber.sanitizeContext(context)
        self.context = cleanContext.isEmpty ? nil : cleanContext
        self.occurredAtMS = occurredAtMS
    }

    public static var currentArch: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }

    public static func currentAppVersion(bundle: Bundle = .main) -> String {
        formatAppVersion(
            shortVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            buildVersion: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        )
    }

    internal static func formatAppVersion(shortVersion: String?, buildVersion: String?) -> String {
        let short = ZDRTelemetryScrubber.stripUnsafeScalarsAndTrim(shortVersion ?? "")
        let build = ZDRTelemetryScrubber.stripUnsafeScalarsAndTrim(buildVersion ?? "")
        let combined: String
        if !short.isEmpty && !build.isEmpty {
            combined = "\(short) (\(build))"
        } else if !short.isEmpty {
            combined = short
        } else if !build.isEmpty {
            combined = build
        } else {
            return "0.1.0"
        }
        return ZDRTelemetryScrubber.sanitizeVersion(combined)
    }
}

// MARK: - Telemetry Transport

public protocol ZDRTelemetryTransporting: Sendable {
    func send(payload: Data, bearerToken: String?) async -> Int?
}

public final class ZDRHTTPTelemetryTransport: ZDRTelemetryTransporting, @unchecked Sendable {
    public static let maxPayloadBytes = 16 * 1024
    public static let requestTimeoutSeconds: TimeInterval = 8

    public let endpointURL: URL
    private let session: URLSession
    private let ownsSession: Bool
    private let suppressInAutomatedTests: Bool

    public init(
        apiOrigin: URL = ZDRCloudTransport.defaultAPIOrigin,
        session: URLSession? = nil,
        suppressInAutomatedTests: Bool = true
    ) {
        self.endpointURL = apiOrigin.appendingPathComponent("v1/telemetry/errors")
        self.suppressInAutomatedTests = suppressInAutomatedTests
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
            && session.configuration.timeoutIntervalForRequest == Self.requestTimeoutSeconds
            && session.delegate is ZDRRedirectBlockingDelegate
    }

    public func send(payload: Data, bearerToken: String?) async -> Int? {
        if suppressInAutomatedTests && ownsSession && ZDRClientTelemetryEnvironment.isAutomatedTestOrQARun() {
            return nil
        }
        guard !payload.isEmpty, payload.count <= Self.maxPayloadBytes else {
            return nil
        }

        var request = URLRequest(
            url: endpointURL,
            cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
            timeoutInterval: Self.requestTimeoutSeconds
        )
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let rawToken = bearerToken?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawToken.isEmpty {
            request.setValue("Bearer \(rawToken)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = payload

        do {
            let (_, response) = try await session.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode
        } catch {
            return nil
        }
    }
}

// MARK: - Telemetry Reporter (Dedup, Burst Control, Policy Enforcement & Burn Reset)

public final class ZDRClientTelemetryReporter: @unchecked Sendable {
    private let lock = NSLock()
    private let transport: any ZDRTelemetryTransporting
    private let versionProvider: @Sendable () -> String
    private let channelProvider: @Sendable () -> ZDRTelemetryChannel
    private let nowProvider: @Sendable () -> Date
    private let dedupWindowSeconds: TimeInterval
    private let maxEventsPerMinute: Int
    private let tokenProvider: @Sendable () -> String?
    internal var maxPayloadBytes: Int = ZDRHTTPTelemetryTransport.maxPayloadBytes

    private var _isUserEnabled: Bool = true
    private var _isRequiredByPolicy: Bool = false
    private var lastSentByKey: [String: Date] = [:]
    private var recentTimestamps: [Date] = []
    private var nextTaskID: UInt64 = 0
    private var activeTasks: [UInt64: Task<Int?, Never>] = [:]

    public init(
        transport: any ZDRTelemetryTransporting,
        versionProvider: @escaping @Sendable () -> String = { ZDRTelemetryErrorEvent.currentAppVersion() },
        channelProvider: @escaping @Sendable () -> ZDRTelemetryChannel = { ZDRTelemetryChannel.detectCurrent() },
        nowProvider: @escaping @Sendable () -> Date = { Date() },
        dedupWindowSeconds: TimeInterval = 300,
        maxEventsPerMinute: Int = 10,
        tokenProvider: @escaping @Sendable () -> String? = { nil }
    ) {
        self.transport = transport
        self.versionProvider = versionProvider
        self.channelProvider = channelProvider
        self.nowProvider = nowProvider
        self.dedupWindowSeconds = max(0, dedupWindowSeconds)
        self.maxEventsPerMinute = max(1, maxEventsPerMinute)
        self.tokenProvider = tokenProvider
    }

    public var isUserEnabled: Bool {
        get { lock.withLock { _isUserEnabled } }
        set { lock.withLock { _isUserEnabled = newValue } }
    }

    public var isRequiredByPolicy: Bool {
        get { lock.withLock { _isRequiredByPolicy } }
        set { lock.withLock { _isRequiredByPolicy = newValue } }
    }

    public var isEffectivelyEnabled: Bool {
        lock.withLock { _isRequiredByPolicy || _isUserEnabled }
    }

    public func makeEvent(
        category: ZDRTelemetryCategory,
        errorCode: String,
        summary: String,
        context: [String: ZDRTelemetryContextValue] = [:]
    ) -> ZDRTelemetryErrorEvent {
        makeEvent(category: category, errorCode: errorCode, summary: summary, context: context, at: nowProvider())
    }

    @discardableResult
    public func record(
        category: ZDRTelemetryCategory,
        errorCode: String,
        summary: String,
        context: [String: ZDRTelemetryContextValue] = [:]
    ) -> Task<Int?, Never>? {
        guard isEffectivelyEnabled else {
            return nil
        }

        let now = nowProvider()
        let event = makeEvent(
            category: category,
            errorCode: errorCode,
            summary: summary,
            context: context,
            at: now
        )
        guard let payload = try? JSONEncoder().encode(event),
              payload.count <= maxPayloadBytes else {
            return nil
        }

        let dedupKey = "\(event.category.rawValue)|\(event.errorCode)"
        let token = tokenProvider()

        return lock.withLock { () -> Task<Int?, Never>? in
            if let lastSent = lastSentByKey[dedupKey] {
                let elapsed = now.timeIntervalSince(lastSent)
                if elapsed >= 0 && elapsed < dedupWindowSeconds {
                    return nil
                }
            }
            recentTimestamps.removeAll { ts in
                let age = now.timeIntervalSince(ts)
                return age < 0 || age >= 60.0
            }
            guard recentTimestamps.count < maxEventsPerMinute else {
                return nil
            }

            lastSentByKey[dedupKey] = now
            recentTimestamps.append(now)
            nextTaskID &+= 1
            let taskID = nextTaskID
            let transport = self.transport
            let task = Task.detached(priority: .utility) { [weak self] in
                let status = await transport.send(payload: payload, bearerToken: token)
                self?.removeActiveTask(id: taskID)
                return status
            }
            activeTasks[taskID] = task
            return task
        }
    }

    public func resetForBurn() {
        let tasksToCancel: [Task<Int?, Never>] = lock.withLock {
            lastSentByKey.removeAll()
            recentTimestamps.removeAll()
            let tasks = Array(activeTasks.values)
            activeTasks.removeAll()
            return tasks
        }
        for task in tasksToCancel {
            task.cancel()
        }
    }

    private func makeEvent(
        category: ZDRTelemetryCategory,
        errorCode: String,
        summary: String,
        context: [String: ZDRTelemetryContextValue],
        at now: Date
    ) -> ZDRTelemetryErrorEvent {
        ZDRTelemetryErrorEvent(
            version: versionProvider(),
            channel: channelProvider(),
            category: category,
            errorCode: errorCode,
            errorSummary: summary,
            context: context,
            occurredAtMS: Int64((now.timeIntervalSince1970 * 1000.0).rounded())
        )
    }

    private func removeActiveTask(id: UInt64) {
        lock.withLock {
            _ = activeTasks.removeValue(forKey: id)
        }
    }
}

// MARK: - Non-Sensitive Unclean Termination Crash Sentinel

public struct ZDRCrashSentinelMarker: Codable, Equatable, Sendable {
    public let version: String
    public let channel: String
    public let lastPhase: String
    public let startedAtMS: Int64

    public init(version: String, channel: String, lastPhase: String, startedAtMS: Int64) {
        self.version = version
        self.channel = channel
        self.lastPhase = lastPhase
        self.startedAtMS = startedAtMS
    }
}

public final class ZDRCrashSentinelStore: @unchecked Sendable {
    private let lock = NSLock()
    public let directoryURL: URL
    public let markerFileURL: URL

    public init(directoryURL: URL? = nil) {
        let resolvedDir = directoryURL ?? Self.defaultDirectoryURL()
        self.directoryURL = resolvedDir
        self.markerFileURL = resolvedDir.appendingPathComponent("session_marker.json")
    }

    public func consumePreviousUncleanMarker() -> ZDRCrashSentinelMarker? {
        lock.withLock {
            guard let data = try? Data(contentsOf: markerFileURL) else {
                return nil
            }
            try? FileManager.default.removeItem(at: markerFileURL)
            return try? JSONDecoder().decode(ZDRCrashSentinelMarker.self, from: data)
        }
    }

    public func markActive(
        version: String,
        channel: String,
        phase: String,
        nowMS: Int64 = Int64((Date().timeIntervalSince1970 * 1000.0).rounded())
    ) {
        lock.withLock {
            let marker = ZDRCrashSentinelMarker(
                version: ZDRTelemetryScrubber.sanitizeVersion(version),
                channel: ZDRTelemetryScrubber.sanitizeErrorCode(channel),
                lastPhase: ZDRTelemetryScrubber.sanitizeErrorCode(phase),
                startedAtMS: nowMS
            )
            if let encoded = try? JSONEncoder().encode(marker) {
                try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
                Self.excludeFromBackup(directoryURL)
                try? encoded.write(
                    to: markerFileURL,
                    options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
                )
                Self.excludeFromBackup(markerFileURL)
            }
        }
    }

    public func markCleanExit() {
        lock.withLock {
            try? FileManager.default.removeItem(at: markerFileURL)
        }
    }

    public func wipeForBurn() {
        markCleanExit()
    }

    internal static func defaultDirectoryURL(
        baseURL: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    ) -> URL {
        let base = baseURL ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("ZDRDiagnostics", isDirectory: true)
    }

    private static func excludeFromBackup(_ url: URL) {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
    }
}
