import BackgroundTasks
import Foundation
import UIKit
import UserNotifications
import ZDRProtocol

/// Bridges the local system notification centre to in-app ZDR.sh routes.
///
/// The name is retained for source compatibility, but the hosted Agent
/// surface (and its Allow/Deny/Open actions) was retired. Only the general
/// privacy-first notifications for sessions, remote-harness approvals, app
/// updates and admin events route into the app.
final class HostedAgentNotificationRouter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    @MainActor static let shared = HostedAgentNotificationRouter()
    static let foregroundPresentationOptions: UNNotificationPresentationOptions = [.banner, .list, .sound]
    static let routeNotification = Notification.Name("sh.zdr.notification.route")
    static let routeKey = "zdr_route"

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

    nonisolated static func isRetiredHostedAction(_ actionIdentifier: String) -> Bool {
        HostedAgentNotificationAction.decision(for: actionIdentifier) != nil
            || actionIdentifier == HostedAgentNotificationAction.open
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let route = ZDRNotificationRoute.from(userInfo: response.notification.request.content.userInfo)
        await dispatchNotificationResponse(
            actionIdentifier: response.actionIdentifier,
            route: route
        )
    }

    @MainActor
    func handleNotificationResponse(
        actionIdentifier: String,
        userInfo: [AnyHashable: Any],
        notificationCenter: NotificationCenter = .default
    ) {
        dispatchNotificationResponse(
            actionIdentifier: actionIdentifier,
            route: ZDRNotificationRoute.from(userInfo: userInfo),
            notificationCenter: notificationCenter
        )
    }

    @MainActor
    private func dispatchNotificationResponse(
        actionIdentifier: String,
        route: ZDRNotificationRoute?,
        notificationCenter: NotificationCenter = .default
    ) {
        guard !Self.isRetiredHostedAction(actionIdentifier) else { return }
        guard let route, route != .hostedAgent else { return }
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
