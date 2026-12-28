import BackgroundTasks
import LocalAuthentication
import Observation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

@MainActor
protocol AdminBackgroundRefreshScheduling: AnyObject {
    func scheduleNextRefresh()
    func cancelRefresh()
}

@MainActor
final class SystemAdminBackgroundRefreshScheduler: AdminBackgroundRefreshScheduling {
    static let shared = SystemAdminBackgroundRefreshScheduler()

    func scheduleNextRefresh() {
        guard Bundle.main.bundleURL.pathExtension == "app",
              !ZDRAppSessionController.isUnitTestingHost() else { return }
        let request = BGAppRefreshTaskRequest(identifier: AdminSessionStore.backgroundRefreshTaskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    func cancelRefresh() {
        guard Bundle.main.bundleURL.pathExtension == "app",
              !ZDRAppSessionController.isUnitTestingHost() else { return }
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: AdminSessionStore.backgroundRefreshTaskIdentifier)
    }
}

/// Encapsulates top-level app lock, scene phase, incoming URL, and AppIntents routing
/// so both `ZDRApp` and `ZDRAppTests` share identical, deterministic lifecycle behavior.
@MainActor
@Observable
final class ZDRAppSessionController {
    let coordinator: HarnessCoordinator
    let intentRouter: ZDRIntentRouter
    let liveActivityController: ZDRLiveActivityController
    let crashSentinel: ZDRCrashSentinelStore
    let metricKitBridge: ZDRMetricKitCrashBridge
    private let isCrashSentinelEnabled: Bool
    private let appLockGate: any BiometricAuthenticating
    private let overlayPresenter: @MainActor (PrivacyOverlayMode, @escaping @MainActor () -> Void) -> Void
    private let processArgumentsProvider: () -> [String]
    private let adminRefreshScheduler: any AdminBackgroundRefreshScheduling

