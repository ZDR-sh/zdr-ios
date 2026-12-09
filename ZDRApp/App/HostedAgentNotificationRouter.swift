import Foundation
import UIKit
import UserNotifications
import ZDRProtocol

/// Bridges the system notification centre to the agent surface.
///
/// The categories and actions are registered in `LocalHostedAgentNotifier`;
/// this object only translates a response into the app's local notifications.
/// Remote wake-ups are optional: a push with the same event JSON can be
/// forwarded with `HostedAgentStore.handleRemoteNotification`.
final class HostedAgentNotificationRouter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = HostedAgentNotificationRouter()

    func install() {
        LocalHostedAgentNotifier.registerCategories()
        UNUserNotificationCenter.current().delegate = self
    }

    @MainActor
    func registerForRemoteNotifications() {
        UIApplication.shared.registerForRemoteNotifications()
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        // The agent surface shows the same facts inline. A banner is still the
        // right ambient signal while the app is in the foreground.
        [.banner, .list, .sound]
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        if let decision = HostedAgentNotificationAction.decision(for: response.actionIdentifier),
           let approvalID = HostedAgentNotificationAction.approvalID(from: userInfo) {
            NotificationCenter.default.post(
                name: HostedAgentNotificationAction.decisionNotification,
                object: nil,
                userInfo: [
                    HostedAgentNotificationAction.approvalIDKey: approvalID,
                    "decision": decision.rawValue,
                ]
            )
            return
        }

        NotificationCenter.default.post(
            name: HostedAgentNotificationAction.openAgentNotification,
            object: nil
        )
    }
}

/// The app's notification entry points. APNs: `didRegisterForRemoteNotifications`
/// stores the token so a later release can upload it; the push payload uses the
/// same event JSON the stream carries.
@MainActor
final class ZDRAppNotificationDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        HostedAgentNotificationRouter.shared.install()
        HostedAgentNotificationRouter.shared.registerForRemoteNotifications()
        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        UserDefaults.standard.set(token, forKey: "zdr.agent.pushToken")
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        // A simulator without a push environment is not an error the person
        // can act on; local notifications keep working.
    }
}
