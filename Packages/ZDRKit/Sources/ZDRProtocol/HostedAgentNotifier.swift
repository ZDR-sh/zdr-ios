import Foundation
import UserNotifications

// MARK: - Notification model

/// A notification the phone should carry. The kinds mirror the platform's
/// event matrix so the copy and the server's own names cannot drift.
public struct HostedAgentNotification: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable, Equatable, CaseIterable {
        case approvalRequested = "agent.approval_requested"
        case runCompleted = "agent.run.completed"
        case runFailed = "agent.run.failed"
        case needsAttention = "agent.needs_attention"

        public var categoryIdentifier: String {
            switch self {
            case .approvalRequested: "ZDR_AGENT_APPROVAL"
            case .runCompleted, .runFailed, .needsAttention: "ZDR_AGENT_RUN"
            }
        }

        public var threadIdentifier: String {
            switch self {
            case .approvalRequested: "zdr.agent.approval"
            case .runCompleted: "zdr.agent.run.completed"
            case .runFailed: "zdr.agent.run.failed"
            case .needsAttention: "zdr.agent.attention"
            }
        }
    }

    public var id: String
    public var kind: Kind
    public var title: String
    public var body: String
    public var agentID: String
    public var approvalID: String?

    public init(
        id: String,
        kind: Kind,
        title: String,
        body: String,
        agentID: String,
        approvalID: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.body = body
        self.agentID = agentID
        self.approvalID = approvalID
    }
}

// MARK: - Delivery seam

/// Delivers a notification. The live implementation is
/// `LocalHostedAgentNotifier` (on-device notification centre).
///
/// APNs hook: a wake-up push should carry the same JSON shape the turn stream
/// uses (`type` with the event object at the root). `HostedAgentStore`
/// `handleRemoteNotification` decodes it with the same frame decoder, so remote
/// delivery is a transport decision, not a second model.
public protocol HostedAgentNotifying: Sendable {
    func requestAuthorization() async -> Bool
    func deliver(_ notification: HostedAgentNotification) async
}

internal protocol HostedAgentNotificationCenterClient: Sendable {
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
    func add(_ request: UNNotificationRequest) async throws
    func setNotificationCategories(_ categories: Set<UNNotificationCategory>)
}

private final class SystemNotificationCenterClient: HostedAgentNotificationCenterClient, @unchecked Sendable {
    private let center: UNUserNotificationCenter

    init(center: UNUserNotificationCenter) {
        self.center = center
    }

    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        try await center.requestAuthorization(options: options)
    }

    func add(_ request: UNNotificationRequest) async throws {
        try await center.add(request)
    }

    func setNotificationCategories(_ categories: Set<UNNotificationCategory>) {
        center.setNotificationCategories(categories)
    }
}

