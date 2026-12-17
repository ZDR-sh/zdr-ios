import Foundation
import UserNotifications
import ZDRCrypto

// MARK: - Privacy-First Notification Preferences

/// Strict opt-in, privacy-first local notification preferences.
/// Notifications are disabled by default (`isEnabled == false`) and message previews
/// are hidden by default (`showBriefPreviews == false`) so zero prompt or reply text
/// appears on the Lock Screen unless explicitly opted in.
public struct ZDRNotificationPreferences: Codable, Sendable, Equatable {
    public var isEnabled: Bool
    public var notifyOnReplyCompletion: Bool
    public var notifyOnApprovals: Bool
    public var notifyOnAppUpdates: Bool
    public var notifyOnAdminEvents: Bool
    public var showBriefPreviews: Bool

    public init(
        isEnabled: Bool = false,
        notifyOnReplyCompletion: Bool = true,
        notifyOnApprovals: Bool = true,
        notifyOnAppUpdates: Bool = true,
        notifyOnAdminEvents: Bool = true,
        showBriefPreviews: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.notifyOnReplyCompletion = notifyOnReplyCompletion
        self.notifyOnApprovals = notifyOnApprovals
        self.notifyOnAppUpdates = notifyOnAppUpdates
        self.notifyOnAdminEvents = notifyOnAdminEvents
        self.showBriefPreviews = showBriefPreviews
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case notifyOnReplyCompletion
        case notifyOnApprovals
        case notifyOnAppUpdates
        case notifyOnAdminEvents
        case showBriefPreviews
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        self.notifyOnReplyCompletion = try container.decodeIfPresent(Bool.self, forKey: .notifyOnReplyCompletion) ?? true
        self.notifyOnApprovals = try container.decodeIfPresent(Bool.self, forKey: .notifyOnApprovals) ?? true
        self.notifyOnAppUpdates = try container.decodeIfPresent(Bool.self, forKey: .notifyOnAppUpdates) ?? true
        self.notifyOnAdminEvents = try container.decodeIfPresent(Bool.self, forKey: .notifyOnAdminEvents) ?? true
        self.showBriefPreviews = try container.decodeIfPresent(Bool.self, forKey: .showBriefPreviews) ?? false
    }
}

// MARK: - Authorization State, Categories & Routes

public enum ZDRNotificationAuthorizationState: String, Sendable, Equatable {
    case notDetermined
    case authorized
    case denied
    case provisional

    public var canDeliverLocally: Bool {
        self == .authorized || self == .provisional
    }

    internal static func from(_ status: UNAuthorizationStatus) -> ZDRNotificationAuthorizationState {
        switch status {
        case .notDetermined:
            return .notDetermined
        case .authorized:
            return .authorized
        case .denied:
            return .denied
        case .provisional, .ephemeral:
            return .provisional
        @unknown default:
            return .notDetermined
        }
    }
}

public enum ZDRNotificationCategory: Sendable {
    public static let reply = "sh.zdr.notify.reply"
    public static let image = "sh.zdr.notify.image"
    public static let approval = "sh.zdr.notify.approval"
    public static let update = "sh.zdr.notify.update"
    public static let admin = "sh.zdr.notify.admin"

    public static let routeKey = "route"
    public static let sessionIDKey = "session_id"
    public static let versionKey = "version"
    public static let approvalIDKey = "approval_id"
    public static let eventIDKey = "event_id"

    internal static let routeSession = "session"
    internal static let routeHostedAgent = "hosted_agent"
    internal static let routeApproval = "approval"
    internal static let routeAppUpdate = "app_update"
    internal static let routeAdmin = "admin"
}

