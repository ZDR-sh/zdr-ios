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
    private(set) var requiresManualUnlockRetry = false
    private(set) var pendingIncomingURL: URL?
    private(set) var pendingNotificationRoute: ZDRNotificationRoute?
    private(set) var hasBootstrapped = false
    @ObservationIgnored private var isBootstrapping = false
    #if canImport(UIKit)
    @ObservationIgnored private var activeTurnBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    #endif
    @ObservationIgnored private var activeTurnBackgroundMonitorTask: Task<Void, Never>?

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
            Task { await self.unlockApp(scenePhase: .active, userInitiated: true) }
        }
    }

    func performInitialTask(scenePhase: ScenePhase) async {
        syncPrivacyOverlay(scenePhase: scenePhase)
        if isAppLocked {
            await unlockApp(scenePhase: scenePhase, userInitiated: false)
        }
        await bootstrapIfUnlocked()
        await drainPendingIntentIfUnlocked()
        drainPendingNotificationRouteIfUnlocked()
    }

    func bootstrapIfUnlocked() async {
        guard !isAppLocked, !hasBootstrapped, !isBootstrapping else { return }
        isBootstrapping = true
        defer { isBootstrapping = false }
        await coordinator.bootstrap()
        hasBootstrapped = true
        Task {
            await coordinator.refreshNotificationAuthorizationStatus()
            await coordinator.checkForAppUpdates()
        }
    }

    func handleNotificationRoute(_ route: ZDRNotificationRoute) {
        if isAppLocked {
            pendingNotificationRoute = route
            return
        }
        applyNotificationRoute(route)
    }

    func drainPendingNotificationRouteIfUnlocked() {
        guard !isAppLocked, let route = pendingNotificationRoute else { return }
        pendingNotificationRoute = nil
        applyNotificationRoute(route)
    }

    private func applyNotificationRoute(_ route: ZDRNotificationRoute) {
        switch route {
        case .session(let id):
            if let matching = coordinator.sessions.first(where: { $0.id == id }) {
                coordinator.openSession(matching)
            }
            coordinator.activeSheet = nil
        case .hostedAgent:
            coordinator.activeSheet = .hostedAgent
        case .approval:
            if let pending = coordinator.pendingApproval, !pending.isExpired() {
                coordinator.isApprovalMinimized = false
                coordinator.activeSheet = .approval
            } else if !coordinator.hostedAgentStore().pendingApprovals.isEmpty {
                coordinator.activeSheet = .hostedAgent
            } else if coordinator.pendingApproval != nil {
                coordinator.isApprovalMinimized = false
            }
        case .appUpdate:
            coordinator.activeSheet = .settings
        }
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
        guard !isAppLocked, hasBootstrapped else { return }
        await intentRouter.consumePendingAction(with: coordinator)
    }

    func handleScenePhaseChange(_ newPhase: ScenePhase) {
        switch newPhase {
        case .background:
            coordinator.setSceneActive(false)
            flushPendingVaultWritesWithBackgroundTask()
            beginActiveTurnCompletionBackgroundTaskIfNeeded()
            requiresManualUnlockRetry = false
            let isQAScene = Self.isQASceneActive(arguments: processArgumentsProvider())
            if coordinator.lockWithFaceID && !isQAScene {
                isAppLocked = true
                lockErrorMessage = nil
            }
            syncPrivacyOverlay(scenePhase: newPhase)
        case .inactive:
            syncPrivacyOverlay(scenePhase: newPhase)
        case .active:
            endActiveTurnCompletionBackgroundTask()
            coordinator.setSceneActive(true)
            syncPrivacyOverlay(scenePhase: newPhase)
            if isAppLocked {
                if !requiresManualUnlockRetry {
                    Task { await unlockApp(scenePhase: newPhase, userInitiated: false) }
                }
            } else {
                drainPendingNotificationRouteIfUnlocked()
                Task {
                    await coordinator.retryDeferredVaultWrites()
                    await drainPendingIntentIfUnlocked()
                    await coordinator.pollDeviceLoginNow()
                }
                Task {
                    await coordinator.refreshNotificationAuthorizationStatus()
                    await coordinator.checkForAppUpdates()
                }
            }
        @unknown default:
            syncPrivacyOverlay(scenePhase: newPhase)
        }
    }

    private func beginActiveTurnCompletionBackgroundTaskIfNeeded() {
        #if canImport(UIKit)
        let isHostedStreaming = coordinator.hostedAgentStore().isStreaming
        guard coordinator.isGenerating || isHostedStreaming else { return }

        endActiveTurnCompletionBackgroundTask()
        let taskID = UIApplication.shared.beginBackgroundTask(withName: "sh.zdr.ios.activeTurnCompletion") { [weak self] in
            self?.endActiveTurnCompletionBackgroundTask()
        }
        guard taskID != .invalid else { return }
        activeTurnBackgroundTaskID = taskID

        activeTurnBackgroundMonitorTask = Task { @MainActor [weak self] in
            let maxWaitChecks = 56 // Bounded to ~28s well inside iOS background execution window.
            for _ in 0..<maxWaitChecks {
                guard !Task.isCancelled, let self else { return }
                let stillGenerating = self.coordinator.isGenerating || self.coordinator.hostedAgentStore().isStreaming
                if !stillGenerating {
                    await self.coordinator.flushPendingVaultWrites()
                    self.endActiveTurnCompletionBackgroundTask()
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
            guard let self else { return }
            await self.coordinator.flushPendingVaultWrites()
            self.endActiveTurnCompletionBackgroundTask()
        }
        #endif
    }

    private func endActiveTurnCompletionBackgroundTask() {
        activeTurnBackgroundMonitorTask?.cancel()
        activeTurnBackgroundMonitorTask = nil
        #if canImport(UIKit)
        if activeTurnBackgroundTaskID != .invalid {
            let expiring = activeTurnBackgroundTaskID
            activeTurnBackgroundTaskID = .invalid
            UIApplication.shared.endBackgroundTask(expiring)
        }
        #endif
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

    func unlockApp(scenePhase: ScenePhase = .active, userInitiated: Bool = false) async {
        guard isAppLocked, !isUnlockInProgress else { return }
        if userInitiated {
            requiresManualUnlockRetry = false
        } else if requiresManualUnlockRetry {
            return
        }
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
                requiresManualUnlockRetry = false
                isAppLocked = false
                syncPrivacyOverlay(scenePhase: scenePhase)
                await bootstrapIfUnlocked()
                await coordinator.retryDeferredVaultWrites()
                await coordinator.pollDeviceLoginNow()
                Task {
                    await coordinator.refreshNotificationAuthorizationStatus()
                    await coordinator.checkForAppUpdates()
                }
                if let deferredURL = pendingIncomingURL {
                    pendingIncomingURL = nil
                    handleIncomingURL(deferredURL)
                }
                await drainPendingIntentIfUnlocked()
                drainPendingNotificationRouteIfUnlocked()
            } else {
                requiresManualUnlockRetry = true
                syncPrivacyOverlay(scenePhase: scenePhase)
            }
        } catch {
            requiresManualUnlockRetry = true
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
                    .opacity(sessionController.isAppLocked || sessionController.coordinator.isAppUpdateRequired ? 0 : 1)
                    .allowsHitTesting(!sessionController.isAppLocked && !sessionController.coordinator.isAppUpdateRequired)
                    .accessibilityHidden(sessionController.isAppLocked || sessionController.coordinator.isAppUpdateRequired)

                if sessionController.coordinator.isAppUpdateRequired {
                    AppUpdateRequiredView(coordinator: sessionController.coordinator)
                        .opacity(sessionController.isAppLocked ? 0 : 1)
                        .allowsHitTesting(!sessionController.isAppLocked)
                        .accessibilityHidden(sessionController.isAppLocked)
                        .transition(.opacity)
                }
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
                NotificationCenter.default.publisher(for: HostedAgentNotificationRouter.routeNotification)
            ) { notification in
                if let route = notification.userInfo?[HostedAgentNotificationRouter.routeKey] as? ZDRNotificationRoute {
                    sessionController.handleNotificationRoute(route)
                }
            }
            .onReceive(
                NotificationCenter.default.publisher(for: HostedAgentNotificationAction.openAgentNotification)
            ) { _ in
                sessionController.handleNotificationRoute(.hostedAgent)
            }
        }
    }
}
