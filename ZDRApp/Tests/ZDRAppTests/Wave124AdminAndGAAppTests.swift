import SwiftUI
import Testing
import UIKit
@testable import ZDRApp
import ZDRCrypto
import ZDRProtocol

@MainActor
private final class RecordingAdminRefreshScheduler: AdminBackgroundRefreshScheduling {
    var scheduleCount = 0
    var cancelCount = 0
    func scheduleNextRefresh() { scheduleCount += 1 }
    func cancelRefresh() { cancelCount += 1 }
}

@MainActor
private func hostView<V: View>(_ view: V, scheme: ColorScheme = .dark, height: CGFloat = 2400) {
    let vc = UIHostingController(rootView: view.environment(\.colorScheme, scheme))
    vc.view.frame = CGRect(x: 0, y: 0, width: 390, height: height)
    let window = UIWindow(frame: vc.view.frame)
    window.rootViewController = vc
    window.makeKeyAndVisible()
    vc.view.setNeedsLayout()
    vc.view.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    window.isHidden = true
}

@Suite("Wave 124 Admin UI, AccountHub GA & Lifecycle")
struct Wave124AdminAndGAAppTests {

    @Test @MainActor func adminConsoleRendersAllStatesAndTabs() {
        let suite = "zdr.test.adminui.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let coord = HarnessCoordinator(keychain: InMemoryKeychainStorage(), userDefaults: defaults, allowLoopbackForTesting: true)
        let signedOutStore = coord.adminStore()
        signedOutStore.errorMessage = "Invalid credentials."
        hostView(AdminConsoleSheetView(store: signedOutStore), scheme: .light)
        hostView(AdminConsoleView(store: signedOutStore), scheme: .dark)

        // Authorized with rich QA fixture across all 4 tabs
        coord.applyQAScene(.admin)
        let previewStore = coord.adminStore()
        previewStore.errorMessage = "Temporary warning"
        previewStore.pricingStatusMessage = "Saved 16.0 pt premium."
        for tab in AdminConsoleView.SectionTab.allCases {
            hostView(AdminConsoleView(store: previewStore, initialTab: tab), scheme: .dark)
        }
        hostView(AdminConsoleSheetView(store: previewStore), scheme: .light)

        // Empty states & nil pulse
        let emptyStore = AdminStore.preview(pulse: nil, overview: nil, economics: nil, events: [], customers: [])
        for tab in AdminConsoleView.SectionTab.allCases {
            hostView(AdminConsoleView(store: emptyStore, initialTab: tab), scheme: .light)
        }

        // Degraded + critical warning + monero error + disabled/error providers + critical event
        let degradedPulse = AdminPulseResponse(
            rails: AdminRailsStatus(depositsOpen: false, moneroOpen: false, trocadorOpen: false, anyOpen: false, moneroLastError: "daemon timeout"),
            providerBalances: [
                AdminProviderBalance(providerID: "p-off", name: "Off", enabled: false, disabledReason: "auto"),
                AdminProviderBalance(providerID: "p-err", name: "Err", enabled: true, status: "error", error: "503"),
                AdminProviderBalance(providerID: "p-raw", name: "Raw", enabled: true, currency: "", status: "ok")
            ],
            warnings: [AdminWarning(id: "w", severity: "critical", code: "all_deposits_closed", title: "All closed", detail: "Check rails")],
            degraded: ["providers"]
        )
        let degradedStore = AdminStore.preview(
            pulse: degradedPulse,
            events: [
                AdminEvent(id: 1, kind: .paymentDisputed, severity: "critical", title: "Dispute", detail: "Card", amountEur: 50, rail: "card", planCode: "pro", accountName: "A", createdAt: "2026-12-16T19:00:00Z"),
                AdminEvent(id: 2, kind: .providerWarning, severity: "warning", title: "Warn", detail: "")
            ]
        )
        hostView(AdminConsoleView(store: degradedStore, initialTab: .pulse), scheme: .dark)
        hostView(AdminConsoleView(store: degradedStore, initialTab: .events), scheme: .dark)

        // Settings with authorized admin vs unauthorized + AccountHub GA
        let settings = SettingsSheetView(coordinator: coord)
        hostView(settings, scheme: .dark)
        hostView(settings.authModalSheetView(for: .adminSignIn), scheme: .dark, height: 844)
        coord.applyQAScene(.accountHub)
        hostView(AccountHubSheetView(coordinator: coord), scheme: .dark)
        hostView(SettingsSheetView(coordinator: coord), scheme: .light)

        // Step-up sheet & MFA variants & action helpers
        for mode in AdminConsoleView.StepUpMode.allCases {
            #expect(!mode.label.isEmpty && !mode.id.isEmpty)
            let v = AdminConsoleView(store: previewStore, initialStepUpMode: mode, initialStepUpSecret: "123456")
            hostView(v.stepUpSheet, scheme: .dark, height: 600)
            v.performStepUpConfirm()
            v.performStepUpCancel()
        }
        let actionView = AdminConsoleView(
            store: previewStore,
            initialEmail: "ops@zdr.sh",
            initialPassword: "pw",
            initialMFACode: "123456",
            initialUseRecoveryCode: false,
            initialPremiumInput: "-5"
        )
        actionView.performSavePolicy()
        #expect(previewStore.errorMessage != nil)
        let validPolicyView = AdminConsoleView(store: previewStore, initialUseRecoveryCode: true, initialPremiumInput: "16.5")
        validPolicyView.performSavePolicy()
        validPolicyView.performRefresh()
        validPolicyView.performRequestSignOut()
        validPolicyView.performConfirmApplyPricing()
        validPolicyView.performLoadMoreCustomers()
        validPolicyView.performSubmitMFA()
        validPolicyView.performSignIn()
        validPolicyView.wipeTransientSecrets()
        validPolicyView.performConfirmSignOut()
        for st in [AdminSocketState.connected, .connecting, .reconnecting, .disconnected, .revoked] {
            _ = AdminConsoleView.socketDotColor(for: st)
        }
        #expect(RootCanvasUIState.modalSheet(from: .admin) == .admin)
        SystemAdminBackgroundRefreshScheduler.shared.scheduleNextRefresh()
        SystemAdminBackgroundRefreshScheduler.shared.cancelRefresh()
        ZDRAppNotificationDelegate.registerAdminBackgroundRefreshIfNeeded()
    }