/// Single canonical registry of all 7 local notification categories used by ZDR.sh so
/// `SystemZDRNotificationDeliverer` and `LocalHostedAgentNotifier` never overwrite each other.
public enum ZDRNotificationCategoryRegistry: Sendable {
    public static func allCategories() -> Set<UNNotificationCategory> {
        let allow = UNNotificationAction(
            identifier: HostedAgentNotificationAction.allow,
            title: "Allow once"
        )
        let deny = UNNotificationAction(
            identifier: HostedAgentNotificationAction.deny,
            title: "Deny",
            options: [.destructive]
        )
        let open = UNNotificationAction(
            identifier: HostedAgentNotificationAction.open,
            title: "Open agent"
        )
        let hostedApproval = UNNotificationCategory(
            identifier: LocalHostedAgentNotifier.approvalCategory,
            actions: [allow, deny, open],
            intentIdentifiers: [],
            options: []
        )
        let hostedRun = UNNotificationCategory(
            identifier: LocalHostedAgentNotifier.runCategory,
            actions: [open],
            intentIdentifiers: [],
            options: []
        )
        let reply = UNNotificationCategory(
            identifier: ZDRNotificationCategory.reply,
            actions: [],
            intentIdentifiers: [],
            options: []
        )
        let image = UNNotificationCategory(
            identifier: ZDRNotificationCategory.image,
            actions: [],
            intentIdentifiers: [],
            options: []
        )
        let approval = UNNotificationCategory(
            identifier: ZDRNotificationCategory.approval,
            actions: [],
            intentIdentifiers: [],
            options: []
        )
        let update = UNNotificationCategory(
            identifier: ZDRNotificationCategory.update,
            actions: [],
            intentIdentifiers: [],
            options: []
        )
        let admin = UNNotificationCategory(
            identifier: ZDRNotificationCategory.admin,
            actions: [],
            intentIdentifiers: [],
            options: []
        )
        return [hostedApproval, hostedRun, reply, image, approval, update, admin]
    }
}

public enum ZDRNotificationRoute: Sendable, Equatable {
    case session(id: String)
    case hostedAgent
    case approval
    case appUpdate
    case admin

    public static func from(userInfo: [AnyHashable: Any]) -> ZDRNotificationRoute? {
        guard let rawRoute = userInfo[ZDRNotificationCategory.routeKey] as? String else {
            return nil
        }
        switch rawRoute {
        case ZDRNotificationCategory.routeSession:
            guard let sessionID = userInfo[ZDRNotificationCategory.sessionIDKey] as? String,
                  !sessionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return .session(id: sessionID)
        case ZDRNotificationCategory.routeHostedAgent:
            return .hostedAgent
        case ZDRNotificationCategory.routeApproval:
            return .approval
        case ZDRNotificationCategory.routeAppUpdate:
            return .appUpdate
        case ZDRNotificationCategory.routeAdmin:
            return .admin
        default:
            return nil
        }
    }
}

// MARK: - Local Notification Events & Privacy-First Rendering

public enum ZDRAppNotificationEvent: Sendable, Equatable {
    case replyCompleted(sessionID: String, targetName: String, dedupKey: String, preview: String?)
    case imageCompleted(sessionID: String, dedupKey: String)
    case approvalRequired(targetName: String, summary: String, approvalID: String, isHostedAgent: Bool)
    case hostedAgentCompleted(agentName: String, dedupKey: String)
    case appUpdateAvailable(version: String, isUrgent: Bool, graceHoursRemaining: Int?)
    case adminEvent(id: Int64, kind: String, severity: String, title: String, detail: String, amountEur: Double?, rail: String?)

    public struct RenderedPayload: Sendable, Equatable {
        public let identifier: String
        public let title: String
        public let body: String
        public let categoryIdentifier: String
        public let threadIdentifier: String
        public let userInfo: [String: String]
        public let isTimeSensitive: Bool
    }

    public var dedupIdentifier: String {
        switch self {
        case .replyCompleted(_, _, let dedupKey, _):
            return "sh.zdr.reply.\(dedupKey)"
        case .imageCompleted(_, let dedupKey):
            return "sh.zdr.image.\(dedupKey)"
        case .approvalRequired(_, _, let approvalID, let isHostedAgent):
            return isHostedAgent ? "sh.zdr.hosted-approval.\(approvalID)" : "sh.zdr.approval.\(approvalID)"
        case .hostedAgentCompleted(_, let dedupKey):
            return "sh.zdr.hosted.\(dedupKey)"
        case .appUpdateAvailable(let version, let isUrgent, _):
            return isUrgent ? "sh.zdr.update.urgent.\(version)" : "sh.zdr.update.\(version)"
        case .adminEvent(let id, _, _, _, _, _, _):
            return "sh.zdr.admin.event.\(id)"
        }
    }