public actor LocalHostedAgentNotifier: HostedAgentNotifying {
    public static let approvalCategory = "ZDR_AGENT_APPROVAL"
    public static let runCategory = "ZDR_AGENT_RUN"
    private let clientProvider: @Sendable () -> any HostedAgentNotificationCenterClient
    private var resolvedClient: (any HostedAgentNotificationCenterClient)?
    private var didRegisterCategories = false

    public init() {
        self.clientProvider = { SystemNotificationCenterClient(center: .current()) }
    }

    public init(center: UNUserNotificationCenter) {
        let client = SystemNotificationCenterClient(center: center)
        self.clientProvider = { client }
    }

    internal init(client: any HostedAgentNotificationCenterClient) {
        self.clientProvider = { client }
    }

    private func centerClient() -> any HostedAgentNotificationCenterClient {
        if let resolvedClient { return resolvedClient }
        let created = clientProvider()
        resolvedClient = created
        return created
    }

    public func requestAuthorization() async -> Bool {
        let client = centerClient()
        registerCategoriesIfNeeded(using: client)
        do {
            return try await client.requestAuthorization(options: [.alert, .badge, .sound])
        } catch {
            return false
        }
    }

    public func deliver(_ notification: HostedAgentNotification) async {
        let client = centerClient()
        registerCategoriesIfNeeded(using: client)
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.sound = .default
        content.categoryIdentifier = notification.kind.categoryIdentifier
        content.threadIdentifier = notification.kind.threadIdentifier
        var userInfo: [String: Any] = [
            HostedAgentNotificationAction.agentIDKey: notification.agentID,
            HostedAgentNotificationAction.kindKey: notification.kind.rawValue,
        ]
        if let approvalID = notification.approvalID {
            userInfo[HostedAgentNotificationAction.approvalIDKey] = approvalID
        }
        content.userInfo = userInfo
        let request = UNNotificationRequest(
            identifier: notification.id,
            content: content,
            trigger: nil
        )
        try? await client.add(request)
    }

    /// Categories and actions the notification centre draws. "Allow once" and
    /// "Deny" map to the same decisions as the in-app sheet.
    private func registerCategoriesIfNeeded(using client: any HostedAgentNotificationCenterClient) {
        guard !didRegisterCategories else { return }
        didRegisterCategories = true
        client.setNotificationCategories(Self.makeCategories())
    }

    /// Builds the notification categories used for hosted agent approvals and runs.
    internal static func makeCategories() -> Set<UNNotificationCategory> {
        let allow = UNNotificationAction(identifier: HostedAgentNotificationAction.allow, title: "Allow once")
        let deny = UNNotificationAction(
            identifier: HostedAgentNotificationAction.deny,
            title: "Deny",
            options: [.destructive]
        )
        let open = UNNotificationAction(identifier: HostedAgentNotificationAction.open, title: "Open agent")
        let approval = UNNotificationCategory(
            identifier: LocalHostedAgentNotifier.approvalCategory,
            actions: [allow, deny],
            intentIdentifiers: [],
            options: []
        )
        let run = UNNotificationCategory(
            identifier: LocalHostedAgentNotifier.runCategory,
            actions: [open],
            intentIdentifiers: [],
            options: []
        )
        return [approval, run]
    }

    /// Registers the categories once. Safe to call from the app delegate at
    /// launch: duplicate registration replaces the same identifiers.
    public static func registerCategories(center: UNUserNotificationCenter = .current()) {
        center.setNotificationCategories(makeCategories())
    }
}

/// The notification actions a person can take without opening the app.
/// The identifiers are shared by the notifier that registers them and the
/// router that turns a tap into a decision.
public enum HostedAgentNotificationAction {
    public static let allow = "ZDR_AGENT_ALLOW"
    public static let deny = "ZDR_AGENT_DENY"
    public static let open = "ZDR_AGENT_OPEN"

    /// The `userInfo` key carrying the approval a decision belongs to.
    public static let approvalIDKey = "approval_id"
    /// The `userInfo` key carrying the agent the approval belongs to.
    public static let agentIDKey = "agent_id"
    /// The `userInfo` key naming the notification kind.
    public static let kindKey = "kind"
    /// The `userInfo` key carrying the event type for a raw event push.
    public static let eventTypeKey = "type"

    /// The app's local notification for an action, delivered to the store by
    /// the app delegate. Using `NotificationCenter` keeps the store free of
    /// `UNUserNotificationCenter` and `UIApplication` while still letting a
    /// notification action resolve an approval that is already on screen.
    public static let decisionNotification = Notification.Name("zdr.hostedAgent.decision")
    public static let openAgentNotification = Notification.Name("zdr.hostedAgent.open")

    public static func decision(for identifier: String) -> HostedAgentApprovalDecision? {
        switch identifier {
        case allow: .allow
        case deny: .deny
        default: nil
        }
    }

    public static func approvalID(from userInfo: [AnyHashable: Any]) -> String? {
        (userInfo[approvalIDKey] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// A notifier that records instead of delivering, for previews and tests.
public actor RecordingHostedAgentNotifier: HostedAgentNotifying {
    public private(set) var delivered: [HostedAgentNotification] = []
    public private(set) var authorizationRequests = 0
    private let granted: Bool

    public init(granted: Bool = true) {
        self.granted = granted
    }

    public func requestAuthorization() async -> Bool {
        authorizationRequests += 1
        return granted
    }

    public func deliver(_ notification: HostedAgentNotification) async {
        delivered.append(notification)
    }
}
