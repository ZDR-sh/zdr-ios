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
final class ZDRNotificationRouter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    @MainActor static let shared = ZDRNotificationRouter()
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
    static var pushTokenHandler: (@MainActor (String) async -> Void)?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        ZDRNotificationRouter.shared.install()
        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        Task { @MainActor in
            await Self.pushTokenHandler?(hex)
        }
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        // A simulator without a push-capable profile, or an offline device,
        // simply retries on the next foreground/admin authorization.
    }


}