    public var categoryIdentifier: String {
        switch self {
        case .replyCompleted:
            return ZDRNotificationCategory.reply
        case .hostedAgentCompleted:
            return LocalHostedAgentNotifier.runCategory
        case .imageCompleted:
            return ZDRNotificationCategory.image
        case .approvalRequired(_, _, _, let isHostedAgent):
            return isHostedAgent
                ? LocalHostedAgentNotifier.approvalCategory
                : ZDRNotificationCategory.approval
        case .appUpdateAvailable:
            return ZDRNotificationCategory.update
        case .adminEvent:
            return ZDRNotificationCategory.admin
        }
    }

    public var route: ZDRNotificationRoute {
        switch self {
        case .replyCompleted(let sessionID, _, _, _):
            return .session(id: sessionID)
        case .imageCompleted(let sessionID, _):
            return .session(id: sessionID)
        case .approvalRequired(_, _, _, let isHostedAgent):
            return isHostedAgent ? .hostedAgent : .approval
        case .hostedAgentCompleted:
            return .hostedAgent
        case .appUpdateAvailable:
            return .appUpdate
        case .adminEvent:
            return .admin
        }
    }

    public func isPermitted(by preferences: ZDRNotificationPreferences) -> Bool {
        guard preferences.isEnabled else { return false }
        switch self {
        case .replyCompleted, .imageCompleted, .hostedAgentCompleted:
            return preferences.notifyOnReplyCompletion
        case .approvalRequired:
            return preferences.notifyOnApprovals
        case .appUpdateAvailable:
            return preferences.notifyOnAppUpdates
        case .adminEvent:
            return preferences.notifyOnAdminEvents
        }
    }