    @Test @MainActor func sessionControllerRoutesAdminNotificationAndSchedulesRefresh() async {
        let suite = "zdr.test.adminlc.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let coord = HarnessCoordinator(keychain: InMemoryKeychainStorage(), userDefaults: defaults, allowLoopbackForTesting: true)
        let scheduler = RecordingAdminRefreshScheduler()
        let controller = ZDRAppSessionController(
            coordinator: coord,
            overlayPresenter: { _, _ in },
            processArgumentsProvider: { ["app", "--qa-scene", "canvas-empty"] },
            adminRefreshScheduler: scheduler
        )
        // Notification routes are held until cold-launch bootstrap completes.
        await controller.bootstrapIfUnlocked()

        // Unauthorized: .admin route stays nil and background cancels refresh
        controller.handleNotificationRoute(.admin)
        #expect(coord.activeSheet == nil)
        controller.handleScenePhaseChange(.background)
        #expect(scheduler.cancelCount >= 1)
        #expect(scheduler.scheduleCount == 0)

        // Authorization callback schedules/cancels
        coord.onAdminAuthorizationChanged?(true)
        #expect(scheduler.scheduleCount == 1)
        coord.onAdminAuthorizationChanged?(false)
        let cancelsAfterOff = scheduler.cancelCount
        #expect(cancelsAfterOff >= 2)

        // Authorized: .admin route opens .admin sheet and background schedules refresh
        coord.applyQAScene(.admin)
        coord.activeSheet = nil
        controller.handleNotificationRoute(.admin)
        #expect(coord.activeSheet == .admin)
        let schedBeforeBg = scheduler.scheduleCount
        controller.handleScenePhaseChange(.background)
        #expect(scheduler.scheduleCount == schedBeforeBg + 1)

        // Burn cancels refresh
        await coord.burnAllSessions()
        #expect(scheduler.cancelCount > cancelsAfterOff)

        // Background refresh delegate helper
        let prevHandler = ZDRAppNotificationDelegate.adminBackgroundRefreshHandler
        ZDRAppNotificationDelegate.adminBackgroundRefreshHandler = { true }
        #expect(await ZDRAppNotificationDelegate.runAdminBackgroundRefresh() == true)
        ZDRAppNotificationDelegate.adminBackgroundRefreshHandler = nil
        #expect(await ZDRAppNotificationDelegate.runAdminBackgroundRefresh() == false)
        ZDRAppNotificationDelegate.adminBackgroundRefreshHandler = prevHandler
    }
}
