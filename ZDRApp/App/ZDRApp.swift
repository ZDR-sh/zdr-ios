import Observation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

/// Encapsulates top-level app lock, scene phase, incoming URL, and AppIntents routing
/// so both `ZDRApp` and `ZDRAppTests` share identical, deterministic lifecycle behavior.
@MainActor
@Observable
final class ZDRAppSessionController {
    let coordinator: HarnessCoordinator
    let intentRouter: ZDRIntentRouter
    private let appLockGate: any BiometricAuthenticating
    private let overlayPresenter: @MainActor (PrivacyOverlayMode, @escaping @MainActor () -> Void) -> Void
    private let processArgumentsProvider: () -> [String]

    var isAppLocked: Bool
    var lockErrorMessage: String?
    private(set) var isUnlockInProgress = false
    private(set) var pendingIncomingURL: URL?
    private(set) var hasBootstrapped = false

    init(
        coordinator: HarnessCoordinator,
        intentRouter: ZDRIntentRouter = .shared,
        appLockGate: any BiometricAuthenticating = BiometricApprovalGate(),
        overlayPresenter: @escaping @MainActor (PrivacyOverlayMode, @escaping @MainActor () -> Void) -> Void = { mode, onUnlock in
            PrivacyOverlayWindowController.shared.update(mode: mode, onUnlock: onUnlock)
        },
        processArgumentsProvider: @escaping () -> [String] = { ProcessInfo.processInfo.arguments }
    ) {
        self.coordinator = coordinator
        self.intentRouter = intentRouter
        self.appLockGate = appLockGate
        self.overlayPresenter = overlayPresenter
        self.processArgumentsProvider = processArgumentsProvider

        let isQAScene = Self.isQASceneActive(arguments: processArgumentsProvider())
        self.isAppLocked = coordinator.lockWithFaceID && !isQAScene
        intentRouter.attachedCoordinator = coordinator
        coordinator.onVaultBurned = {
            ZDRIntentRouter.wipeVolatileCaches()
        }
    }

    static func isQASceneActive(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        #if DEBUG
        return ZDRQAScene.fromArguments(arguments) != nil
        #else
        return false
        #endif
    }