    /// Redacts secrets via `SecretScanner`, collapses whitespace, and caps length strictly.
    public static func sanitizedPreview(_ raw: String?, maxLength: Int = 96) -> String? {
        guard let raw else { return nil }
        let redacted = SecretScanner.redact(raw).redacted
        let collapsed = redacted
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return nil }
        let safeLimit = max(16, maxLength)
        guard collapsed.count > safeLimit else { return collapsed }
        let prefixText = String(collapsed.prefix(safeLimit - 3)).trimmingCharacters(in: .whitespaces)
        return "\(prefixText)..."
    }

    public func render(preferences: ZDRNotificationPreferences) -> RenderedPayload {
        switch self {
        case .replyCompleted(let sessionID, let targetName, _, let preview):
            let safeTarget = Self.sanitizedLabel(targetName, fallback: "ZDR.sh")
            let fallbackBody = "\(safeTarget) finished responding. Open ZDR.sh to read it."
            let body: String
            if preferences.showBriefPreviews, let snippet = Self.sanitizedPreview(preview) {
                body = snippet
            } else {
                body = fallbackBody
            }
            return RenderedPayload(
                identifier: dedupIdentifier,
                title: "Reply ready",
                body: body,
                categoryIdentifier: ZDRNotificationCategory.reply,
                threadIdentifier: "sh.zdr.thread.session.\(sessionID)",
                userInfo: [
                    ZDRNotificationCategory.routeKey: ZDRNotificationCategory.routeSession,
                    ZDRNotificationCategory.sessionIDKey: sessionID
                ],
                isTimeSensitive: false
            )

        case .imageCompleted(let sessionID, _):
            return RenderedPayload(
                identifier: dedupIdentifier,
                title: "Picture ready",
                body: "Your picture finished generating. Open ZDR.sh to view it.",
                categoryIdentifier: ZDRNotificationCategory.image,
                threadIdentifier: "sh.zdr.thread.session.\(sessionID)",
                userInfo: [
                    ZDRNotificationCategory.routeKey: ZDRNotificationCategory.routeSession,
                    ZDRNotificationCategory.sessionIDKey: sessionID
                ],
                isTimeSensitive: false
            )

        case .approvalRequired(let targetName, let summary, let approvalID, let isHostedAgent):
            let safeTarget = Self.sanitizedLabel(targetName, fallback: isHostedAgent ? "Your agent" : "ZDR.sh")
            let fallbackBody = "\(safeTarget) is waiting for your approval."
            let body: String
            if preferences.showBriefPreviews, let snippet = Self.sanitizedPreview(summary) {
                body = snippet
            } else {
                body = fallbackBody
            }
            return RenderedPayload(
                identifier: dedupIdentifier,
                title: "Approval needed",
                body: body,
                categoryIdentifier: isHostedAgent
                    ? LocalHostedAgentNotifier.approvalCategory
                    : ZDRNotificationCategory.approval,
                threadIdentifier: isHostedAgent ? "sh.zdr.thread.hosted-agent" : "sh.zdr.thread.approval",
                userInfo: [
                    ZDRNotificationCategory.routeKey: isHostedAgent
                        ? ZDRNotificationCategory.routeHostedAgent
                        : ZDRNotificationCategory.routeApproval,
                    ZDRNotificationCategory.approvalIDKey: approvalID
                ],
                isTimeSensitive: true
            )

        case .hostedAgentCompleted(let agentName, _):
            let safeAgent = Self.sanitizedLabel(agentName, fallback: "Your hosted agent")
            return RenderedPayload(
                identifier: dedupIdentifier,
                title: "Agent finished",
                body: "\(safeAgent) finished its task. Open ZDR.sh to review.",
                categoryIdentifier: LocalHostedAgentNotifier.runCategory,
                threadIdentifier: "sh.zdr.thread.hosted-agent",
                userInfo: [
                    ZDRNotificationCategory.routeKey: ZDRNotificationCategory.routeHostedAgent
                ],
                isTimeSensitive: false
            )

        case .appUpdateAvailable(let version, let isUrgent, let graceHoursRemaining):
            let safeVersion = Self.sanitizedLabel(version, fallback: "a newer version")
            let title = isUrgent ? "Update required soon" : "ZDR.sh update available"
            let body: String
            if isUrgent {
                if let hours = graceHoursRemaining, hours > 0 {
                    body = "Version \(safeVersion) is available. Update within \(hours)h to keep using ZDR.sh."
                } else {
                    body = "Version \(safeVersion) is required to keep using ZDR.sh."
                }
            } else {
                body = "Version \(safeVersion) is ready to install."
            }
            return RenderedPayload(
                identifier: dedupIdentifier,
                title: title,
                body: body,
                categoryIdentifier: ZDRNotificationCategory.update,
                threadIdentifier: "sh.zdr.thread.update",
                userInfo: [
                    ZDRNotificationCategory.routeKey: ZDRNotificationCategory.routeAppUpdate,
                    ZDRNotificationCategory.versionKey: safeVersion
                ],
                isTimeSensitive: isUrgent
            )

        case .adminEvent(let id, let kind, let severity, let title, let detail, let amountEur, let rail):
            let kindLabel = AdminEventKind(rawValue: kind).displayTitle
            let safeTitle = Self.sanitizedLabel(title, fallback: kindLabel)
            let fallbackBody = "\(kindLabel). Open ZDR.sh to review."
            let body: String
            if preferences.showBriefPreviews {
                var parts: [String] = []
                if let amountEur {
                    parts.append(String(format: "EUR %.2f", amountEur))
                }
                if let rail = rail?.trimmingCharacters(in: .whitespacesAndNewlines), !rail.isEmpty {
                    parts.append(rail)
                }
                if let snippet = Self.sanitizedPreview(detail, maxLength: 96) {
                    parts.append(snippet)
                }
                body = parts.isEmpty ? fallbackBody : Self.sanitizedPreview(parts.joined(separator: " · "), maxLength: 120) ?? fallbackBody
            } else {
                body = fallbackBody
            }
            let normalizedSeverity = severity.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            // Every sale and deposit is money arriving: alert even under Focus,
            // not only disputes and provider warnings. The app also carries the
            // Time Sensitive Notifications entitlement since Build 22.
            let isMoneyMovement = kind == AdminEventKind.depositDetected.rawValue
                || kind == AdminEventKind.depositCredited.rawValue
                || kind == AdminEventKind.planActivated.rawValue
                || kind == AdminEventKind.planRenewed.rawValue
            let isUrgent = normalizedSeverity == "critical"
                || normalizedSeverity == "error"
                || kind == AdminEventKind.paymentDisputed.rawValue
                || kind == AdminEventKind.providerWarning.rawValue
                || isMoneyMovement
            return RenderedPayload(
                identifier: dedupIdentifier,
                title: safeTitle,
                body: body,
                categoryIdentifier: ZDRNotificationCategory.admin,
                threadIdentifier: "sh.zdr.thread.admin",
                userInfo: [
                    ZDRNotificationCategory.routeKey: ZDRNotificationCategory.routeAdmin,
                    ZDRNotificationCategory.eventIDKey: String(id)
                ],
                isTimeSensitive: isUrgent
            )
        }
    }

    private static func sanitizedLabel(_ raw: String, fallback: String) -> String {
        let cleaned = SecretScanner.redact(raw).redacted
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return fallback }
        return String(cleaned.prefix(48))
    }
}

