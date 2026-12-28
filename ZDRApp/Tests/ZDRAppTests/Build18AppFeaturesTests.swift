import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import ZDRApp
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

// MARK: - Build 18 App Test Doubles

private final class Build18AppClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ initial: Date) {
        self.current = initial
    }

    func now() -> Date {
        lock.withLock { current }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock {
            current = current.addingTimeInterval(seconds)
        }
    }
}

private final class Build18MockLiveActivityDriver: ZDRLiveActivityDriver, @unchecked Sendable {
    struct StartCall: Sendable, Equatable {
        let attributes: ZDRAgentActivityAttributes
        let state: ZDRAgentActivityAttributes.ContentState
        let staleDate: Date?
    }

    struct UpdateCall: Sendable, Equatable {
        let activityID: String
        let state: ZDRAgentActivityAttributes.ContentState
        let staleDate: Date?
    }

    struct EndCall: Sendable, Equatable {
        let activityID: String?
        let finalState: ZDRAgentActivityAttributes.ContentState?
        let dismissal: ZDRLiveActivityDismissalPolicy
    }

    private let lock = NSLock()
    private var _areActivitiesEnabled: Bool
    private var _nextID = 1
    private var _starts: [StartCall] = []
    private var _updates: [UpdateCall] = []
    private var _ends: [EndCall] = []

    init(areActivitiesEnabled: Bool = true) {
        self._areActivitiesEnabled = areActivitiesEnabled
    }

    var areActivitiesEnabled: Bool {
        lock.withLock { _areActivitiesEnabled }
    }

    var starts: [StartCall] { lock.withLock { _starts } }
    var updates: [UpdateCall] { lock.withLock { _updates } }
    var ends: [EndCall] { lock.withLock { _ends } }

    func start(
        attributes: ZDRAgentActivityAttributes,
        state: ZDRAgentActivityAttributes.ContentState,
        staleDate: Date?
    ) throws -> String {
        lock.withLock {
            let id = "b18-activity-\(_nextID)"
            _nextID += 1
            _starts.append(StartCall(attributes: attributes, state: state, staleDate: staleDate))
            return id
        }
    }

    func update(
        activityID: String,
        state: ZDRAgentActivityAttributes.ContentState,
        staleDate: Date?
    ) async {
        lock.withLock {
            _updates.append(UpdateCall(activityID: activityID, state: state, staleDate: staleDate))
        }
    }

    func end(
        activityID: String?,
        finalState: ZDRAgentActivityAttributes.ContentState?,
        dismissal: ZDRLiveActivityDismissalPolicy
    ) async {
        lock.withLock {
            _ends.append(EndCall(activityID: activityID, finalState: finalState, dismissal: dismissal))
        }
    }
}

private final class Build18ApproveBiometricGate: BiometricAuthenticating, @unchecked Sendable {
    func confirmHighRiskApproval(reason: String) async throws -> Bool {
        true
    }
}

private actor Build18MockVoiceDictationEngine: ZDRVoiceDictationEngine {
    nonisolated let isOnDeviceRecognitionAvailable = true

    private var continuation: AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation?
    private(set) var startedLocales: [Locale] = []
    private(set) var receivedCandidateLists: [[Locale]] = []
    private(set) var stopCallCount = 0
    private(set) var cancelCallCount = 0
    private var trailingEventsOnStop: [ZDRVoiceDictationEvent] = []

    func setTrailingEventsOnStop(_ events: [ZDRVoiceDictationEvent]) {
        trailingEventsOnStop = events
    }

    nonisolated func startDictation(locale: Locale) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        startDictation(locale: locale, automaticLanguageCandidates: [])
    }

    nonisolated func startDictation(
        locale: Locale,
        automaticLanguageCandidates: [Locale]
    ) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        AsyncThrowingStream { continuation in
            Task {
                await self.attach(
                    locale: locale,
                    candidates: automaticLanguageCandidates,
                    continuation: continuation
                )
            }
        }
    }

    private func attach(
        locale: Locale,
        candidates: [Locale],
        continuation: AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation
    ) {
        startedLocales.append(locale)
        receivedCandidateLists.append(candidates)
        self.continuation = continuation
    }

    func emit(_ event: ZDRVoiceDictationEvent) {
        continuation?.yield(event)
    }

    func finish() {
        continuation?.finish()
        continuation = nil
    }

    func stopDictation() async {
        stopCallCount += 1
        let trailing = trailingEventsOnStop
        trailingEventsOnStop = []
        for event in trailing {
            continuation?.yield(event)
        }
        continuation?.finish()
        continuation = nil
    }

    func cancelDictation() async {
        cancelCallCount += 1
        continuation?.finish()
        continuation = nil
    }
}

