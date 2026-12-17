import BackgroundTasks
import Foundation
import UIKit
import UserNotifications
import ZDRProtocol

/// Bridges the local system notification centre to in-app ZDR.sh routes.
///
/// Categories and actions for both hosted agent notifications and general
/// privacy-first local notifications are registered together in `install()`.
/// This router translates local notification responses into in-app navigation
/// or approval actions while strictly enforcing the Face ID lock boundary so
/// approval decisions can never be resolved while the app is locked.
final class HostedAgentNotificationRouter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    @MainActor static let shared = HostedAgentNotificationRouter(decisionInbox: .shared)
    static let foregroundPresentationOptions: UNNotificationPresentationOptions = [.banner, .list, .sound]
    static let routeNotification = Notification.Name("sh.zdr.notification.route")
    static let routeKey = "zdr_route"

    /// Retains Allow/Deny taps while Face ID is locked or the store has not
    /// bootstrapped yet. Tests get an isolated in-memory inbox by default; the
    /// app's `shared` router uses the persistent shared inbox.
    private let decisionInbox: HostedAgentApprovalDecisionInbox

    @MainActor
    override convenience init() {
        self.init(decisionInbox: HostedAgentApprovalDecisionInbox(defaults: nil))
    }

    @MainActor
    init(decisionInbox: HostedAgentApprovalDecisionInbox) {
        self.decisionInbox = decisionInbox
        super.init()
    }

    /// Supplies the current Face ID app-lock state. Wired by `ZDRApp` at launch.
    @MainActor
    var isAppLockedProvider: (@MainActor () -> Bool)?
    /// Direct route sink installed at launch. NotificationCenter broadcasts are lost
    /// when a notification launches the app before SwiftUI has subscribed, so the
    /// router delivers to the session controller synchronously when available.
    @MainActor
    var routeHandler: (@MainActor (ZDRNotificationRoute) -> Void)?

    static func allNotificationCategories() -> Set<UNNotificationCategory> {
        ZDRNotificationCategoryRegistry.allCategories()
    }

    func install() {
        let center = UNUserNotificationCenter.current()
        center.setNotificationCategories(Self.allNotificationCategories())
        center.delegate = self
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        // The active surface shows the same facts inline. A banner is still the
        // right ambient signal while the app is in the foreground.
        Self.foregroundPresentationOptions
    }

    nonisolated static func parseResponsePayload(
        userInfo: [AnyHashable: Any]
    ) -> (approvalID: String?, route: ZDRNotificationRoute) {
        (
            HostedAgentNotificationAction.approvalID(from: userInfo),
            ZDRNotificationRoute.from(userInfo: userInfo) ?? .hostedAgent
        )
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let payload = Self.parseResponsePayload(userInfo: response.notification.request.content.userInfo)
        await dispatchNotificationResponse(
            actionIdentifier: response.actionIdentifier,
            approvalID: payload.approvalID,
            route: payload.route
        )
    }

    @MainActor
    func handleNotificationResponse(
        actionIdentifier: String,
        userInfo: [AnyHashable: Any],
        notificationCenter: NotificationCenter = .default
    ) {
        let payload = Self.parseResponsePayload(userInfo: userInfo)
        dispatchNotificationResponse(
            actionIdentifier: actionIdentifier,
            approvalID: payload.approvalID,
            route: payload.route,
            notificationCenter: notificationCenter
        )
    }

    @MainActor
    private func dispatchNotificationResponse(
        actionIdentifier: String,
        approvalID: String?,
        route: ZDRNotificationRoute,
        notificationCenter: NotificationCenter = .default
    ) {
        let isLocked = isAppLockedProvider?() ?? false
        if let decision = HostedAgentNotificationAction.decision(for: actionIdentifier),
           let approvalID {
            // Retain the decision before routing: a locked tap or a cold launch
            // whose approval is not loaded yet must never lose the action. The
            // store replays it after unlock/bootstrap and removes it only once
            // the approval is resolved.
            decisionInbox.enqueue(approvalID: approvalID, decision: decision)
            // Always keep the route so the hosted agent surface is presented
            // after unlock (and so the pending decision is visible inline).
            deliverRoute(route, notificationCenter: notificationCenter)
            guard !isLocked else { return }
            notificationCenter.post(
                name: HostedAgentNotificationAction.decisionNotification,
                object: nil,
                userInfo: [
                    HostedAgentNotificationAction.approvalIDKey: approvalID,
                    "decision": decision.rawValue,
                ]
            )
            return
        }

        deliverRoute(route, notificationCenter: notificationCenter)
    }

    @MainActor
    private func deliverRoute(
        _ route: ZDRNotificationRoute,
        notificationCenter: NotificationCenter
    ) {
        if let routeHandler {
            routeHandler(route)
            return
        }
        notificationCenter.post(
            name: Self.routeNotification,
            object: nil,
            userInfo: [Self.routeKey: route]
        )
        if route == .hostedAgent {
            notificationCenter.post(
                name: HostedAgentNotificationAction.openAgentNotification,
                object: nil
            )
        }
    }
}

/// The app's local notification and background refresh entry point.
@MainActor
final class ZDRAppNotificationDelegate: NSObject, UIApplicationDelegate {
    static var adminBackgroundRefreshHandler: (@MainActor () async -> Bool)?
    static var adminPushTokenHandler: (@MainActor (String) async -> Void)?
    private static var didRegisterAdminRefreshTask = false

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        HostedAgentNotificationRouter.shared.install()
        Self.registerAdminBackgroundRefreshIfNeeded()
        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        Task { @MainActor in
            await Self.adminPushTokenHandler?(hex)
        }
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        // A simulator without a push-capable profile, or an offline device,
        // simply retries on the next foreground/admin authorization.
    }

    static func registerAdminBackgroundRefreshIfNeeded() {
        guard !didRegisterAdminRefreshTask,
              Bundle.main.bundleURL.pathExtension == "app",
              !ZDRAppSessionController.isUnitTestingHost() else {
            return
        }
        didRegisterAdminRefreshTask = true
        // The scheduler invokes this launch handler on a background queue. A
        // plain closure formed inside this @MainActor class inherits MainActor
        // isolation, so Swift 6's runtime isolation check traps in
        // dispatch_assert_queue before the Task below can hop to the main actor
        // (TestFlight crashes AD2F91BA / 67695F77, signal 5). Marking the
        // launch handler @Sendable keeps it nonisolated; only the Task hops to
        // @MainActor to read the handler and complete the BGTask.
        BGTaskScheduler.shared.register(forTaskWithIdentifier: AdminSessionStore.backgroundRefreshTaskIdentifier, using: nil) { @Sendable task in
            nonisolated(unsafe) let bgTask = task
            let work = Task { @MainActor in bgTask.setTaskCompleted(success: await Self.runAdminBackgroundRefresh()) }
            bgTask.expirationHandler = { work.cancel() }
        }
    }

    static func runAdminBackgroundRefresh() async -> Bool {
        await adminBackgroundRefreshHandler?() ?? false
    }
}
