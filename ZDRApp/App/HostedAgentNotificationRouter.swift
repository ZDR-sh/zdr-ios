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
            actions: [allow, deny],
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
        return [hostedApproval, hostedRun, reply, image, approval, update]
    }

    func install() {
        LocalHostedAgentNotifier.registerCategories()
        UNUserNotificationCenter.current().setNotificationCategories(Self.allNotificationCategories())
        UNUserNotificationCenter.current().delegate = self
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        // The active surface shows the same facts inline. A banner is still the
        // right ambient signal while the app is in the foreground.
        Self.foregroundPresentationOptions
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let actionIdentifier = response.actionIdentifier
        let userInfo = response.notification.request.content.userInfo
        let approvalID = HostedAgentNotificationAction.approvalID(from: userInfo)
        let route = ZDRNotificationRoute.from(userInfo: userInfo) ?? .hostedAgent
        await dispatchNotificationResponse(
            actionIdentifier: actionIdentifier,
            approvalID: approvalID,
            route: route
        )
    }

    @MainActor
    func handleNotificationResponse(
        actionIdentifier: String,
        userInfo: [AnyHashable: Any],
        notificationCenter: NotificationCenter = .default
    ) {
        let approvalID = HostedAgentNotificationAction.approvalID(from: userInfo)
        let route = ZDRNotificationRoute.from(userInfo: userInfo) ?? .hostedAgent
        dispatchNotificationResponse(
            actionIdentifier: actionIdentifier,
            approvalID: approvalID,
            route: route,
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