// MARK: - Delivery Seam & 100% Local Notification Center Implementation

public protocol ZDRNotificationDelivering: Sendable {
    func authorizationStatus() async -> ZDRNotificationAuthorizationState
    func requestAuthorization() async -> Bool
    func deliver(_ event: ZDRAppNotificationEvent, preferences: ZDRNotificationPreferences) async
    func removeAllDeliveredAndPending() async
}

internal protocol ZDRUserNotificationCenterClient: Sendable {
    func authorizationStatus() async -> ZDRNotificationAuthorizationState
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
    func add(_ request: UNNotificationRequest) async throws
    func setNotificationCategories(_ categories: Set<UNNotificationCategory>)
    func removeAllDeliveredNotifications()
    func removeAllPendingNotificationRequests()
}

extension UNUserNotificationCenter: @retroactive @unchecked Sendable, ZDRUserNotificationCenterClient {
    func authorizationStatus() async -> ZDRNotificationAuthorizationState {
        let settings = await notificationSettings()
        return ZDRNotificationAuthorizationState.from(settings.authorizationStatus)
    }
}

private struct UnavailableZDRUserNotificationCenterClient: ZDRUserNotificationCenterClient {
    func authorizationStatus() async -> ZDRNotificationAuthorizationState { .notDetermined }
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool { false }
    func add(_ request: UNNotificationRequest) async throws {}
    func setNotificationCategories(_ categories: Set<UNNotificationCategory>) {}
    func removeAllDeliveredNotifications() {}
    func removeAllPendingNotificationRequests() {}
}

/// 100% local notification deliverer backed strictly by `UNUserNotificationCenter`.
/// Never calls `registerForRemoteNotifications()`, applies `SecretScanner.redact` + length caps
/// to any optional previews, and hides sensitive message content by default.
public final class SystemZDRNotificationDeliverer: ZDRNotificationDelivering, @unchecked Sendable {
    private let lock = NSLock()
    private let clientProvider: @Sendable () -> any ZDRUserNotificationCenterClient
    private var resolvedClient: (any ZDRUserNotificationCenterClient)?
    private var didRegisterCategories = false

    public init() {
        self.clientProvider = {
            guard Bundle.main.bundleURL.pathExtension == "app" else {
                return UnavailableZDRUserNotificationCenterClient()
            }
            return UNUserNotificationCenter.current()
        }
    }