private actor Build18StubHostedAgentTransport: HostedAgentTransport {
    func fetchHome() async throws -> HostedAgentHome {
        HostedAgentHome(
            agent: nil,
            product: HostedAgentProduct(feeEUR: "0.00", period: "month", model: "glm-5.3"),
            kinds: [HostedAgentKind(id: "agent", name: "Hosted agent")],
            defaultKind: "agent"
        )
    }

    func createAgent(name: String, purpose: String) async throws -> HostedAgentHome {
        let agent = HostedAgent(id: "ag-b18", name: name, purpose: purpose, state: .ready, kind: "agent", conversationID: "c-b18", health: .healthy)
        return HostedAgentHome(
            agent: agent,
            product: HostedAgentProduct(feeEUR: "0.00", period: "month", model: "glm-5.3"),
            kinds: [HostedAgentKind(id: "agent", name: "Hosted agent")],
            defaultKind: "agent"
        )
    }

    func bindConversation(agentID: String) async throws -> HostedAgentConversation {
        HostedAgentConversation(conversationID: "c-b18")
    }

    func fetchRuns(agentID: String) async throws -> HostedAgentRunList {
        HostedAgentRunList(runs: [], nextBefore: nil)
    }

    func fetchTransitions(agentID: String) async throws -> [HostedAgentTransition] { [] }

    func fetchMessages(conversationID: String, after sequence: Int?) async throws -> HostedAgentMessagePage {
        HostedAgentMessagePage(messages: [], hasMore: false)
    }

    func decideApproval(
        agentID: String,
        approvalID: String,
        decision: HostedAgentApprovalDecision
    ) async throws -> HostedAgentApproval {
        HostedAgentApproval(id: approvalID, state: decision == .deny ? .denied : .approved)
    }

    func setPaused(agentID: String, paused: Bool) async throws -> HostedAgentState {
        paused ? .paused : .ready
    }

    func rebuild(agentID: String, note: String) async throws -> HostedAgentHome {
        try await fetchHome()
    }

    func deleteAgent(agentID: String) async throws {}

    func turn(
        agentID: String,
        conversationID: String,
        model: String,
        turnID: String,
        text: String
    ) async -> HostedAgentTurnStream {
        HostedAgentTurnStream(events: AsyncThrowingStream { $0.finish() }, cancellation: {})
    }
}

// MARK: - Build 18 App Features Suite

@Suite(.serialized)
struct Build18AppFeaturesTests {
    @MainActor
    private func waitUntil(
        timeoutSeconds: TimeInterval = 10.0,
        condition: @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        var attempts = 0
        while !condition() && (Date() < deadline || attempts < 10) {
            attempts += 1
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    @MainActor
    private func makeCoordinator(suiteName: String? = nil) -> (HarnessCoordinator, UserDefaults, String) {
        let suite = suiteName ?? "zdr.test.build18.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            allowLoopbackForTesting: true
        )
        return (coord, defaults, suite)
    }

    #if canImport(UIKit)
    @MainActor
    private func renderInLiveWindow<V: View>(
        _ view: V,
        size: CGSize = CGSize(width: 393, height: 1400),
        colorScheme: ColorScheme = .dark,
        dynamicTypeSize: DynamicTypeSize = .large,
        runLoopSeconds: TimeInterval = 0.04
    ) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first else { return }
        let configured = view
            .preferredColorScheme(colorScheme)
            .environment(\.colorScheme, colorScheme)
            .environment(\.dynamicTypeSize, dynamicTypeSize)
            .environment(\.zdrHapticsEnabled, true)

        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light

        let host = UIHostingController(rootView: configured)
        host.view.frame = window.bounds
        window.rootViewController = host
        window.isHidden = false
        window.makeKeyAndVisible()

        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(runLoopSeconds))
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()

