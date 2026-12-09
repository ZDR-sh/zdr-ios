import Foundation
import UIKit
import UserNotifications
import ZDRProtocol

/// Bridges the local system notification centre to the hosted agent surface.
///
/// The categories and actions are registered in `LocalHostedAgentNotifier`;
/// this object translates local notification responses into in-app actions while
/// enforcing the Face ID lock boundary so approval decisions can never be
/// resolved while the app is locked.
final class HostedAgentNotificationRouter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = HostedAgentNotificationRouter()
    static let foregroundPresentationOptions: UNNotificationPresentationOptions = [.banner, .list, .sound]

    /// Supplies the current Face ID app-lock state. Wired by `ZDRApp` at launch.
    @MainActor
    var isAppLockedProvider: (@MainActor () -> Bool)?

    func install() {
        LocalHostedAgentNotifier.registerCategories()
        UNUserNotificationCenter.current().delegate = self
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        // The agent surface shows the same facts inline. A banner is still the
        // right ambient signal while the app is in the foreground.
        Self.foregroundPresentationOptions
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let actionIdentifier = response.actionIdentifier
        let approvalID = HostedAgentNotificationAction.approvalID(
            from: response.notification.request.content.userInfo
        )
        await dispatchNotificationResponse(
            actionIdentifier: actionIdentifier,
            approvalID: approvalID
        )
    }

    @MainActor
    func handleNotificationResponse(
        actionIdentifier: String,
        userInfo: [AnyHashable: Any],
        notificationCenter: NotificationCenter = .default
    ) {
        let approvalID = HostedAgentNotificationAction.approvalID(from: userInfo)
        dispatchNotificationResponse(
            actionIdentifier: actionIdentifier,
            approvalID: approvalID,
            notificationCenter: notificationCenter
        )
    }

    @MainActor
    private func dispatchNotificationResponse(
        actionIdentifier: String,
        approvalID: String?,
        notificationCenter: NotificationCenter = .default
    ) {
        let isLocked = isAppLockedProvider?() ?? false
        if isLocked {
            // Never post approval decisions while the app is Face ID locked.
            // Opening the agent surface is already gated on !sessionController.isAppLocked.
            notificationCenter.post(
                name: HostedAgentNotificationAction.openAgentNotification,
                object: nil
            )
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
            name: HostedAgentNotificationAction.openAgentNotification,
            object: nil
        )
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