    public init(center: UNUserNotificationCenter) {
        self.clientProvider = { center }
    }

    internal init(client: any ZDRUserNotificationCenterClient) {
        self.clientProvider = { client }
    }

    private func client() -> any ZDRUserNotificationCenterClient {
        lock.withLock {
            if let resolvedClient {
                return resolvedClient
            }
            let created = clientProvider()
            resolvedClient = created
            return created
        }
    }

    private func registerCategoriesIfNeeded(using client: any ZDRUserNotificationCenterClient) {
        let shouldRegister = lock.withLock { () -> Bool in
            guard !didRegisterCategories else { return false }
            didRegisterCategories = true
            return true
        }
        guard shouldRegister else { return }
        client.setNotificationCategories(Self.makeCategories())
    }

    internal static func makeCategories() -> Set<UNNotificationCategory> {
        ZDRNotificationCategoryRegistry.allCategories()
    }

    public func authorizationStatus() async -> ZDRNotificationAuthorizationState {
        await client().authorizationStatus()
    }

    public func requestAuthorization() async -> Bool {
        let resolved = client()
        registerCategoriesIfNeeded(using: resolved)
        do {
            return try await resolved.requestAuthorization(options: [.alert, .sound])
        } catch {
            return false
        }
    }

    public func deliver(_ event: ZDRAppNotificationEvent, preferences: ZDRNotificationPreferences) async {
        guard event.isPermitted(by: preferences) else { return }
        let resolved = client()
        let status = await resolved.authorizationStatus()
        guard status.canDeliverLocally else { return }

        registerCategoriesIfNeeded(using: resolved)
        let payload = event.render(preferences: preferences)

        let content = UNMutableNotificationContent()
        content.title = payload.title
        content.body = payload.body
        content.sound = .default
        content.categoryIdentifier = payload.categoryIdentifier
        content.threadIdentifier = payload.threadIdentifier
        content.userInfo = payload.userInfo
        content.interruptionLevel = payload.isTimeSensitive ? .timeSensitive : .active

        let request = UNNotificationRequest(
            identifier: payload.identifier,
            content: content,
            trigger: nil
        )
        try? await resolved.add(request)
    }

    public func removeAllDeliveredAndPending() async {
        let resolved = client()
        resolved.removeAllPendingNotificationRequests()
        resolved.removeAllDeliveredNotifications()
    }
}

// MARK: - Deterministic Test Double

public actor RecordingZDRNotificationDeliverer: ZDRNotificationDelivering {
    public private(set) var deliveredEvents: [ZDRAppNotificationEvent] = []
    public private(set) var deliveredPayloads: [ZDRAppNotificationEvent.RenderedPayload] = []
    public private(set) var authorizationRequestCount: Int = 0
    public private(set) var removeAllCount: Int = 0

    private var currentStatus: ZDRNotificationAuthorizationState
    private let grantOnRequest: Bool

    public init(
        initialStatus: ZDRNotificationAuthorizationState = .notDetermined,
        grantOnRequest: Bool = true
    ) {
        self.currentStatus = initialStatus
        self.grantOnRequest = grantOnRequest
    }

    public func setStatus(_ status: ZDRNotificationAuthorizationState) {
        currentStatus = status
    }

    public func authorizationStatus() async -> ZDRNotificationAuthorizationState {
        currentStatus
    }

    public func requestAuthorization() async -> Bool {
        authorizationRequestCount += 1
        currentStatus = grantOnRequest ? .authorized : .denied
        return grantOnRequest
    }

    public func deliver(_ event: ZDRAppNotificationEvent, preferences: ZDRNotificationPreferences) async {
        guard event.isPermitted(by: preferences) else { return }
        guard currentStatus.canDeliverLocally else { return }
        deliveredEvents.append(event)
        deliveredPayloads.append(event.render(preferences: preferences))
    }

    public func removeAllDeliveredAndPending() async {
        removeAllCount += 1
        deliveredEvents.removeAll()
        deliveredPayloads.removeAll()
    }
}
