import Foundation
import Testing
import ZDRCrypto
@testable import ZDRProtocol

@Suite("Build 23: sale and deposit alerts")
struct Build23AdminAlertsTests {
    @Test("Every sale and deposit admin event is Time Sensitive; routine events stay active")
    func saleAndDepositEventsAreTimeSensitive() {
        let prefs = ZDRNotificationPreferences(
            isEnabled: true,
            notifyOnAdminEvents: true,
            showBriefPreviews: true
        )
        for kind in [
            "deposit_detected",
            "deposit_credited",
            "plan_activated",
            "plan_renewed",
        ] {
            let event = ZDRAppNotificationEvent.adminEvent(
                id: 42,
                kind: kind,
                severity: "info",
                title: "Money arrived",
                detail: "Card payment",
                amountEur: 12.50,
                rail: "card"
            )
            let rendered = event.render(preferences: prefs)
            #expect(rendered.isTimeSensitive, "\(kind) must break through Focus")
            #expect(rendered.body.contains("EUR 12.50"))
        }

        let canceled = ZDRAppNotificationEvent.adminEvent(
            id: 43,
            kind: "plan_canceled",
            severity: "warn",
            title: "Plan canceled",
            detail: "scheduled",
            amountEur: nil,
            rail: nil
        )
        #expect(!canceled.render(preferences: prefs).isTimeSensitive)
    }

    @Test("First verified admin session opts into alerts and requests permission once")
    @MainActor
    func firstAdminAuthorizationEnablesAlerts() async {
        let suite = "zdr.test.b23.alerts.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let deliverer = RecordingZDRNotificationDeliverer(
            initialStatus: .notDetermined,
            grantOnRequest: true
        )
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            allowLoopbackForTesting: true,
            notificationDeliverer: deliverer
        )
        await coord.refreshNotificationAuthorizationStatus()
        #expect(coord.notificationAuthorizationState == .notDetermined)

        await coord.enableAdminAlertsOnFirstAuthorization()
        #expect(await deliverer.authorizationRequestCount == 1)
        #expect(coord.notificationAuthorizationState == .authorized)
        #expect(coord.notificationPreferences.isEnabled)
        #expect(coord.notificationPreferences.notifyOnAdminEvents)

        // A later explicit choice is respected; the one-time auto-enable never
        // flips an admin's sale/deposit alerts back on.
        coord.notificationPreferences.notifyOnAdminEvents = false
        await coord.enableAdminAlertsOnFirstAuthorization()
        #expect(!coord.notificationPreferences.notifyOnAdminEvents)
        #expect(await deliverer.authorizationRequestCount == 1)
    }

    @Test("Already-authorized notifications enable admin alerts without a second prompt")
    @MainActor
    func alreadyAuthorizedAdminAlertsEnableWithoutPrompt() async {
        let suite = "zdr.test.b23.alerts.auth.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let deliverer = RecordingZDRNotificationDeliverer(initialStatus: .authorized)
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            allowLoopbackForTesting: true,
            notificationDeliverer: deliverer
        )
        await coord.refreshNotificationAuthorizationStatus()
        await coord.enableAdminAlertsOnFirstAuthorization()
        #expect(await deliverer.authorizationRequestCount == 0)
        #expect(coord.notificationPreferences.isEnabled)
        #expect(coord.notificationPreferences.notifyOnAdminEvents)
    }

    @Test("Denied system permission does not pretend alerts are enabled")
    @MainActor
    func deniedAdminAlertsStayOff() async {
        let suite = "zdr.test.b23.alerts.denied.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let deliverer = RecordingZDRNotificationDeliverer(
            initialStatus: .notDetermined,
            grantOnRequest: false
        )
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            allowLoopbackForTesting: true,
            notificationDeliverer: deliverer
        )
        await coord.refreshNotificationAuthorizationStatus()
        await coord.enableAdminAlertsOnFirstAuthorization()
        #expect(await deliverer.authorizationRequestCount == 1)
        #expect(coord.notificationAuthorizationState == .denied)
        #expect(!coord.notificationPreferences.isEnabled)
        #expect(coord.notificationPreferences.notifyOnAdminEvents)
    }

    @Test("Permission denied once, then granted in Settings, still enables admin alerts")
    @MainActor
    func deniedThenGrantedAdminAlertsEnable() async {
        let suite = "zdr.test.b23.alerts.regrant.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let deliverer = RecordingZDRNotificationDeliverer(
            initialStatus: .notDetermined,
            grantOnRequest: false
        )
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            allowLoopbackForTesting: true,
            notificationDeliverer: deliverer
        )
        await coord.refreshNotificationAuthorizationStatus()
        await coord.enableAdminAlertsOnFirstAuthorization()
        #expect(coord.notificationAuthorizationState == .denied)
        #expect(!coord.notificationPreferences.isEnabled)

        // The admin later enables notifications in iOS Settings. The next
        // foreground refresh must consume the still-pending one-time opt-in.
        await deliverer.setStatus(.authorized)
        await coord.refreshNotificationAuthorizationStatus()
        await coord.enableAdminAlertsOnFirstAuthorization()
        #expect(await deliverer.authorizationRequestCount == 1)
        #expect(coord.notificationPreferences.isEnabled)
        #expect(coord.notificationPreferences.notifyOnAdminEvents)
    }
}
