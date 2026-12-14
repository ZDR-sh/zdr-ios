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
    let liveActivityController: ZDRLiveActivityController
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
    @ObservationIgnored private var activeTurnBackgroundGeneration: UInt64 = 0
    @ObservationIgnored private var liveActivityTransitionTask: Task<Void, Never>?
    @ObservationIgnored private let backgroundMonitorInterval: Duration

    init(
        coordinator: HarnessCoordinator,
        intentRouter: ZDRIntentRouter = .shared,
        appLockGate: any BiometricAuthenticating = BiometricApprovalGate(),
        overlayPresenter: @escaping @MainActor (PrivacyOverlayMode, @escaping @MainActor () -> Void) -> Void = { mode, onUnlock in
            PrivacyOverlayWindowController.shared.update(mode: mode, onUnlock: onUnlock)
        },
        processArgumentsProvider: @escaping () -> [String] = { ProcessInfo.processInfo.arguments },
        liveActivityController: ZDRLiveActivityController = ZDRLiveActivityController(),
        backgroundMonitorInterval: Duration = .milliseconds(500)
    ) {
        self.coordinator = coordinator
        self.intentRouter = intentRouter
        self.liveActivityController = liveActivityController
        self.appLockGate = appLockGate
        self.overlayPresenter = overlayPresenter
        self.processArgumentsProvider = processArgumentsProvider
        self.backgroundMonitorInterval = backgroundMonitorInterval

        let isQAScene = Self.isQASceneActive(arguments: processArgumentsProvider())
        self.isAppLocked = coordinator.lockWithFaceID && !isQAScene
        liveActivityController.isEnabled = coordinator.liveActivitiesEnabled
        intentRouter.attachedCoordinator = coordinator
        coordinator.onVaultBurned = { [weak self] in
            ZDRIntentRouter.wipeVolatileCaches()
            self?.endActiveTurnCompletionBackgroundTask()
            self?.enqueueLiveActivityTransition { controller in
                await controller.endAllImmediatelyForBurn()
            }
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
        if let activityRoute = ZDRLiveActivityRoute.parse(url: url) {
            let notificationRoute: ZDRNotificationRoute
            switch activityRoute {
            case .session:
                notificationRoute = .session(id: coordinator.activeSessionID)
            case .hostedAgent:
                notificationRoute = .hostedAgent
            case .approval:
                notificationRoute = .approval
            }
            handleNotificationRoute(notificationRoute)
            return
        }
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
            liveActivityController.isEnabled = coordinator.liveActivitiesEnabled
            let snapshot = coordinator.currentLiveActivityContentState(
                startedAt: liveActivityController.activeWorkStartedAt ?? Date()
            )
            enqueueLiveActivityTransition { controller in
                await controller.handleEnterBackground(activeState: snapshot)
            }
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
            liveActivityController.isEnabled = coordinator.liveActivitiesEnabled
            enqueueLiveActivityTransition { controller in
                await controller.handleEnterForeground()
            }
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

    private func enqueueLiveActivityTransition(
        _ work: @escaping @MainActor (ZDRLiveActivityController) async -> Void
    ) {
        let previous = liveActivityTransitionTask
        let controller = liveActivityController
        liveActivityTransitionTask = Task { @MainActor in
            await previous?.value
            await work(controller)
        }
    }

    private func beginActiveTurnCompletionBackgroundTaskIfNeeded() {
        #if canImport(UIKit)
        guard coordinator.currentLiveActivityContentState() != nil else { return }

        endActiveTurnCompletionBackgroundTask()
        activeTurnBackgroundGeneration &+= 1
        let generation = activeTurnBackgroundGeneration
        let taskID = UIApplication.shared.beginBackgroundTask(withName: "sh.zdr.ios.activeTurnCompletion") { [weak self] in
            self?.endActiveTurnCompletionBackgroundTask(matchingGeneration: generation)
        }
        guard taskID != .invalid else { return }
        activeTurnBackgroundTaskID = taskID

        let initialTransitionTask = liveActivityTransitionTask
        let pollInterval = backgroundMonitorInterval
        activeTurnBackgroundMonitorTask = Task { @MainActor [weak self] in
            await initialTransitionTask?.value
            let maxWaitChecks = 56 // Bounded to ~28s well inside iOS background execution window.
            for _ in 0..<maxWaitChecks {
                guard !Task.isCancelled, let self, self.activeTurnBackgroundGeneration == generation else { return }
                self.liveActivityController.isEnabled = self.coordinator.liveActivitiesEnabled
                let nextSnapshot = self.coordinator.currentLiveActivityContentState(
                    startedAt: self.liveActivityController.activeWorkStartedAt ?? Date()
                )
                if let nextSnapshot {
                    await self.liveActivityController.handleBackgroundUpdate(
                        activeState: nextSnapshot,
                        terminalPhase: nil
                    )
                } else {
                    let terminalPhase: ZDRLiveActivityPhase = self.coordinator.bannerError != nil ? .failed : .completed
                    await self.liveActivityController.handleBackgroundUpdate(
                        activeState: nil,
                        terminalPhase: terminalPhase
                    )
                    await self.coordinator.flushPendingVaultWrites()
                    self.endActiveTurnCompletionBackgroundTask(matchingGeneration: generation)
                    return
                }
                try? await Task.sleep(for: pollInterval)
            }
            guard !Task.isCancelled, let self, self.activeTurnBackgroundGeneration == generation else { return }
            await self.coordinator.flushPendingVaultWrites()
            self.endActiveTurnCompletionBackgroundTask(matchingGeneration: generation)
        }
        #endif
    }

    private func endActiveTurnCompletionBackgroundTask(matchingGeneration: UInt64? = nil) {
        if let matchingGeneration, activeTurnBackgroundGeneration != matchingGeneration {
            return
        }
        activeTurnBackgroundGeneration &+= 1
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
            .onChange(of: sessionController.coordinator.liveActivitiesEnabled) { _, enabled in
                sessionController.liveActivityController.isEnabled = enabled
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
