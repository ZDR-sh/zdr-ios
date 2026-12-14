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
    static let shared = HostedAgentNotificationRouter()
    static let foregroundPresentationOptions: UNNotificationPresentationOptions = [.banner, .list, .sound]
    static let routeNotification = Notification.Name("sh.zdr.notification.route")
    static let routeKey = "zdr_route"

    /// Supplies the current Face ID app-lock state. Wired by `ZDRApp` at launch.
    @MainActor
    var isAppLockedProvider: (@MainActor () -> Bool)?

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
        if isLocked {
            // Never post approval decisions while the app is Face ID locked.
            // Always post the route so `ZDRAppSessionController` can defer it until unlock.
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
            return
        }

        if let decision = HostedAgentNotificationAction.decision(for: actionIdentifier),
           let approvalID {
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

/// The app's local notification entry point.
@MainActor
final class ZDRAppNotificationDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        HostedAgentNotificationRouter.shared.install()
        return true
    }
}