    var isAppLocked: Bool
    var lockErrorMessage: String?
    private(set) var isUnlockInProgress = false
    private(set) var requiresManualUnlockRetry = false
    private(set) var pendingIncomingURL: URL?
    private(set) var pendingNotificationRoute: ZDRNotificationRoute?
    private(set) var hasBootstrapped = false
    @ObservationIgnored private var isBootstrapping = false
    @ObservationIgnored private var hasEvaluatedCrashSentinel = false
    #if canImport(UIKit)
    @ObservationIgnored private var activeTurnBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private let beginBackgroundTaskHandler: (String, @escaping @MainActor @Sendable () -> Void) -> UIBackgroundTaskIdentifier
    @ObservationIgnored private let endBackgroundTaskHandler: (UIBackgroundTaskIdentifier) -> Void
    #endif
    @ObservationIgnored private var activeTurnBackgroundMonitorTask: Task<Void, Never>?
    @ObservationIgnored private var activeTurnBackgroundGeneration: UInt64 = 0
    @ObservationIgnored private var liveActivityTransitionTask: Task<Void, Never>?
    @ObservationIgnored private var liveActivityObservationTask: Task<Void, Never>?
    @ObservationIgnored private var liveActivityObservationGeneration: UInt64 = 0
    @ObservationIgnored private var liveActivityObservationContinuation: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var liveActivityObservationPendingSignal = false
    @ObservationIgnored private var currentScenePhase: ScenePhase = .active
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
        crashSentinel: ZDRCrashSentinelStore? = nil,
        metricKitBridge: ZDRMetricKitCrashBridge? = nil,
        backgroundMonitorInterval: Duration = .milliseconds(500),
        beginBackgroundTaskHandler: ((String, @escaping @MainActor @Sendable () -> Void) -> UIBackgroundTaskIdentifier)? = nil,
        endBackgroundTaskHandler: ((UIBackgroundTaskIdentifier) -> Void)? = nil,
        adminRefreshScheduler: any AdminBackgroundRefreshScheduling = SystemAdminBackgroundRefreshScheduler.shared
    ) {
        self.coordinator = coordinator
        self.intentRouter = intentRouter
        self.liveActivityController = liveActivityController
        let args = processArgumentsProvider()
        let isQAScene = Self.isQASceneActive(arguments: args)
        let isUnitHost = Self.isUnitTestingHost(arguments: args)
        self.crashSentinel = crashSentinel ?? ZDRCrashSentinelStore()
        self.isCrashSentinelEnabled = (crashSentinel != nil) || (!isQAScene && !isUnitHost)
        self.metricKitBridge = metricKitBridge ?? ZDRMetricKitCrashBridge(reporter: coordinator.telemetryReporter)
        self.appLockGate = appLockGate
        self.overlayPresenter = overlayPresenter
        self.processArgumentsProvider = processArgumentsProvider
        self.backgroundMonitorInterval = backgroundMonitorInterval
        self.adminRefreshScheduler = adminRefreshScheduler
        #if canImport(UIKit)
        self.beginBackgroundTaskHandler = beginBackgroundTaskHandler ?? { name, handler in
            UIApplication.shared.beginBackgroundTask(withName: name, expirationHandler: handler)
        }
        self.endBackgroundTaskHandler = endBackgroundTaskHandler ?? { id in
            UIApplication.shared.endBackgroundTask(id)
        }
        #endif

        self.isAppLocked = coordinator.lockWithFaceID && !isQAScene
        liveActivityController.isEnabled = coordinator.liveActivitiesEnabled
        liveActivityController.onStartFailed = { [weak coordinator] reason in
            Task { @MainActor in
                coordinator?.recordTelemetryError(
                    category: .runtime,
                    errorCode: "runtime.live_activity_start_failed",
                    summary: reason
                )
            }
        }
        intentRouter.attachedCoordinator = coordinator
        coordinator.onAdminAuthorizationChanged = { [weak self] authorized in
            if authorized {
                self?.adminRefreshScheduler.scheduleNextRefresh()
                if !Self.isUnitTestingHost() {
                    Task { @MainActor [weak self] in
                        await self?.coordinator.enableAdminAlertsOnFirstAuthorization()
                        self?.registerForAdminPushIfAuthorized()
                    }
                }
            } else {
                self?.adminRefreshScheduler.cancelRefresh()
            }
        }
        coordinator.onVaultBurned = { [weak self] in
            ZDRIntentRouter.wipeVolatileCaches()
            self?.crashSentinel.wipeForBurn()
            self?.adminRefreshScheduler.cancelRefresh()
            self?.endActiveTurnCompletionBackgroundTask()
            self?.coordinator.clearHostedAgentPendingApprovalDecisions()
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

    static func isUnitTestingHost(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> Bool {
        #if DEBUG
        return environment["XCTestConfigurationFilePath"] != nil && !isQASceneActive(arguments: arguments)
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
        currentScenePhase = scenePhase
        metricKitBridge.start()
        evaluatePreviousCrashSentinelIfNeeded()
        if scenePhase == .active {
            markCrashSentinelActive(phase: "active")
            startForegroundLiveActivityObserverIfNeeded()
        }
        syncPrivacyOverlay(scenePhase: scenePhase)
        if isAppLocked {
            await unlockApp(scenePhase: scenePhase, userInitiated: false)
        }
        await bootstrapIfUnlocked()
        await drainPendingIntentIfUnlocked()
        drainPendingNotificationRouteIfUnlocked()
        await replayPendingApprovalDecisionsIfUnlocked()
    }

    func handleApplicationWillTerminate() {
        crashSentinel.markCleanExit()
    }

    private func evaluatePreviousCrashSentinelIfNeeded() {
        guard isCrashSentinelEnabled, !hasEvaluatedCrashSentinel else { return }
        hasEvaluatedCrashSentinel = true
        guard let previous = crashSentinel.consumePreviousUncleanMarker() else { return }
        coordinator.recordTelemetryError(
            category: .crash,
            errorCode: "crash.unclean_termination",
            summary: "Previous session ended unexpectedly",
            context: [
                "prev_version": .string(previous.version),
                "prev_channel": .string(previous.channel),
                "last_phase": .string(previous.lastPhase)
            ]
        )
    }

    private func markCrashSentinelActive(phase: String) {
        guard isCrashSentinelEnabled else { return }
        crashSentinel.markActive(
            version: ZDRTelemetryErrorEvent.currentAppVersion(),
            channel: ZDRTelemetryChannel.detectCurrent().rawValue,
            phase: phase
        )
    }

    func bootstrapIfUnlocked() async {
        guard !isAppLocked, !hasBootstrapped, !isBootstrapping else { return }
        isBootstrapping = true
        defer { isBootstrapping = false }
        await coordinator.bootstrap()
        hasBootstrapped = true
        Task {
            await coordinator.refreshNotificationAuthorizationStatus()
            await enableAdminAlertsIfAuthorizedAndNeeded()
            registerForAdminPushIfAuthorized()
            await coordinator.checkForAppUpdates()
        }
    }

    /// Reconciles the one-time admin alert opt-in after a foreground refresh.
    /// If the system prompt was denied and the admin later enables notifications
    /// in iOS Settings, this turns the in-app admin preference on without
    /// overriding a choice made after the marker was consumed.
    func enableAdminAlertsIfAuthorizedAndNeeded() async {
        guard coordinator.isAdminAuthorized else { return }
        await coordinator.enableAdminAlertsOnFirstAuthorization()
    }

    /// Pure registration-eligibility rule so the default path can be tested
    /// without UIKit. The legacy admin console is optional: a normal signed-in
    /// owner/admin account with notification permission and the admin-alerts
    /// preference enabled also registers its APNs token. Non-admin accounts
    /// reach the backend, get 403, and are ignored.
    nonisolated static func shouldRegisterForAdminPush(
        isUnitTestingHost: Bool,
        isQASceneActive: Bool,
        isAdminAuthorized: Bool,
        wantsAccountAdminAlerts: Bool,
        canDeliverLocally: Bool
    ) -> Bool {
        guard !isUnitTestingHost, !isQASceneActive else { return false }
        return (isAdminAuthorized || wantsAccountAdminAlerts) && canDeliverLocally
    }

    /// Registers with APNs once an admin session, or a signed-in account with
    /// the admin-alerts preference and notification permission, is available.
    /// The delegate uploads the token to both the legacy admin transport (when
    /// a legacy admin session exists) and the account-session `/v1` endpoint.
    func registerForAdminPushIfAuthorized() {
        #if canImport(UIKit)
        guard Self.shouldRegisterForAdminPush(
            isUnitTestingHost: Self.isUnitTestingHost(),
            isQASceneActive: Self.isQASceneActive(arguments: processArgumentsProvider()),
            isAdminAuthorized: coordinator.isAdminAuthorized,
            wantsAccountAdminAlerts: coordinator.wantsAccountAdminPushAlerts,
            canDeliverLocally: coordinator.notificationAuthorizationState.canDeliverLocally
        ) else { return }
        UIApplication.shared.registerForRemoteNotifications()
        #endif
    }

    /// Re-checks notification permission and registers for APNs when the
    /// signed-in account becomes eligible (sign-in or preference change).
    func refreshAdminPushRegistrationIfNeeded() async {
        await coordinator.refreshNotificationAuthorizationStatus()
        registerForAdminPushIfAuthorized()
    }

    func registerAdminPushDevice(token: String) async {
        guard coordinator.isAdminAuthorized || coordinator.isCloudSignedIn else { return }
        #if DEBUG
        let environment = "sandbox"
        #else
        let environment = "production"
        #endif
        #if canImport(UIKit)
        let deviceName = UIDevice.current.name
        #else
        let deviceName: String? = nil
        #endif
        if coordinator.isAdminAuthorized {
            _ = await coordinator.registerAdminPushDevice(
                token: token,
                environment: environment,
                deviceName: deviceName
            )
        }
        if coordinator.isCloudSignedIn {
            // Account-session path. Non-admin accounts get 403 and are ignored.
            _ = await coordinator.registerAccountAdminPushDevice(
                token: token,
                environment: environment,
                deviceName: deviceName
            )
        }
    }

    func handleNotificationRoute(_ route: ZDRNotificationRoute) {
        if isAppLocked || !hasBootstrapped {
            // Hold every cold-launch route until bootstrap has restored sessions,
            // hosted approvals and admin authorization. Applying `.session` or
            // `.approval` to an empty pre-bootstrap state used to drop the route.
            pendingNotificationRoute = route
            return
        }
        applyNotificationRoute(route)
    }

    func drainPendingNotificationRouteIfUnlocked() {
        guard !isAppLocked, hasBootstrapped, let route = pendingNotificationRoute else { return }
        pendingNotificationRoute = nil
        applyNotificationRoute(route)
    }

    /// The hosted Agent surface and its notification approvals were retired.
    /// Kept as a no-op so legacy call sites stay harmless.
    func replayPendingApprovalDecisionsIfUnlocked() async {}

    private func applyNotificationRoute(_ route: ZDRNotificationRoute) {
        switch route {
        case .session(let id):
            if let matching = coordinator.sessions.first(where: { $0.id == id }) {
                coordinator.openSession(matching)
            }
            coordinator.activeSheet = nil
        case .hostedAgent:
            // The retired hosted surface ignores stale notifications and
            // deep links instead of opening anything.
            coordinator.activeSheet = nil
        case .approval:
            if let pending = coordinator.pendingApproval, !pending.isExpired() {
                coordinator.isApprovalMinimized = false
                coordinator.activeSheet = .approval
            } else if coordinator.pendingApproval != nil {
                coordinator.isApprovalMinimized = false
            }
        case .appUpdate:
            coordinator.activeSheet = .settings
        case .admin:
            if coordinator.isAdminAuthorized {
                coordinator.activeSheet = .admin
            } else if coordinator.isCloudSignedIn {
                // Admin alerts can now arrive for the signed-in account even
                // when the legacy admin console transport is not active. Open
                // the account surface instead of dropping the tap.
                coordinator.activeSheet = .accountHub
            } else {
                coordinator.activeSheet = nil
            }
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

    func handleLiveActivitiesSettingChanged(_ enabled: Bool) {
        liveActivityController.isEnabled = enabled
        guard currentScenePhase == .active else { return }
        let snapshot = coordinator.currentLiveActivityContentState(
            startedAt: liveActivityController.activeWorkStartedAt ?? Date()
        )
        enqueueLiveActivityTransition { controller in
            await controller.handleForegroundSync(activeState: snapshot)
        }
        signalForegroundLiveActivityObservation()
    }

    func handleScenePhaseChange(_ newPhase: ScenePhase) {
        currentScenePhase = newPhase
        switch newPhase {
        case .background:
            crashSentinel.markCleanExit()
            stopForegroundLiveActivityObserver()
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
            if coordinator.isAdminAuthorized {
                adminRefreshScheduler.scheduleNextRefresh()
            } else {
                adminRefreshScheduler.cancelRefresh()
            }
            requiresManualUnlockRetry = false
            let isQAScene = Self.isQASceneActive(arguments: processArgumentsProvider())
            if coordinator.lockWithFaceID && !isQAScene {
                isAppLocked = true
                lockErrorMessage = nil
            }
            syncPrivacyOverlay(scenePhase: newPhase)
        case .inactive:
            markCrashSentinelActive(phase: "inactive")
            syncPrivacyOverlay(scenePhase: newPhase)
        case .active:
            markCrashSentinelActive(phase: "active")
            endActiveTurnCompletionBackgroundTask()
            coordinator.setSceneActive(true)
            liveActivityController.isEnabled = coordinator.liveActivitiesEnabled
            let foregroundSnapshot = coordinator.currentLiveActivityContentState(
                startedAt: liveActivityController.activeWorkStartedAt ?? Date()
            )
            enqueueLiveActivityTransition { controller in
                await controller.handleEnterForeground(activeState: foregroundSnapshot)
            }
            startForegroundLiveActivityObserverIfNeeded()
            syncPrivacyOverlay(scenePhase: newPhase)
            if isAppLocked {
                if !requiresManualUnlockRetry {
                    Task { await unlockApp(scenePhase: newPhase, userInitiated: false) }
                }
            } else {
                drainPendingNotificationRouteIfUnlocked()
                Task {
                    await self.replayPendingApprovalDecisionsIfUnlocked()
                    await coordinator.retryDeferredVaultWrites()
                    await drainPendingIntentIfUnlocked()
                    await coordinator.pollDeviceLoginNow()
                }
                Task {
                    await coordinator.refreshNotificationAuthorizationStatus()
                    await self.enableAdminAlertsIfAuthorizedAndNeeded()
                    self.registerForAdminPushIfAuthorized()
                    await coordinator.checkForAppUpdates()
                }
            }
        @unknown default:
            syncPrivacyOverlay(scenePhase: newPhase)
        }
    }

    private func startForegroundLiveActivityObserverIfNeeded() {
        guard liveActivityObservationTask == nil else {
            signalForegroundLiveActivityObservation()
            return
        }
        liveActivityObservationPendingSignal = false
        liveActivityObservationGeneration &+= 1
        let observerGen = liveActivityObservationGeneration
        liveActivityObservationTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.liveActivityObservationGeneration == observerGen {
                    self.liveActivityObservationTask = nil
                }
            }
            while !Task.isCancelled {
                guard let self, self.currentScenePhase != .background else { break }
                let snapshot = withObservationTracking {
                    self.liveActivityController.isEnabled = self.coordinator.liveActivitiesEnabled
                    return self.coordinator.currentLiveActivityContentState(
                        startedAt: self.liveActivityController.activeWorkStartedAt ?? Date()
                    )
                } onChange: { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.signalForegroundLiveActivityObservation()
                    }
                }
                self.enqueueLiveActivityTransition { controller in
                    await controller.handleForegroundSync(activeState: snapshot)
                }
                await self.waitForForegroundLiveActivitySignal()
            }
        }
    }

    private func stopForegroundLiveActivityObserver() {
        liveActivityObservationGeneration &+= 1
        liveActivityObservationTask?.cancel()
        liveActivityObservationTask = nil
        liveActivityObservationPendingSignal = false
        if let continuation = liveActivityObservationContinuation {
            liveActivityObservationContinuation = nil
            continuation.resume()
        }
    }

    private func signalForegroundLiveActivityObservation() {
        if let continuation = liveActivityObservationContinuation {
            liveActivityObservationContinuation = nil
            continuation.resume()
        } else {
            liveActivityObservationPendingSignal = true
        }
    }

    private func waitForForegroundLiveActivitySignal() async {
        if liveActivityObservationPendingSignal {
            liveActivityObservationPendingSignal = false
            return
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || self.liveActivityObservationPendingSignal {
                    self.liveActivityObservationPendingSignal = false
                    continuation.resume()
                } else {
                    self.liveActivityObservationContinuation = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                if let continuation = self?.liveActivityObservationContinuation {
                    self?.liveActivityObservationContinuation = nil
                    continuation.resume()
                }
            }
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
        let taskID = beginBackgroundTaskHandler("sh.zdr.ios.activeTurnCompletion") { [weak self] in
            self?.endActiveTurnCompletionBackgroundTask(matchingGeneration: generation)
        }
        guard taskID != .invalid else { return }
        activeTurnBackgroundTaskID = taskID

        let initialTransitionTask = liveActivityTransitionTask
        let pollInterval = backgroundMonitorInterval
        activeTurnBackgroundMonitorTask = Task { @MainActor [weak self] in
            await initialTransitionTask?.value
            let maxWaitChecks = 56 // Bounded to ~28s well inside iOS background execution window.
            var lastCheckedEnabled = self?.coordinator.liveActivitiesEnabled
            var lastCheckedSnapshot = self?.liveActivityController.lastPublishedState
            for checkIndex in 0..<maxWaitChecks {
                guard !Task.isCancelled, let self, self.activeTurnBackgroundGeneration == generation else { return }
                let enabledNow = self.coordinator.liveActivitiesEnabled
                self.liveActivityController.isEnabled = enabledNow
                let nextSnapshot = self.coordinator.currentLiveActivityContentState(
                    startedAt: self.liveActivityController.activeWorkStartedAt ?? Date()
                )
                if let nextSnapshot {
                    let shouldSync = checkIndex == 0
                        || checkIndex % 4 == 0
                        || enabledNow != lastCheckedEnabled
                        || nextSnapshot != lastCheckedSnapshot
                    if shouldSync {
                        lastCheckedEnabled = enabledNow
                        lastCheckedSnapshot = nextSnapshot
                        await self.liveActivityController.handleBackgroundUpdate(
                            activeState: nextSnapshot,
                            terminalPhase: nil
                        )
                    }
                } else {
                    let terminalPhase: ZDRLiveActivityPhase = self.coordinator.hasLiveActivityFailure ? .failed : .completed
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
            endBackgroundTaskHandler(expiring)
        }
        #endif
    }

    private func flushPendingVaultWritesWithBackgroundTask() {
        let coord = coordinator
        #if canImport(UIKit)
        let endTask = endBackgroundTaskHandler
        var taskID: UIBackgroundTaskIdentifier = .invalid
        taskID = beginBackgroundTaskHandler("sh.zdr.ios.flushVault") {
            if taskID != .invalid {
                let expiring = taskID
                taskID = .invalid
                endTask(expiring)
            }
        }
        Task { @MainActor in
            await coord.flushPendingVaultWrites()
            if taskID != .invalid {
                let completed = taskID
                taskID = .invalid
                endTask(completed)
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
        // LocalAuthentication can only present its prompt while the scene is
        // active. A cold or background launch of the root view used to call
        // evaluatePolicy while the app was not interactive, which surfaced
        // LAError.notInteractive ("User interaction required.") as a failed
        // unlock. Leave the lock untouched here: the .active scene transition
        // retries automatically once the prompt can actually be shown.
        guard scenePhase == .active else { return }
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
                    await self.enableAdminAlertsIfAuthorizedAndNeeded()
                    self.registerForAdminPushIfAuthorized()
                    await coordinator.checkForAppUpdates()
                }
                if let deferredURL = pendingIncomingURL {
                    pendingIncomingURL = nil
                    handleIncomingURL(deferredURL)
                }
                await drainPendingIntentIfUnlocked()
                drainPendingNotificationRouteIfUnlocked()
                await replayPendingApprovalDecisionsIfUnlocked()
            } else {
                requiresManualUnlockRetry = true
                syncPrivacyOverlay(scenePhase: scenePhase)
            }
        } catch {
            if Self.isDeferredBiometricInteractionError(error) {
                // The system could not present the prompt (for example the
                // device was locked or another prompt was up). This is not a
                // failure: keep the lock, do not latch manual retry, and do
                // not emit failure telemetry. The next foreground attempt (or
                // a tap on the privacy overlay) presents it normally.
                requiresManualUnlockRetry = false
                lockErrorMessage = nil
            } else {
                requiresManualUnlockRetry = true
                lockErrorMessage = error.localizedDescription
                if !Self.isUserCancelledBiometricError(error) {
                    coordinator.recordTelemetryError(
                        category: .runtime,
                        errorCode: "runtime.biometric_unlock_failed",
                        summary: error.localizedDescription,
                        context: ["user_initiated": .bool(userInitiated)]
                    )
                }
            }
            syncPrivacyOverlay(scenePhase: scenePhase)
        }
    }

    /// LocalAuthentication's "User interaction required." (LAError.notInteractive,
    /// code -1004): the prompt needs UI that cannot be presented right now.
    nonisolated static func isDeferredBiometricInteractionError(_ error: Error) -> Bool {
        if let laError = error as? LAError {
            return laError.code == .notInteractive
        }
        let nsError = error as NSError
        return nsError.domain == LAError.errorDomain
            && LAError.Code(rawValue: nsError.code) == .notInteractive
    }

    nonisolated static func isUserCancelledBiometricError(_ error: Error) -> Bool {
        if let laError = error as? LAError {
            switch laError.code {
            case .userCancel, .appCancel, .systemCancel:
                return true
            default:
                return false
            }
        }
        let nsError = error as NSError
        if nsError.domain == LAError.errorDomain {
            let code = LAError.Code(rawValue: nsError.code)
            return code == .userCancel || code == .appCancel || code == .systemCancel
        }
        let message = error.localizedDescription.lowercased()
        return message.contains("cancel")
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
        if ZDRAppSessionController.isQASceneActive() {
            ZDRMotion.isAnimationsDisabledForTesting = true
            #if canImport(UIKit)
            UIView.setAnimationsEnabled(false)
            #endif
        }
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
        HostedAgentNotificationRouter.shared.routeHandler = { [weak controller] route in
            controller?.handleNotificationRoute(route)
        }
        HostedAgentApprovalDecisionInbox.shared.isDeliveryAllowedProvider = { [weak controller] in
            !(controller?.isAppLocked ?? true)
        }
        ZDRAppNotificationDelegate.adminBackgroundRefreshHandler = { [weak controller] in
            guard let controller else { return false }
            let success = await controller.coordinator.pollAdminEventsInBackground()
            // A BGTask launch can poll a valid stored admin session before foreground
            // bootstrap sets `isAdminAuthorized`; reschedule on that verified success
            // too. A transient network failure leaves the stored session intact, so
            // keep the BG refresh chain alive; only a missing/invalidated session
            // cancels it.
            if success
                || controller.coordinator.isAdminAuthorized
                || controller.coordinator.hasStoredAdminSession() {
                SystemAdminBackgroundRefreshScheduler.shared.scheduleNextRefresh()
            } else {
                SystemAdminBackgroundRefreshScheduler.shared.cancelRefresh()
            }
            return success
        }
        ZDRAppNotificationDelegate.adminPushTokenHandler = { [weak controller] token in
            await controller?.registerAdminPushDevice(token: token)
        }
        _sessionController = State(initialValue: controller)
    }

    var body: some Scene {
        WindowGroup {
            if ZDRAppSessionController.isUnitTestingHost() {
                Color.clear
            } else {
                ZDRRootWindowContent(sessionController: sessionController)
            }
        }
    }
}

/// Extracted root window content view so scene lifecycle, lock overlay, intent routing,
/// and notification routing modifiers are directly testable in unit tests.
internal struct ZDRRootWindowContent: View {
    @Environment(\.scenePhase) private var scenePhase
    let sessionController: ZDRAppSessionController

    var body: some View {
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
        .onOpenURL(perform: sessionController.handleIncomingURL)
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
            sessionController.handleLiveActivitiesSettingChanged(enabled)
        }
        .onChange(of: sessionController.coordinator.isCloudSignedIn) { _, signedIn in
            guard signedIn else { return }
            Task { await sessionController.refreshAdminPushRegistrationIfNeeded() }
        }
        .onChange(of: sessionController.coordinator.notificationPreferences) { _, preferences in
            guard preferences.isEnabled, preferences.notifyOnAdminEvents else { return }
            Task { await sessionController.refreshAdminPushRegistrationIfNeeded() }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: HostedAgentNotificationRouter.routeNotification)
        ) { notification in
            if let route = notification.userInfo?[HostedAgentNotificationRouter.routeKey] as? ZDRNotificationRoute {
                sessionController.handleNotificationRoute(route)
            }
        }
        #if canImport(UIKit)
        .onReceive(
            NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)
        ) { _ in
            sessionController.handleApplicationWillTerminate()
        }
        #endif
    }
}

@MainActor
enum ZDRURLOpening {
    static func open(
        _ url: URL,
        using openURL: OpenURLAction,
        override: ((URL) -> Void)? = nil
    ) {
        if let override {
            override(url)
        } else {
            openURL(url)
        }
    }
}

extension SafePasteboard {
    /// Zero-default-argument wrapper for direct SwiftUI `onCopy` / `onCopyCode` function references.
    @MainActor
    static func copySensitiveDefault(_ value: String) {
        copySensitive(value)
    }
}