        window.isHidden = true
        window.rootViewController = nil
    }
    #endif

    // MARK: - 1. ZDRAppSessionController Live Activity Lifecycle

    @Test @MainActor func sessionControllerBackgroundIdleStartsNothing() async {
        let (coord, defaults, suite) = makeCoordinator()
        defer { defaults.removePersistentDomain(forName: suite) }

        let driver = Build18MockLiveActivityDriver()
        let liveController = ZDRLiveActivityController(driver: driver)
        let sessionController = ZDRAppSessionController(
            coordinator: coord,
            intentRouter: ZDRIntentRouter(),
            overlayPresenter: { _, _ in },
            processArgumentsProvider: { ["ZDRApp"] },
            liveActivityController: liveController,
            backgroundMonitorInterval: .milliseconds(50)
        )

        #expect(coord.currentLiveActivityContentState() == nil)
        sessionController.handleScenePhaseChange(.background)
        await waitUntil { !driver.ends.isEmpty }

        #expect(driver.starts.isEmpty)
        #expect(liveController.activeActivityID == nil)
        #expect(!driver.ends.isEmpty)
    }

    @Test @MainActor func sessionControllerBackgroundActiveLifecycleAndCompletionDismissal() async throws {
        let (coord, defaults, suite) = makeCoordinator()
        defer { defaults.removePersistentDomain(forName: suite) }

        let baseDate = Date(timeIntervalSince1970: 1_765_000_000)
        let clock = Build18AppClock(baseDate)
        let driver = Build18MockLiveActivityDriver()
        let liveController = ZDRLiveActivityController(
            driver: driver,
            nowProvider: { clock.now() },
            completionDisplaySeconds: 4.0
        )
        let sessionController = ZDRAppSessionController(
            coordinator: coord,
            intentRouter: ZDRIntentRouter(),
            overlayPresenter: { _, _ in },
            processArgumentsProvider: { ["ZDRApp"] },
            liveActivityController: liveController,
            backgroundMonitorInterval: .milliseconds(50)
        )

        // 1. Background while generating starts Live Activity immediately
        coord.isGenerating = true
        coord.activeStatusVerb = "Thinking"
        sessionController.handleScenePhaseChange(.background)
        await waitUntil { driver.starts.count == 1 }

        #expect(driver.starts.count == 1)
        #expect(driver.starts.first?.state.phase == .thinking)
        #expect(driver.starts.first?.state.route == .session)
        #expect(liveController.activeActivityID == "b18-activity-1")

        // 2. Mid-turn phase transition updates the active Live Activity
        coord.streamingDraft.text = "Drafting secure response"
        await waitUntil { driver.updates.contains(where: { $0.state.phase == .streaming }) }
        #expect(driver.updates.contains(where: { $0.state.phase == .streaming }))

        // 3. Natural completion transitions to .completed with 4s dismissal policy
        clock.advance(by: 12)
        coord.streamingDraft.text = ""
        coord.isGenerating = false
        await waitUntil { driver.ends.last?.activityID == "b18-activity-1" }

        let completionEnd = try #require(driver.ends.last)
        #expect(completionEnd.activityID == "b18-activity-1")
        #expect(completionEnd.finalState?.phase == .completed)
        #expect(completionEnd.finalState?.statusVerb == "Ready")
        #expect(completionEnd.dismissal == .after(baseDate.addingTimeInterval(16)))
        #expect(liveController.activeActivityID == nil)

        // 4. Error completion transitions to .failed with 4s dismissal policy
        clock.advance(by: 10)
        coord.isGenerating = true
        coord.bannerError = nil
        sessionController.handleScenePhaseChange(.background)
        await waitUntil { driver.starts.count == 2 }
        #expect(driver.starts.count == 2)

        clock.advance(by: 5)
        coord.bannerError = CanvasBannerError(kind: .general, message: "Request interrupted.", retryable: true)
        coord.isGenerating = false
        await waitUntil { driver.ends.last?.activityID == "b18-activity-2" }

        let failureEnd = try #require(driver.ends.last)
        #expect(failureEnd.activityID == "b18-activity-2")
        #expect(failureEnd.finalState?.phase == .failed)
        #expect(failureEnd.finalState?.statusVerb == "Needs attention")
        #expect(failureEnd.dismissal == .after(baseDate.addingTimeInterval(31)))
    }

    @Test @MainActor func sessionControllerForegroundBurnAndOptOutImmediatelyEndLiveActivities() async {
        let (coord, defaults, suite) = makeCoordinator()
        defer { defaults.removePersistentDomain(forName: suite) }

        let driver = Build18MockLiveActivityDriver()
        let liveController = ZDRLiveActivityController(driver: driver)
        let sessionController = ZDRAppSessionController(
            coordinator: coord,
            intentRouter: ZDRIntentRouter(),
            overlayPresenter: { _, _ in },
            processArgumentsProvider: { ["ZDRApp"] },
            liveActivityController: liveController,
            backgroundMonitorInterval: .milliseconds(50)
        )

        // 1. Active work starts Live Activity in foreground (required by ActivityKit) and stays alive
        // while work continues across foreground/background transitions; finishes/idle ends immediately.
        coord.isGenerating = true
        await sessionController.performInitialTask(scenePhase: .active)
        await waitUntil { liveController.activeActivityID != nil }
        #expect(liveController.activeActivityID != nil)

        sessionController.handleScenePhaseChange(.background)
        await waitUntil { liveController.activeActivityID != nil }
        #expect(liveController.activeActivityID != nil)

        // Returning to foreground while work is STILL active preserves the foreground Activity
        // so switching away again continues showing Dynamic Island cleanly.
        sessionController.handleScenePhaseChange(.active)
        await waitUntil { liveController.activeActivityID != nil }
        #expect(liveController.activeActivityID != nil)

        // Finishing work in foreground immediately dismisses the Live Activity (zero idle permanence)
        let endsBeforeIdle = driver.ends.count
        coord.isGenerating = false
        await waitUntil {
            liveController.activeActivityID == nil
                && driver.ends.count > endsBeforeIdle
                && driver.ends.last?.dismissal == .immediate
        }
        #expect(liveController.activeActivityID == nil)
        #expect(driver.ends.count > endsBeforeIdle)
        #expect(driver.ends.last?.dismissal == .immediate)

        // Returning to foreground while idle also immediately clears any lingering Activity
        coord.isGenerating = true
        sessionController.handleScenePhaseChange(.background)
        await waitUntil { liveController.activeActivityID != nil }
        #expect(liveController.activeActivityID != nil)
        coord.isGenerating = false
        let endsBeforeForegroundIdle = driver.ends.count
        sessionController.handleScenePhaseChange(.active)
        await waitUntil {
            liveController.activeActivityID == nil
                && driver.ends.count > endsBeforeForegroundIdle
                && driver.ends.last?.dismissal == .immediate
        }
        #expect(liveController.activeActivityID == nil)
        #expect(driver.ends.last?.dismissal == .immediate)

        // 2. Vault burn immediately ends any active Live Activity
        coord.isGenerating = true
        sessionController.handleScenePhaseChange(.background)
        await waitUntil { liveController.activeActivityID != nil }
        #expect(liveController.activeActivityID != nil)

        let endsBeforeBurn = driver.ends.count
        await coord.burnAllSessions()
        await waitUntil {
            liveController.activeActivityID == nil
                && driver.ends.count > endsBeforeBurn
                && driver.ends.last?.dismissal == .immediate
        }
        #expect(liveController.activeActivityID == nil)
        #expect(driver.ends.count > endsBeforeBurn)
        #expect(driver.ends.last?.dismissal == .immediate)

        // 3. Opting out via coordinator.liveActivitiesEnabled suppresses foreground & background start
        coord.liveActivitiesEnabled = false
        sessionController.handleLiveActivitiesSettingChanged(false)
        coord.isGenerating = true
        let startsBeforeOptOut = driver.starts.count
        let endsBeforeOptOut = driver.ends.count
        sessionController.handleScenePhaseChange(.background)
        await waitUntil { driver.ends.count > endsBeforeOptOut }
        #expect(driver.starts.count == startsBeforeOptOut)
        #expect(liveController.activeActivityID == nil)
        coord.isGenerating = false
    }

    @Test @MainActor func sessionControllerLiveActivityDeepLinksUnlockedAndLockedDeferral() async throws {
        let (coord, defaults, suite) = makeCoordinator()
        defer { defaults.removePersistentDomain(forName: suite) }

        coord.completeOnboarding()
        coord.lockWithFaceID = false

        let sessionController = ZDRAppSessionController(
            coordinator: coord,
            intentRouter: ZDRIntentRouter(),
            appLockGate: Build18ApproveBiometricGate(),
            overlayPresenter: { _, _ in },
            processArgumentsProvider: { ["ZDRApp"] },
            liveActivityController: ZDRLiveActivityController(driver: Build18MockLiveActivityDriver())
        )
        // Cold-launch routes are held until bootstrap has restored sessions and
        // admin authorization. This test exercises the subsequent route handling.
        await sessionController.bootstrapIfUnlocked()

        // 1. Unlocked routing: the retired hosted-agent activity route is ignored
        sessionController.handleIncomingURL(try #require(URL(string: "zdr://activity/hosted-agent")))
        #expect(coord.activeSheet == nil)

        // 2. Unlocked routing: session closes modal sheet and returns to active session
        sessionController.handleIncomingURL(try #require(URL(string: "zdr://activity/session")))
        #expect(coord.activeSheet == nil)

        // 3. Unlocked routing: approval opens approval sheet when non-expired pending approval exists
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        coord.pendingApproval = ApprovalChallenge(
            challengeID: "appr-b18",
            sessionID: coord.activeSessionID,
            toolCallID: "tc-b18",
            toolName: "shell",
            consequenceHeadline: "Check workspace status",
            commandPreview: "git status",
            cwd: "/workspace",
            riskTier: .medium,
            sandboxKind: .seatbeltOrLandlock,
            argsBlake3: "deadbeef",
            issuedAtMs: nowMs,
            expiresAtMs: nowMs + 300_000,
            minHoldMs: 900,
            macHex: "001122"
        )
        coord.isApprovalMinimized = true
        sessionController.handleIncomingURL(try #require(URL(string: "zdr://activity/approval")))
        #expect(coord.activeSheet == .approval)
        #expect(coord.isApprovalMinimized == false)

        // 4. Invalid activity URLs are rejected without side effects
        coord.activeSheet = nil
        sessionController.handleIncomingURL(try #require(URL(string: "zdr://activity/unknown")))
        sessionController.handleIncomingURL(try #require(URL(string: "zdr://activity/hosted-agent?extra=1")))
        #expect(coord.activeSheet == nil)

        // 5. Face ID locked deferral -> unlock drains the held route, but the
        // retired hosted-agent route still presents nothing.
        coord.lockWithFaceID = true
        sessionController.handleScenePhaseChange(.background)
        #expect(sessionController.isAppLocked == true)

        sessionController.handleIncomingURL(try #require(URL(string: "zdr://activity/hosted-agent")))
        #expect(coord.activeSheet == nil)
        #expect(sessionController.pendingNotificationRoute == .hostedAgent)

        await sessionController.unlockApp(scenePhase: .active)
        #expect(sessionController.isAppLocked == false)
        #expect(coord.activeSheet == nil)
        #expect(sessionController.pendingNotificationRoute == nil)

        // 6. Face ID locked deferral -> unlock drains approval route
        sessionController.handleScenePhaseChange(.background)
        coord.activeSheet = nil
        sessionController.handleIncomingURL(try #require(URL(string: "zdr://activity/approval")))
        #expect(coord.activeSheet == nil)
        #expect(sessionController.pendingNotificationRoute == .approval)

        await sessionController.unlockApp(scenePhase: .active)
        #expect(coord.activeSheet == .approval)
        #expect(sessionController.pendingNotificationRoute == nil)

        // 7. Face ID locked deferral -> unlock drains session route
        sessionController.handleScenePhaseChange(.background)
        sessionController.handleIncomingURL(try #require(URL(string: "zdr://activity/session")))
        #expect(sessionController.pendingNotificationRoute == .session(id: coord.activeSessionID))

        await sessionController.unlockApp(scenePhase: .active)
        #expect(coord.activeSheet == nil)
        #expect(sessionController.pendingNotificationRoute == nil)
    }

    // MARK: - 2. HostedAgentVoiceDictationController Auto All-Language Switching

    @Test @MainActor func hostedAgentVoiceDictationAutomaticAllLanguageSwitchingAndPersistence() async throws {
        let suite = "zdr.test.build18.hostedVoice.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = HostedAgentStore(transport: Build18StubHostedAgentTransport())
        store.applyQAPreviewState(
            agent: HostedAgent(
                id: "ag-voice-b18",
                name: "Atlas",
                state: .ready,
                kind: "agent",
                conversationID: "conv-b18",
                health: .healthy
            ),
            conversationID: "conv-b18",
            connection: .ready
        )
        store.draft = "Existing note:"

        let engine = Build18MockVoiceDictationEngine()
        let providedCandidates = [
            Locale(identifier: "en-US"),
            Locale(identifier: "it-IT"),
            Locale(identifier: "ja-JP"),
            Locale(identifier: "fr-FR")
        ]
        let controller = HostedAgentVoiceDictationController(
            engine: engine,
            userDefaults: defaults,
            candidatesProvider: { _ in providedCandidates }
        )

        #expect(controller.languageSelection == .automatic)
        #expect(controller.languageBadgeLabel.hasPrefix("Auto · "))

        controller.start(into: store)
        await waitUntil { controller.isDictating }
        var receivedLists = await engine.receivedCandidateLists
        let startDeadline = Date().addingTimeInterval(3.0)
        while receivedLists.isEmpty && Date() < startDeadline {
            try? await Task.sleep(for: .milliseconds(20))
            receivedLists = await engine.receivedCandidateLists
        }
        #expect(receivedLists.count == 1)
        #expect(receivedLists.first == providedCandidates)

        // Pre-pause utterance committed, then live utterance switches to Italian via .detectedLocale + .revisedSegment
        await engine.emit(.started)
        await engine.emit(.audioLevel(0.45))
        await engine.emit(.finalTranscript("Check cluster status."))
        await engine.emit(.partialTranscript("ciao"))
        await engine.emit(.detectedLocale(Locale(identifier: "it-IT")))
        await engine.emit(.revisedSegment("Ciao, controlla il server."))
        await waitUntil { store.draft == "Existing note: Check cluster status. Ciao, controlla il server." }

        #expect(controller.detectedLocale?.identifier == "it-IT")
        #expect(controller.languageBadgeLabel == "Auto · IT")
        #expect(store.draft == "Existing note: Check cluster status. Ciao, controlla il server.")
        #expect(defaults.stringArray(forKey: "sh.zdr.recentVoiceLocales")?.first == "it-IT")

        // Verify stop() drains trailing .detectedLocale + .revisedSegment + .stopped events cleanly
        await engine.setTrailingEventsOnStop([
            .detectedLocale(Locale(identifier: "fr-FR")),
            .revisedSegment("Bonjour le monde."),
            .stopped
        ])
        controller.stop(into: store)
        await waitUntil { !controller.isDictating && controller.detectedLocale?.identifier == "fr-FR" }

        #expect(!controller.isDictating)
        #expect(controller.detectedLocale?.identifier == "fr-FR")
        #expect(controller.languageBadgeLabel == "Auto · FR")
        #expect(store.draft == "Existing note: Check cluster status. Bonjour le monde.")
        #expect(defaults.stringArray(forKey: "sh.zdr.recentVoiceLocales")?.prefix(2) == ["fr-FR", "it-IT"])

        // Verify MRU recent-locales list caps cleanly at 8 entries
        let manyLocales = ["es-ES", "de-DE", "pt-BR", "ja-JP", "ko-KR", "zh-CN", "nl-NL", "sv-SE", "pl-PL"]
        controller.start(into: store)
        var listsCount = await engine.receivedCandidateLists.count
        let mruDeadline = Date().addingTimeInterval(3.0)
        while listsCount < 2 && Date() < mruDeadline {
            try? await Task.sleep(for: .milliseconds(20))
            listsCount = await engine.receivedCandidateLists.count
        }
        for id in manyLocales {
            await engine.emit(.detectedLocale(Locale(identifier: id)))
        }
        await engine.emit(.stopped)
        await engine.finish()
        await waitUntil { !controller.isDictating }
        let storedRecent = defaults.stringArray(forKey: "sh.zdr.recentVoiceLocales") ?? []
        #expect(storedRecent.count == 8)
        #expect(storedRecent.first == "pl-PL")

        // Fixed language mode passes zero automatic candidates and ignores .detectedLocale overrides
        defaults.set("de-DE", forKey: "sh.zdr.voiceLanguageSelection")
        controller.start(into: store)
        let fixedDeadline = Date().addingTimeInterval(3.0)
        while await engine.receivedCandidateLists.count < 3 && Date() < fixedDeadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(controller.languageSelection == .fixed("de-DE"))
        #expect(controller.languageBadgeLabel == "DE")
        #expect(await engine.receivedCandidateLists.last?.isEmpty == true)
        await engine.emit(.detectedLocale(Locale(identifier: "es-ES")))
        await engine.emit(.stopped)
        await engine.finish()
        await waitUntil { !controller.isDictating }
        #expect(controller.detectedLocale == nil)
        #expect(controller.languageBadgeLabel == "DE")

        // Default candidatesProvider path (exercises HostedAgentVoiceLocaleCache cleanly)
        defaults.set("auto", forKey: "sh.zdr.voiceLanguageSelection")
        let defaultEngine = Build18MockVoiceDictationEngine()
        let defaultController = HostedAgentVoiceDictationController(
            engine: defaultEngine,
            userDefaults: defaults
        )
        defaultController.start(into: store)
        let defaultDeadline = Date().addingTimeInterval(15.0)
        while await defaultEngine.receivedCandidateLists.isEmpty && Date() < defaultDeadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(await defaultEngine.receivedCandidateLists.count == 1)
        defaultController.cancel()

        #if canImport(UIKit)
        // Render HostedAgentView composer bar with monochrome Auto · IT badge in standard + AX2 sizes
        let renderController = HostedAgentVoiceDictationController(
            engine: engine,
            userDefaults: defaults,
            candidatesProvider: { _ in providedCandidates }
        )
        renderController.languageSelection = .automatic
        renderController.detectedLocale = Locale(identifier: "it-IT")
        renderController.isDictating = true
        renderController.audioLevel = 0.62
        #expect(renderController.languageBadgeLabel == "Auto · IT")

        renderInLiveWindow(
            HostedAgentView(store: store, initialDictation: renderController),
            size: CGSize(width: 393, height: 900),
            colorScheme: .dark,
            dynamicTypeSize: .large
        )
        renderInLiveWindow(
            HostedAgentView(store: store, initialDictation: renderController),
            size: CGSize(width: 393, height: 900),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )
        #endif
    }

    // MARK: - 3. SettingsSheetView Live Activities Toggle & Automatic (All languages)

    @Test @MainActor func settingsSheetLiveActivitiesToggleAndAutomaticAllLanguages() throws {
        let suite = "zdr.test.build18.settings.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            allowLoopbackForTesting: true
        )
        coord.completeOnboarding()
        #expect(coord.liveActivitiesEnabled == true)
        #expect(coord.voiceLanguageSelection == .automatic)

        // Toggle Live Activities preference and verify persistence
        coord.liveActivitiesEnabled = false
        let reloaded = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            allowLoopbackForTesting: true
        )
        #expect(reloaded.liveActivitiesEnabled == false)
        reloaded.liveActivitiesEnabled = true
        #expect(reloaded.liveActivitiesEnabled == true)

        #if canImport(UIKit)
        // Render SettingsSheetView across dark, light, AX2, notifications enabled/disabled, automatic/fixed voice
        coord.notificationPreferences.isEnabled = true
        coord.liveActivitiesEnabled = true
        coord.setVoiceLanguage(.automatic)
        renderInLiveWindow(
            SettingsSheetView(coordinator: coord),
            size: CGSize(width: 393, height: 2200),
            colorScheme: .dark,
            dynamicTypeSize: .large
        )

        coord.notificationPreferences.isEnabled = false
        coord.liveActivitiesEnabled = false
        coord.setVoiceLanguage(.fixed("it-IT"))
        renderInLiveWindow(
            SettingsSheetView(coordinator: coord),
            size: CGSize(width: 393, height: 2200),
            colorScheme: .light,
            dynamicTypeSize: .accessibility2
        )
        #endif

        // Verify copy in SettingsSheetView and RootAgentView matches Build 18 spec
        let fileURL = URL(fileURLWithPath: #filePath)
        let repoRoot = fileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let settingsSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("ZDRApp/App/Features/SettingsSheetView.swift"),
            encoding: .utf8
        )
        #expect(settingsSrc.contains("\"Automatic (All languages)\""))
        #expect(settingsSrc.contains("Automatically detects your spoken language across all languages installed on this device. Audio stays on your device."))
        #expect(settingsSrc.contains("\"Live Activities\""))
        #expect(settingsSrc.contains("settings.liveActivitiesToggle"))
        #expect(settingsSrc.contains("$coordinator.liveActivitiesEnabled"))

        let rootSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("ZDRApp/App/RootAgentView.swift"),
            encoding: .utf8
        )
        #expect(rootSrc.contains("\"Automatic (All languages)\""))
    }
}
