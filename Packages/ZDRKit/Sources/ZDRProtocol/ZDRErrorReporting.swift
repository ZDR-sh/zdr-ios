import Foundation
import ZDRCrypto
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Release Channel

/// Deployment environment for the `deployment.environment.name` resource attribute.
/// Beta builds are identified for telemetry metadata only; beta status never forces
/// error reporting on.
public enum ZDRReleaseChannel: String, Codable, Sendable, CaseIterable {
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
    ) -> ZDRReleaseChannel {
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

// MARK: - Error Category & Scrubber

/// Coarse error-only categories allowed by the OTLP log contract.
public enum ZDRErrorCategory: String, Codable, Sendable, CaseIterable {
    case updater
    case auth
    case runtime
    case tool
    case network
    case ui
}

/// Scrubs credentials, emails, IP addresses and local home paths from error
/// summaries before they leave the device. Never accepts prompts, context maps,
/// account identifiers or device identifiers.
public enum ZDRErrorScrubber: Sendable {
    private static let bearerRegex = try! NSRegularExpression(
        pattern: #"\bBearer\s+[A-Za-z0-9._~+/=-]+"#,
        options: [.caseInsensitive]
    )
    private static let secretTokenRegex = try! NSRegularExpression(
        pattern: #"\b(?:zdr[_-][A-Za-z0-9._-]{6,}|sk-[A-Za-z0-9_-]{8,}|gh[pousr]_[A-Za-z0-9]{8,})"#,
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
    private static let ipv6Regex = try! NSRegularExpression(
        pattern: #"(?<![0-9A-Fa-f:])(?:[0-9A-Fa-f]{0,4}:){2,7}[0-9A-Fa-f]{0,4}(?![0-9A-Fa-f:])"#,
        options: []
    )
    private static let homePathRegex = try! NSRegularExpression(
        pattern: #"(?:file://)?(?:/private/var|/var/mobile|/Users|/home)/[^\s"'<>|;,)\]]*"#,
        options: []
    )

    public static let maxSummaryRunes = 512
    public static let maxErrorTypeLength = 64

    /// Scrub an error summary and bound it to 512 characters.
    public static func scrubSummary(_ raw: String, maxRunes: Int = maxSummaryRunes) -> String {
        guard maxRunes > 0 else { return "" }
        var current = SecretScanner.redact(raw).redacted
        current = replacingMatches(in: current, regex: bearerRegex, template: "Bearer [redacted]")
        current = replacingMatches(in: current, regex: secretTokenRegex, template: "[redacted-token]")
        current = replacingMatches(in: current, regex: emailRegex, template: "[redacted-email]")
        current = replacingMatches(in: current, regex: ipv4Regex, template: "[redacted-ip]")
        current = replacingMatches(in: current, regex: ipv6Regex, template: "[redacted-ip]")
        current = replacingMatches(in: current, regex: homePathRegex, template: "[redacted-path]")
        return stripUnsafeScalarsAndTrim(current, maxRunes: maxRunes)
    }

    /// Restrict `error.type` to a short, stable, non-identifying token.
    public static func sanitizeErrorType(_ raw: String) -> String {
        var out = String.UnicodeScalarView()
        out.reserveCapacity(min(raw.unicodeScalars.count, maxErrorTypeLength))
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            let allowed = (v >= 0x61 && v <= 0x7A)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x30 && v <= 0x39)
                || v == 0x5F || v == 0x2E || v == 0x3A || v == 0x2F || v == 0x2D
            if allowed {
                out.append(scalar)
                if out.count == maxErrorTypeLength {
                    break
                }
            }
        }
        return out.isEmpty ? "unknown_error" : String(out)
    }

    public static func sanitizeCategory(_ raw: String) -> String {
        let cleaned = sanitizeErrorType(raw)
        return cleaned == "unknown_error" ? ZDRErrorCategory.runtime.rawValue : cleaned
    }

    public static func sanitizeVersion(_ raw: String) -> String {
        let cleaned = stripUnsafeScalarsAndTrim(raw, maxRunes: 64)
        return cleaned.isEmpty ? "0.1.0" : cleaned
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
}

// MARK: - Endpoint Resolution

public enum ZDRLogEndpointResolver {
    public static let defaultEndpointURL = URL(string: "https://otel.zdr.sh/v1/logs")!
    public static let environmentKey = "ZDR_OTEL_LOGS_ENDPOINT"
    public static let infoPlistKey = "ZDROtelLogsEndpoint"

    /// Default `https://otel.zdr.sh/v1/logs`. A debug/test endpoint can be
    /// supplied with the `ZDR_OTEL_LOGS_ENDPOINT` environment variable or the
    /// `ZDROtelLogsEndpoint` Info.plist key. Plain HTTP is accepted only for
    /// loopback test endpoints when `allowLoopback` is true.
    public static func resolve(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
        allowLoopback: Bool = false
    ) -> URL {
        let raw = (environment[environmentKey] ?? (infoDictionary?[infoPlistKey] as? String))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let raw, !raw.isEmpty, let candidate = URL(string: raw), let validated = validate(candidate, allowLoopback: allowLoopback) {
            return validated
        }
        return defaultEndpointURL
    }

    public static func validate(_ url: URL, allowLoopback: Bool = false) -> URL? {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              !host.isEmpty,
              url.user == nil,
              url.password == nil,
              url.fragment == nil else {
            return nil
        }
        if scheme == "https" {
            return url
        }
        if scheme == "http", allowLoopback, host == "127.0.0.1" || host == "localhost" || host.hasSuffix(".localhost") {
            return url
        }
        return nil
    }
}

// MARK: - OTLP/HTTP JSON Payload

public struct ZDROtelLogPayload: Encodable, Equatable, Sendable {
    public let resourceLogs: [ResourceLogs]

    public struct ResourceLogs: Encodable, Equatable, Sendable {
        public let resource: Resource
        public let scopeLogs: [ScopeLogs]
    }

    public struct Resource: Encodable, Equatable, Sendable {
        public let attributes: [KeyValue]
    }

    public struct ScopeLogs: Encodable, Equatable, Sendable {
        public let scope: Scope
        public let logRecords: [LogRecord]
    }

    public struct Scope: Encodable, Equatable, Sendable {
        public let name: String
        public let version: String
    }

    public struct LogRecord: Encodable, Equatable, Sendable {
        public let timeUnixNano: String
        public let observedTimeUnixNano: String
        public let severityNumber: Int
        public let severityText: String
        public let body: AnyValue
        public let attributes: [KeyValue]
    }

    public struct KeyValue: Encodable, Equatable, Sendable {
        public let key: String
        public let value: AnyValue
    }

    public struct AnyValue: Encodable, Equatable, Sendable {
        public let stringValue: String
    }
}

public enum ZDROtelLogPayloadBuilder {
    public static let scopeName = "zdr.error-reporting"
    public static let scopeVersion = "0.1.0"
    public static let severityNumber = 17
    public static let severityText = "ERROR"

    public static func build(
        errorType: String,
        category: ZDRErrorCategory,
        summary: String,
        serviceVersion: String,
        osVersion: String,
        hostArch: String,
        environment: ZDRReleaseChannel,
        now: Date
    ) -> Data? {
        let nanoseconds = String(UInt64(max(0, now.timeIntervalSince1970) * 1_000_000_000))
        let resourceAttributes: [ZDROtelLogPayload.KeyValue] = [
            .init(key: "service.name", value: .init(stringValue: "zdr-ios")),
            .init(key: "service.version", value: .init(stringValue: ZDRErrorScrubber.sanitizeVersion(serviceVersion))),
            .init(key: "os.type", value: .init(stringValue: "ios")),
            .init(key: "os.version", value: .init(stringValue: ZDRErrorScrubber.sanitizeVersion(osVersion))),
            .init(key: "host.arch", value: .init(stringValue: hostArch)),
            .init(key: "deployment.environment.name", value: .init(stringValue: environment.rawValue))
        ]
        let record = ZDROtelLogPayload.LogRecord(
            timeUnixNano: nanoseconds,
            observedTimeUnixNano: nanoseconds,
            severityNumber: severityNumber,
            severityText: severityText,
            body: .init(stringValue: ZDRErrorScrubber.scrubSummary(summary)),
            attributes: [
                .init(key: "error.type", value: .init(stringValue: ZDRErrorScrubber.sanitizeErrorType(errorType))),
                .init(key: "error.category", value: .init(stringValue: category.rawValue))
            ]
        )
        let payload = ZDROtelLogPayload(
            resourceLogs: [
                .init(
                    resource: .init(attributes: resourceAttributes),
                    scopeLogs: [
                        .init(
                            scope: .init(name: scopeName, version: scopeVersion),
                            logRecords: [record]
                        )
                    ]
                )
            ]
        )
        return try? JSONEncoder().encode(payload)
    }
}

// MARK: - OTLP/HTTP Exporter

public protocol ZDRLogExporting: Sendable {
    func send(payload: Data) async -> Int?
}

/// Error-only JSON POST exporter. No bearer token, cookies, account IDs or
/// custom headers are attached.
public final class ZDRHTTPLogExporter: ZDRLogExporting, @unchecked Sendable {
    public static let maxPayloadBytes = 16 * 1024
    public static let requestTimeoutSeconds: TimeInterval = 8

    public let endpointURL: URL
    private let session: URLSession
    private let ownsSession: Bool
    private let suppressInAutomatedTests: Bool

    public init(
        endpointURL: URL = ZDRLogEndpointResolver.resolve(),
        session: URLSession? = nil,
        suppressInAutomatedTests: Bool = true
    ) {
        self.endpointURL = endpointURL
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

    public func send(payload: Data) async -> Int? {
        if suppressInAutomatedTests && ownsSession && isAutomatedTestOrQARun() {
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
        request.httpBody = payload

        do {
            let (_, response) = try await session.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode
        } catch {
            return nil
        }
    }

    private func isAutomatedTestOrQARun() -> Bool {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return true
        }
        return ProcessInfo.processInfo.arguments.contains("--qa-scene")
    }
}

// MARK: - Optional, Default-Off Error Reporter

/// Always-optional, default-off error-only reporter. There is intentionally no
/// API to force reporting from beta/account policy: only the user's toggle can
/// enable it. No network request is made while disabled.
public final class ZDRErrorReporter: @unchecked Sendable {
    private let lock = NSLock()
    private let exporter: any ZDRLogExporting
    private let versionProvider: @Sendable () -> String
    private let channelProvider: @Sendable () -> ZDRReleaseChannel
    private let osVersionProvider: @Sendable () -> String
    private let nowProvider: @Sendable () -> Date

    private var _isEnabled: Bool = false
    private var nextTaskID: UInt64 = 0
    private var activeTasks: [UInt64: Task<Int?, Never>] = [:]

    public init(
        exporter: any ZDRLogExporting = ZDRHTTPLogExporter(),
        versionProvider: @escaping @Sendable () -> String = { ZDRErrorReporter.currentAppVersion() },
        channelProvider: @escaping @Sendable () -> ZDRReleaseChannel = { ZDRReleaseChannel.detectCurrent() },
        osVersionProvider: @escaping @Sendable () -> String = { ZDRErrorReporter.currentOSVersion() },
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.exporter = exporter
        self.versionProvider = versionProvider
        self.channelProvider = channelProvider
        self.osVersionProvider = osVersionProvider
        self.nowProvider = nowProvider
    }

    /// Default OFF. The Settings toggle is always editable; no policy can force it on.
    public var isEnabled: Bool {
        get { lock.withLock { _isEnabled } }
        set { lock.withLock { _isEnabled = newValue } }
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

    public static func currentOSVersion() -> String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    public static func currentAppVersion(bundle: Bundle = .main) -> String {
        let short = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let build = (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !short.isEmpty && !build.isEmpty {
            return "\(short) (\(build))"
        }
        return short.isEmpty ? (build.isEmpty ? "0.1.0" : build) : short
    }

    /// Builds the exact OTLP payload for one error log record.
    public func makePayload(
        errorType: String,
        category: ZDRErrorCategory,
        summary: String,
        now: Date? = nil
    ) -> Data? {
        ZDROtelLogPayloadBuilder.build(
            errorType: errorType,
            category: category,
            summary: summary,
            serviceVersion: versionProvider(),
            osVersion: osVersionProvider(),
            hostArch: Self.currentArch,
            environment: channelProvider(),
            now: now ?? nowProvider()
        )
    }

    @discardableResult
    public func record(
        errorType: String,
        category: ZDRErrorCategory,
        summary: String
    ) -> Task<Int?, Never>? {
        guard isEnabled else { return nil }
        guard let payload = makePayload(errorType: errorType, category: category, summary: summary) else {
            return nil
        }
        return lock.withLock { () -> Task<Int?, Never> in
            nextTaskID &+= 1
            let taskID = nextTaskID
            let exporter = self.exporter
            let task = Task.detached(priority: .utility) { [weak self] in
                let status = await exporter.send(payload: payload)
                self?.removeActiveTask(id: taskID)
                return status
            }
            activeTasks[taskID] = task
            return task
        }
    }

    public func resetForBurn() {
        let tasks: [Task<Int?, Never>] = lock.withLock {
            let current = Array(activeTasks.values)
            activeTasks.removeAll()
            return current
        }
        for task in tasks {
            task.cancel()
        }
    }

    private func removeActiveTask(id: UInt64) {
        lock.withLock { _ = activeTasks.removeValue(forKey: id) }
    }
}