    var resolvedColorScheme: ColorScheme? {
        #if DEBUG
        let args = processArgumentsProvider()
        if let idx = args.firstIndex(of: "--appearance"), args.indices.contains(idx + 1) {
            switch args[idx + 1].lowercased() {
            case "light": return .light
            case "dark": return .dark
            default: return nil
            }
        }
        if Self.isQASceneActive(arguments: args) {
            return nil
        }
        #endif
        switch coordinator.appearance {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    func overlayMode(for scenePhase: ScenePhase) -> PrivacyOverlayMode {
        if scenePhase != .active {
            return .privacyVeil
        }
        if isAppLocked {
            return .locked(errorMessage: lockErrorMessage)
        }
        return .hidden
    }

    func syncPrivacyOverlay(scenePhase: ScenePhase) {
        overlayPresenter(overlayMode(for: scenePhase)) { [weak self] in
            guard let self else { return }
            Task { await self.unlockApp(scenePhase: .active) }
        }
    }

    func performInitialTask(scenePhase: ScenePhase) async {
        syncPrivacyOverlay(scenePhase: scenePhase)
        if isAppLocked {
            await unlockApp(scenePhase: scenePhase)
        }
        await bootstrapIfUnlocked()
        await drainPendingIntentIfUnlocked()
    }

    func bootstrapIfUnlocked() async {
        guard !isAppLocked, !hasBootstrapped else { return }
        hasBootstrapped = true
        await coordinator.bootstrap()
    }

    func handleIncomingURL(_ url: URL) {
        guard url.scheme?.lowercased() == "zdr",
              url.host()?.lowercased() == "pair",
              url.absoluteString.utf8.count <= 512 else {
            return
        }
        // Defer pairing links while Face ID locked so locked sessions cannot present sheets.
        if isAppLocked {
            pendingIncomingURL = url
            return
        }
        // Always route through the explicit verification sheet; never auto-pair silently.
        coordinator.activeSheet = .pairing
        Task {
            await coordinator.submitPairingURI(url.absoluteString)
        }
    }

    func drainPendingIntentIfUnlocked() async {
        guard !isAppLocked else { return }
        await intentRouter.consumePendingAction(with: coordinator)
    }

    func handleScenePhaseChange(_ newPhase: ScenePhase) {
        switch newPhase {
        case .background:
            coordinator.setSceneActive(false)
            flushPendingVaultWritesWithBackgroundTask()
            let isQAScene = Self.isQASceneActive(arguments: processArgumentsProvider())
            if coordinator.lockWithFaceID && !isQAScene {
                isAppLocked = true
                lockErrorMessage = nil
            }
            syncPrivacyOverlay(scenePhase: newPhase)
        case .inactive:
            syncPrivacyOverlay(scenePhase: newPhase)
        case .active:
            coordinator.setSceneActive(true)
            syncPrivacyOverlay(scenePhase: newPhase)
            if isAppLocked {
                Task { await unlockApp(scenePhase: newPhase) }
            } else {
                Task {
                    await coordinator.pollDeviceLoginNow()
                    await drainPendingIntentIfUnlocked()
                }
            }
        @unknown default:
            syncPrivacyOverlay(scenePhase: newPhase)
        }
    }

    private func flushPendingVaultWritesWithBackgroundTask() {
        let coord = coordinator
        #if canImport(UIKit)
        var taskID: UIBackgroundTaskIdentifier = .invalid
        taskID = UIApplication.shared.beginBackgroundTask(withName: "sh.zdr.ios.flushVault") {
            if taskID != .invalid {
                let expiring = taskID
                taskID = .invalid
                UIApplication.shared.endBackgroundTask(expiring)
            }
        }
        Task { @MainActor in
            await coord.flushPendingVaultWrites()
            if taskID != .invalid {
                let completed = taskID
                taskID = .invalid
                UIApplication.shared.endBackgroundTask(completed)
            }
        }
        #else
        Task { @MainActor in
            await coord.flushPendingVaultWrites()
        }
        #endif
    }

    func unlockApp(scenePhase: ScenePhase = .active) async {
        guard isAppLocked, !isUnlockInProgress else { return }
        isUnlockInProgress = true
        let hadPriorError = lockErrorMessage != nil
        lockErrorMessage = nil
        if hadPriorError {
            syncPrivacyOverlay(scenePhase: scenePhase)
        }
        defer { isUnlockInProgress = false }

        do {
            let unlocked = try await appLockGate.confirmHighRiskApproval(reason: "Unlock ZDR.sh")
            if unlocked {
                isAppLocked = false
                syncPrivacyOverlay(scenePhase: scenePhase)
                await bootstrapIfUnlocked()
                await coordinator.pollDeviceLoginNow()
                if let deferredURL = pendingIncomingURL {
                    pendingIncomingURL = nil
                    handleIncomingURL(deferredURL)
                }
                await drainPendingIntentIfUnlocked()
            } else {
                syncPrivacyOverlay(scenePhase: scenePhase)
            }
        } catch {
            lockErrorMessage = error.localizedDescription
            syncPrivacyOverlay(scenePhase: scenePhase)
        }
    }
}

@main
struct ZDRApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @UIApplicationDelegateAdaptor(ZDRAppNotificationDelegate.self) private var appDelegate
    @State private var sessionController: ZDRAppSessionController

    init() {
        URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0)
        #if targetEnvironment(simulator)
        let allowLoopback = true
        #else
        let allowLoopback = false
        #endif
        #if DEBUG
        // A development deployment is served on loopback (the app host is the
        // Vite origin, the API host its sibling), and the build has no other way
        // to name it: the origins are constants so a production build cannot be
        // pointed elsewhere by accident. The two environment variables set the
        // same pair the release build hard-codes, and only a simulator or a
        // debug build reads them.
        let environment = ProcessInfo.processInfo.environment
        let appOrigin = environment["ZDR_APP_ORIGIN"].flatMap(URL.init(string:))
        let apiOrigin = environment["ZDR_API_ORIGIN"].flatMap(URL.init(string:))
        let cloud: ZDRCloudTransport?
        if appOrigin != nil || apiOrigin != nil {
            cloud = try? ZDRCloudTransport(
                appOrigin: appOrigin ?? ZDRCloudTransport.defaultAppOrigin,
                apiOrigin: apiOrigin ?? ZDRCloudTransport.defaultAPIOrigin,
                allowLoopbackForTesting: true
            )
        } else {
            cloud = nil
        }
        let coord = HarnessCoordinator(cloudTransport: cloud, allowLoopbackForTesting: allowLoopback)
        #else
        let coord = HarnessCoordinator(allowLoopbackForTesting: allowLoopback)
        #endif
        let controller = ZDRAppSessionController(coordinator: coord)
        HostedAgentNotificationRouter.shared.isAppLockedProvider = { [weak controller] in
            controller?.isAppLocked ?? true
        }
        _sessionController = State(initialValue: controller)
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                ZDRColor.privacyObsidian
                    .ignoresSafeArea()
                RootAgentView(coordinator: sessionController.coordinator)
                    .opacity(sessionController.isAppLocked ? 0 : 1)
                    .allowsHitTesting(!sessionController.isAppLocked)
            }
            .environment(\.zdrHapticsEnabled, sessionController.coordinator.hapticsEnabled)
            .preferredColorScheme(sessionController.resolvedColorScheme)
            .task {
                await sessionController.performInitialTask(scenePhase: scenePhase)
            }
            .onOpenURL { url in
                sessionController.handleIncomingURL(url)
            }
            .onChange(of: scenePhase) { _, newPhase in
                sessionController.handleScenePhaseChange(newPhase)
            }
            .onChange(of: sessionController.isAppLocked) { _, _ in
                sessionController.syncPrivacyOverlay(scenePhase: scenePhase)
            }
            .onChange(of: sessionController.lockErrorMessage) { _, _ in
                sessionController.syncPrivacyOverlay(scenePhase: scenePhase)
            }
            .onChange(of: sessionController.intentRouter.pendingAction) { _, _ in
                Task { await sessionController.drainPendingIntentIfUnlocked() }
            }
            .onReceive(
                NotificationCenter.default.publisher(for: HostedAgentNotificationAction.openAgentNotification)
            ) { _ in
                guard !sessionController.isAppLocked else { return }
                sessionController.coordinator.activeSheet = .hostedAgent
            }
        }
    }
}
