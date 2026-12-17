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

extension UNUserNotificationCenter: HostedAgentNotificationCenterClient {}

private struct UnavailableHostedAgentNotificationCenterClient: HostedAgentNotificationCenterClient {
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool { false }
    func add(_ request: UNNotificationRequest) async throws {}
    func setNotificationCategories(_ categories: Set<UNNotificationCategory>) {}
}

public actor LocalHostedAgentNotifier: HostedAgentNotifying {
    public static let approvalCategory = "ZDR_AGENT_APPROVAL"
    public static let runCategory = "ZDR_AGENT_RUN"
    private let clientProvider: @Sendable () -> any HostedAgentNotificationCenterClient
    private var resolvedClient: (any HostedAgentNotificationCenterClient)?
    private var didRegisterCategories = false

    public init() {
        self.clientProvider = {
            guard Bundle.main.bundleURL.pathExtension == "app" else {
                return UnavailableHostedAgentNotificationCenterClient()
            }
            return UNUserNotificationCenter.current()
        }
    }

    public init(center: UNUserNotificationCenter) {
        self.clientProvider = { center }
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

    /// Builds the unified canonical notification categories so hosted-agent registration
    /// never clobbers app-wide `sh.zdr.notify.*` categories.
    internal static func makeCategories() -> Set<UNNotificationCategory> {
        ZDRNotificationCategoryRegistry.allCategories()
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

// MARK: - Pending approval decision inbox

/// One Allow/Deny choice from a notification action that has not yet been
/// delivered to the hosted-agent store. The action identifier is translated to
/// the decision value once (`allow` -> `.allow`, `deny` -> `.deny`) while the
/// approval identifier is preserved verbatim, so a delayed or cold-launch replay
/// targets the same approval the notification was rendered for.
public struct HostedAgentPendingApprovalDecision: Codable, Sendable, Equatable, Identifiable {
    public var approvalID: String
    public var decision: HostedAgentApprovalDecision
    public var queuedAt: Date

    public var id: String { approvalID }

    public init(
        approvalID: String,
        decision: HostedAgentApprovalDecision,
        queuedAt: Date = Date()
    ) {
        self.approvalID = approvalID
        self.decision = decision
        self.queuedAt = queuedAt
    }
}

/// Main-actor bridge between the notification router and `HostedAgentStore`.
///
/// A tap on Allow/Deny while Face ID is locked (or while a cold launch has not
/// loaded the approval yet) is retained here until the store can resolve it.
/// Writes are idempotent per approval identifier; the newest tap wins because
/// the approver's latest intent is the decision they expect applied.
@MainActor
public final class HostedAgentApprovalDecisionInbox {
    public static let shared = HostedAgentApprovalDecisionInbox()
    public static let defaultStorageKey = "sh.zdr.hostedAgent.pendingApprovalDecisions.v1"

    /// Wired by the app to the Face ID lock state so a retained decision is
    /// never resolved while the app is locked. `nil` allows delivery.
    public var isDeliveryAllowedProvider: (@MainActor () -> Bool)?

    private let defaults: UserDefaults?
    private let storageKey: String
    private var didLoad = false
    private var decisions: [HostedAgentPendingApprovalDecision] = []

    public init(
        defaults: UserDefaults? = .standard,
        storageKey: String = HostedAgentApprovalDecisionInbox.defaultStorageKey
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
    }

    public var isDeliveryAllowed: Bool {
        isDeliveryAllowedProvider?() ?? true
    }

    public var pendingDecisions: [HostedAgentPendingApprovalDecision] {
        loadIfNeeded()
        return decisions
    }

    public var pendingApprovalIDs: Set<String> {
        Set(pendingDecisions.map(\.approvalID))
    }

    public func enqueue(
        approvalID: String,
        decision: HostedAgentApprovalDecision,
        now: Date = Date()
    ) {
        let trimmed = approvalID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        loadIfNeeded()
        let entry = HostedAgentPendingApprovalDecision(
            approvalID: trimmed,
            decision: decision,
            queuedAt: now
        )
        if let index = decisions.firstIndex(where: { $0.approvalID == trimmed }) {
            decisions[index] = entry
        } else {
            decisions.append(entry)
        }
        persist()
    }

    public func remove(approvalID: String) {
        loadIfNeeded()
        let removed = decisions.contains(where: { $0.approvalID == approvalID })
        guard removed else { return }
        decisions.removeAll { $0.approvalID == approvalID }
        persist()
    }

    public func removeAll() {
        loadIfNeeded()
        guard !decisions.isEmpty || defaults?.data(forKey: storageKey) != nil else { return }
        decisions.removeAll()
        persist()
    }

    private func loadIfNeeded() {
        guard !didLoad else { return }
        didLoad = true
        guard let data = defaults?.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([HostedAgentPendingApprovalDecision].self, from: data) else {
            return
        }
        decisions = decoded
    }

    private func persist() {
        guard let defaults else { return }
        if decisions.isEmpty {
            defaults.removeObject(forKey: storageKey)
        } else if let data = try? JSONEncoder().encode(decisions) {
            defaults.set(data, forKey: storageKey)
        }
    }
}

/// A notifier that intentionally suppresses direct delivery when hosted-agent alerts
/// are routed through the privacy-first `ZDRNotificationService`.
public struct NoOpHostedAgentNotifier: HostedAgentNotifying {
    public init() {}

    public func requestAuthorization() async -> Bool { false }
    public func deliver(_ notification: HostedAgentNotification) async {}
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
