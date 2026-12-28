import EventKit
import Foundation
import os
import PDFKit
import SwiftUI
import Testing
import UniformTypeIdentifiers
import UserNotifications
#if canImport(UIKit)
import UIKit
#endif
@testable import ZDRApp
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

// MARK: - Test Doubles

private final class B19AppStubURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url ?? URL(string: "http://127.0.0.1/")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private struct B19MockDeviceActionExecutor: ZDRDeviceActionPerforming {
    func execute(_ proposal: ZDRDeviceActionProposal) async -> ZDRDeviceActionCardState {
        .completed("Saved")
    }
}

private final class B19AppLiveActivityDriver: ZDRLiveActivityDriver, @unchecked Sendable {
    private let lock = NSLock()
    private var enabled: Bool
    private var activeIDs: Set<String> = []
    private var nextID = 1
    var startCount = 0
    var updateCount = 0
    var endCount = 0
    var lastPhase: ZDRLiveActivityPhase?

    init(areActivitiesEnabled: Bool = true) {
        self.enabled = areActivitiesEnabled
    }

    var areActivitiesEnabled: Bool { lock.withLock { enabled } }
    var hasAnyActiveActivities: Bool { lock.withLock { !activeIDs.isEmpty } }

    func isActivityActive(id: String) -> Bool {
        lock.withLock { activeIDs.contains(id) }
    }

    func start(
        attributes: ZDRAgentActivityAttributes,
        state: ZDRAgentActivityAttributes.ContentState,
        staleDate: Date?
    ) throws -> String {
        lock.withLock {
            let id = "app-la-\(nextID)"
            nextID += 1
            activeIDs.insert(id)
            startCount += 1
            lastPhase = state.phase
            return id
        }
    }

    func update(
        activityID: String,
        state: ZDRAgentActivityAttributes.ContentState,
        staleDate: Date?
    ) async {
        lock.withLock {
            updateCount += 1
            lastPhase = state.phase
        }
    }

    func end(
        activityID: String?,
        finalState: ZDRAgentActivityAttributes.ContentState?,
        dismissal: ZDRLiveActivityDismissalPolicy
    ) async {
        lock.withLock {
            endCount += 1
            if let activityID {
                activeIDs.remove(activityID)
            } else {
                activeIDs.removeAll()
            }
            if let finalState {
                lastPhase = finalState.phase
            }
        }
    }
}

private final class B19MockEKEventStore: EKEventStore, @unchecked Sendable {
    var provideCalendars = false
    var shouldThrowOnSave = false
    var savedReminderCount = 0
    var savedEventCount = 0
    private lazy var fakeReminderCalendar = EKCalendar(for: .reminder, eventStore: self)
    private lazy var fakeEventCalendar = EKCalendar(for: .event, eventStore: self)

    override func defaultCalendarForNewReminders() -> EKCalendar? {
        provideCalendars ? fakeReminderCalendar : nil
    }

    override var defaultCalendarForNewEvents: EKCalendar? {
        provideCalendars ? fakeEventCalendar : nil
    }

    override func save(_ reminder: EKReminder, commit: Bool) throws {
        if shouldThrowOnSave { throw ZDRDeviceEventStoreFailure.saveFailed }
        savedReminderCount += 1
    }

    override func save(_ event: EKEvent, span: EKSpan, commit: Bool) throws {
        if shouldThrowOnSave { throw ZDRDeviceEventStoreFailure.saveFailed }
        savedEventCount += 1
    }
}

private final class B19AppMockVoiceEngine: ZDRVoiceDictationEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var activeContinuation: AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation?
    var isOnDeviceRecognitionAvailable: Bool { true }
    func startDictation(locale: Locale) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        startDictation(locale: locale, automaticLanguageCandidates: [locale])
    }
    func startDictation(
        locale: Locale,
        automaticLanguageCandidates: [Locale]
    ) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        AsyncThrowingStream { continuation in
            self.lock.withLock { self.activeContinuation = continuation }
            continuation.yield(.started)
            continuation.yield(.detectedLocale(Locale(identifier: "it-IT")))
            continuation.yield(.audioLevel(0.42))
            continuation.yield(.partialTranscript("Ciao mondo"))
        }
    }
    func stopDictation() async {
        let cont = lock.withLock { () -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation? in
            let c = activeContinuation
            activeContinuation = nil
            return c
        }
        cont?.yield(.finalTranscript("Ciao mondo"))
        cont?.yield(.stopped)
        cont?.finish()
    }
    func cancelDictation() async {
        let cont = lock.withLock { () -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation? in
            let c = activeContinuation
            activeContinuation = nil
            return c
        }
        cont?.yield(.stopped)
        cont?.finish()
    }
}

private final class B19AppMockHostedTransport: HostedAgentTransport, @unchecked Sendable {
    func fetchHome() async throws -> HostedAgentHome {
        HostedAgentHome(
            agent: HostedAgent(
                id: "ag-b19",
                name: "Desk",
                purpose: "Daily work",
                state: .ready,
                billingSuspended: false,
                kind: "openclaw",
                health: .healthy,
                lastCheckedAt: nil
            ),
            product: HostedAgentProduct(feeEUR: "0.00", period: "month", model: "gpt-5"),
            kinds: [HostedAgentKind(id: "openclaw", name: "OpenClaw", summary: "", available: true)]
        )
    }
    func createAgent(name: String, purpose: String) async throws -> HostedAgentHome {
        try await fetchHome()
    }
    func setPaused(agentID: String, paused: Bool) async throws -> HostedAgentState {
        paused ? .paused : .ready
    }
    func rebuild(agentID: String, note: String) async throws -> HostedAgentHome {
        try await fetchHome()
    }
    func deleteAgent(agentID: String) async throws {}
    func bindConversation(agentID: String) async throws -> HostedAgentConversation {
        HostedAgentConversation(conversationID: "conv-b19")
    }
    func fetchMessages(conversationID: String, after sequence: Int?) async throws -> HostedAgentMessagePage {
        HostedAgentMessagePage(messages: [], hasMore: false)
    }
    func decideApproval(
        agentID: String,
        approvalID: String,
        decision: HostedAgentApprovalDecision
    ) async throws -> HostedAgentApproval {
        HostedAgentApproval(id: approvalID, state: decision == .allow ? .approved : .denied)
    }
    func fetchRuns(agentID: String) async throws -> HostedAgentRunList {
        HostedAgentRunList(runs: [])
    }
    func fetchTransitions(agentID: String) async throws -> [HostedAgentTransition] { [] }
    func turn(
        agentID: String,
        conversationID: String,
        model: String,
        turnID: String,
        text: String
    ) async -> HostedAgentTurnStream {
        HostedAgentTurnStream(
            events: AsyncThrowingStream<HostedAgentTurnEvent, Error> { c in
                c.yield(.text("Done"))
                c.yield(.done)
                c.finish()
            },
            cancellation: {}
        )
    }
    func resetSessionForBurn() async {}
}

// MARK: - Build 19 Comprehensive App Coverage Suite

@Suite("Build 19 App Coverage", .serialized)
struct Build19AppCoverageTests {

    @MainActor
    private func renderInLiveWindow<V: View>(
        _ view: V,
        size: CGSize = CGSize(width: 393, height: 900),
        colorScheme: ColorScheme = .dark,
        dynamicTypeSize: DynamicTypeSize = .large,
        runLoopSeconds: TimeInterval = 0.02
    ) {
        #if canImport(UIKit)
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
        window.isHidden = true
        window.rootViewController = nil
        #endif
    }

    @MainActor
    private func makeCoordinator(scene: ZDRQAScene? = nil) -> HarnessCoordinator {
        let suite = "sh.zdr.b19app.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [B19AppStubURLProtocol.self]
        let mockSession = URLSession(configuration: cfg)
        let transport = try! ZDRCloudTransport(
            apiOrigin: URL(string: "http://127.0.0.1:18080")!,
            session: mockSession,
            allowLoopbackForTesting: true
        )
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            cloudTransport: transport,
            allowLoopbackForTesting: true
        )
        if let scene {
            coord.applyQAScene(scene)
        }
        return coord
    }

    @MainActor
    private func samplePNGData() -> Data {
        #if canImport(UIKit)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24))
        let img = renderer.image { ctx in
            UIColor.systemPurple.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        }
        return img.pngData() ?? Data([0x89, 0x50, 0x4E, 0x47])
        #else
        return Data([0x89, 0x50, 0x4E, 0x47])
        #endif
    }

    // MARK: 1. Reactive Foreground Live Activity Observer & SessionController

    @MainActor
    private func waitUntil(
        minIterations: Int = 30,
        timeoutSeconds: TimeInterval = 12.0,
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        var iteration = 0
        while iteration < minIterations || Date() < deadline {
            if condition() { return true }
            iteration += 1
            await Task.yield()
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
    }

    @MainActor
    @Test("ZDRAppSessionController foreground Live Activity observer starts, updates, disables, and clears cleanly")
    func sessionControllerForegroundLiveActivityLifecycle() async throws {
        let coord = makeCoordinator()
        coord.completeOnboarding()
        coord.liveActivitiesEnabled = true
        let driver = B19AppLiveActivityDriver(areActivitiesEnabled: true)
        let laController = ZDRLiveActivityController(
            driver: driver,
            completionDisplaySeconds: 0.05,
            staleIntervalSeconds: 600,
            isEnabled: true
        )
        let sessionController = ZDRAppSessionController(
            coordinator: coord,
            liveActivityController: laController,
            backgroundMonitorInterval: .milliseconds(15)
        )

        // Foreground cold idle -> no Live Activity started
        sessionController.handleScenePhaseChange(.active)
        try? await Task.sleep(nanoseconds: 40_000_000)
        #expect(driver.startCount == 0)

        // Start active generation while in foreground -> reactive observer starts Live Activity!
        coord.isGenerating = true
        let startedInFG = await waitUntil { driver.startCount >= 1 && driver.hasAnyActiveActivities }
        #expect(startedInFG)

        // Transition to background while generating, then finish with failure -> .failed terminal phase
        sessionController.handleScenePhaseChange(.background)
        try? await Task.sleep(nanoseconds: 30_000_000)
        coord.bannerError = CanvasBannerError(kind: .general, message: "Network failed", retryable: true)
        coord.isGenerating = false
        let endedInBG = await waitUntil { driver.endCount >= 1 }
        #expect(endedInBG)

        // Return to foreground, start new work, then opt out of Live Activities -> immediately ends!
        coord.bannerError = nil
        sessionController.handleScenePhaseChange(.active)
        coord.isGenerating = true
        let restartedInFG = await waitUntil { driver.hasAnyActiveActivities }
        #expect(restartedInFG)
        coord.liveActivitiesEnabled = false
        sessionController.handleLiveActivitiesSettingChanged(false)
        let endedOnOptOut = await waitUntil { !driver.hasAnyActiveActivities }
        #expect(endedOnOptOut)

        // Re-enable Live Activities while work is active -> immediately re-syncs in foreground
        coord.liveActivitiesEnabled = true
        sessionController.handleLiveActivitiesSettingChanged(true)
        let resumedOnReenable = await waitUntil { driver.hasAnyActiveActivities }
        #expect(resumedOnReenable)

        // Clear work -> ends cleanly
        coord.isGenerating = false
        _ = await waitUntil { !driver.hasAnyActiveActivities }
        sessionController.handleScenePhaseChange(.inactive)
    }

    // MARK: 2. AccountHubView, TargetsSheetView, SettingsSheetView & SessionSidebarView

    @MainActor
    @Test("AccountHubView, TargetsSheetView, SettingsSheetView & SessionSidebarView extracted actions and menus")
    func accountTargetsSettingsAndSidebarActions() async throws {
        let coord = makeCoordinator(scene: .canvasStreamingTools)
        let box = CloudSandboxSummary(id: "sb-1", name: "dev-box", state: "running", size: "small", image: "ubuntu")
        let stoppedBox = CloudSandboxSummary(id: "sb-2", name: "idle-box", state: "stopped", size: "small", image: "ubuntu")
        coord.cloudSandboxes = [box, stoppedBox]
        coord.pairedHarnesses = [
            PairedHarnessStatus(id: "h-1", displayName: "Mac Studio", isOnline: true, connectionLabel: "LAN")
        ]
        let session = coord.sessions.first ?? ConversationSession(title: "Alpha", messages: [ChatMessage(role: .user, text: "Hello")])
        coord.sessions = [session]

        // AccountHubView across signedIn (with balance), authorizing, and signedOut + auth modals & confirmation actions
        coord.cloudAuthState = .signedIn(email: "dev@zdr.sh", accountName: "Dev Team", balanceEur: 12.50)
        coord.accountBalanceEur = 12.50
        let accountView = AccountHubView(coordinator: coord, onOpenTargets: {})
        renderInLiveWindow(VStack {
            NavigationStack { accountView }
            accountView.authModalSheetView(for: .deviceLogin)
            accountView.authModalSheetView(for: .apiKey)
            accountView.signOutConfirmationActions
        })
        coord.cloudAuthState = .authorizing(userCode: "WXYZ-1234", verificationURL: URL(string: "https://zdr.sh/device")!, expiresAt: Date().addingTimeInterval(300))
        renderInLiveWindow(NavigationStack { accountView })
        coord.cloudAuthState = .signedOut
        renderInLiveWindow(NavigationStack { accountView })
        accountView.performRequestSignOut()
        accountView.performConfirmSignOut()
        accountView.performOpenDeviceLogin()
        accountView.performOpenAPIKeyModal()
        accountView.performCancelDeviceLogin()
        await accountView.performRefresh()
        accountView.copyDeviceCode("ABCD-1234", resetDelay: .milliseconds(10))
        try? await Task.sleep(nanoseconds: 25_000_000)

        let accountSheet = AccountHubSheetView(coordinator: coord, onOpenTargets: {})
        renderInLiveWindow(accountSheet)

        // TargetsSheetView
        var transitionedTo: ActiveCoordinatorSheet?
        let targetsView = TargetsSheetView(coordinator: coord) { next in
            transitionedTo = next
        }
        renderInLiveWindow(targetsView)
        renderInLiveWindow(VStack {
            targetsView.sandboxContextMenuContent(for: box, canSnapshotOrFork: true)
            targetsView.sandboxContextMenuContent(for: stoppedBox, canSnapshotOrFork: false)
            targetsView.reasoningEffortMenuContent(supportedEfforts: [.low, .medium, .high], currentEffort: .medium)
            targetsView.stopSandboxDialogActions(for: box)
            targetsView.deleteSandboxDialogActions(for: box)
        })
        targetsView.openCreateSandboxSheet()
        targetsView.performDismiss()
        targetsView.performOpenPairingFromBottomBar()
        #expect(transitionedTo == .pairing)
        targetsView.performOpenSandboxDetail(box.id)
        targetsView.performSandboxLifecycle(box.id, action: .suspend)
        targetsView.performRequestStopSandbox(box)
        targetsView.performConfirmStopSandbox(box)
        targetsView.performCancelStopSandbox()
        targetsView.performRequestDeleteSandbox(box)
        targetsView.performConfirmDeleteSandbox(box)
        targetsView.performCancelDeleteSandbox()
        targetsView.performTriggerSnapshot(box)
        targetsView.performTriggerFork(box)
        targetsView.performSelectHarness("h-1")
        await targetsView.performSnapshotSandbox(box)
        await targetsView.performForkSandbox(box)
        await targetsView.performDeleteSandbox(box)

        // SettingsSheetView (including system Live Activities disabled notice, menus, auth modals & CloudModelPickerView!)
        coord.liveActivitiesEnabled = true
        let settingsView = SettingsSheetView(
            coordinator: coord,
            areSystemLiveActivitiesEnabledProvider: { false },
            onRequestSheetTransition: { transitionedTo = $0 }
        )
        renderInLiveWindow(settingsView)
        renderInLiveWindow(VStack {
            settingsView.voiceLanguageMenuContent()
            settingsView.historyPolicyMenuContent
            settingsView.reasoningEffortMenuContent(supportedEfforts: [.low, .medium, .high], currentEffort: .medium)
            settingsView.authModalSheetView(for: .deviceLogin)
            settingsView.authModalSheetView(for: .apiKey)
        })
        let modelPicker = CloudModelPickerView(coordinator: coord)
        renderInLiveWindow(VStack {
            NavigationStack { modelPicker }
            modelPicker.reasoningEffortMenuContent(supportedEfforts: [.low, .medium, .high], currentEffort: .high)
        })
        #expect(!settingsView.historyDowngradeDialogTitle.isEmpty)
        for policy in SessionHistoryPolicy.allCases {
            #expect(!settingsView.historyDowngradeConfirmLabel(for: policy).isEmpty)
        }
        settingsView.performSelectHistoryPolicy(.autoBurn24Hours)
        settingsView.performSelectHistoryPolicy(.encryptedOnDevice)
        settingsView.performConfirmBurnLocalData()
        settingsView.performConfirmSignOut()
        settingsView.performConfirmRevokeHarness()
        settingsView.performCancelRevokeHarness()
        settingsView.performConfirmHistoryDowngrade(.ephemeralRAMOnly)
        settingsView.performCancelHistoryDowngrade()
        settingsView.performOpenTargetsFromAccountHub()
        settingsView.performCancelDeviceLogin()
        settingsView.performOpenDeviceLoginModal()
        settingsView.performOpenAPIKeyModal()
        settingsView.performOpenPairNewDevice()
        settingsView.performSelectVoiceLanguage(.fixed("en-US"))
        settingsView.performSelectVoiceLanguage(.automatic)
        var openedSettingsURLs: [URL] = []
        settingsView.performOpenSystemAppSettings(urlOpener: { openedSettingsURLs.append($0) })
        settingsView.performOpenExternalLink("https://zdr.sh/privacy", urlOpener: { openedSettingsURLs.append($0) })
        settingsView.performUpdatesStatusAction(urlOpener: { openedSettingsURLs.append($0) })
        #expect(openedSettingsURLs.count >= 2)

        // SessionSidebarView
        let remoteSummary = SessionSummaryView(
            id: "rem-1",
            title: "Remote",
            cwd: "/tmp",
            model: "gpt-5",
            effort: .medium,
            executionMode: .build,
            permissionMode: .workspaceWrite,
            messageCount: 1,
            totalTokens: 10,
            costEur: 0,
            savedEur: 0,
            hasPendingApproval: false,
            activeInMemory: true,
            createdAtMs: 1,
            isPinned: false
        )
        let sidebarView = SessionSidebarView(
            coordinator: coord,
            onClose: {},
            onSelectSession: { _ in },
            onSelectRemoteSession: { _ in },
            onNewSession: {},
            onOpenSettings: {},
            onOpenSignIn: {},
            onOpenAccount: {},
            onCloseDragChanged: { _ in },
            onCloseDragEnded: { _, _ in }
        )
        renderInLiveWindow(sidebarView)
        renderInLiveWindow(VStack {
            sidebarView.sessionContextMenuContent(for: session)
            sidebarView.deleteSessionDialogActions(for: session)
            sidebarView.deleteRemoteSessionDialogActions(for: remoteSummary)
            sidebarView.renameSessionAlertActions(for: session)
            sidebarView.renameRemoteSessionAlertActions(for: remoteSummary)
        })
        let sidebarWithoutAccount = SessionSidebarView(
            coordinator: coord,
            onClose: {},
            onSelectSession: { _ in },
            onSelectRemoteSession: { _ in },
            onNewSession: {},
            onOpenSettings: {},
            onOpenSignIn: {},
            onOpenAccount: nil,
            onCloseDragChanged: { _ in },
            onCloseDragEnded: { _, _ in }
        )
        sidebarWithoutAccount.performAccountRowTap()
        sidebarView.performChromeCloseDragChanged(translation: CGSize(width: -40, height: 2))
        sidebarView.performChromeCloseDragEnded(translationX: -120, predictedX: -200)
        sidebarView.performConfirmBurnAllSessions()
        sidebarView.performConfirmDeleteSession(session)
        sidebarView.performCancelDeleteSession()
        sidebarView.performConfirmDeleteRemoteSession(remoteSummary)
        sidebarView.performCancelDeleteRemoteSession()
        sidebarView.performConfirmRenameSession(session)
        sidebarView.performCancelRenameSession()
        sidebarView.performConfirmRenameRemoteSession(remoteSummary)
        sidebarView.performCancelRenameRemoteSession()
        sidebarView.performTogglePinSession(session)
        sidebarView.performBeginRenameSession(session)
        sidebarView.performRequestDeleteSession(session)
        sidebarView.performClearSearch()
        sidebarView.performAccountRowTap()
        sidebarView.performRequestBurnAll()
    }

    // MARK: 3. RootAgentView & All Isolated Leaf Views

    @MainActor
    @Test("RootAgentView, TopBar, Composer, ConversationStream, MessageRows, ControlChrome, PlanStrip & EmptyCanvas actions")
    func rootAgentViewAndLeavesActions() async throws {
        let coord = makeCoordinator(scene: .canvasStreamingTools)
        let canvasState = RootCanvasUIState(deviceActionExecutor: B19MockDeviceActionExecutor())
        canvasState.updateHasMessages(true)
        canvasState.updateHasSessionChanges(true)

        let rootView = RootAgentView(coordinator: coord)
        renderInLiveWindow(rootView)

        let sess = coord.sessions.first ?? ConversationSession(title: "Test")
        let remoteSummary = SessionSummaryView(
            id: "rem-2",
            title: "Remote",
            cwd: "/tmp",
            model: "gpt-5",
            effort: .medium,
            executionMode: .build,
            permissionMode: .workspaceWrite,
            messageCount: 1,
            totalTokens: 10,
            costEur: 0,
            savedEur: 0,
            hasPendingApproval: false,
            activeInMemory: true,
            createdAtMs: 1,
            isPinned: false
        )
        rootView.openSidebar()
        rootView.handleSidebarCloseDragChanged(translationX: -20, sidebarWidth: 320)
        rootView.handleScrimCloseDragChanged(translation: CGSize(width: -40, height: 2), sidebarWidth: 320)
        rootView.finishCloseDrag(translationX: -180, predictedX: -220, width: 320)
        rootView.handleSidebarSelectSession(sess)
        rootView.handleSidebarSelectRemoteSession(remoteSummary)
        rootView.handleSidebarNewSession()
        rootView.handleSidebarOpenSettings()
        rootView.handleSidebarOpenSignIn()
        rootView.handleSidebarOpenAccount()
        var openedRootURLs: [URL] = []
        if let validated = SafeURLValidator.validateExternalLink("https://zdr.sh") {
            rootView.handleOpenExternalLink(validated, urlOpener: { openedRootURLs.append($0) })
        }
        #expect(openedRootURLs.count == 1)
        rootView.handleCancelExternalLink()
        rootView.handleKeyboardNewConversation()
        rootView.handleKeyboardOpenTargets()
        rootView.handleKeyboardFindInConversation()
        rootView.handleKeyboardOpenSettings()
        rootView.handleKeyboardToggleSessions()
        rootView.handleDismissComposerFocus()
        rootView.handleOpenDeviceLoginFromComposer()
        rootView.handleRegenerateLightboxImage(
            LightboxImagePayload(
                id: "lb-1",
                prompt: "Cat",
                styleLabel: "Sketch",
                imageData: samplePNGData(),
                messageID: "m1",
                imageItemID: "img1"
            )
        )
        rootView.handleSheetDismissed()
        rootView.handleActiveSheetChange(oldSheet: .pairing, newSheet: nil)

        // importPickedPhotoPayloads on isolated coordinator: empty, full failure, partial failure, full success
        let photoCoord = makeCoordinator()
        let png = samplePNGData()
        await RootAgentView.importPickedPhotoPayloads([Int](), loadData: { _ in nil }, into: photoCoord)
        await RootAgentView.importPickedPhotoPayloads([1], loadData: { _ in throw URLError(.cannotOpenFile) }, into: photoCoord)
        #expect(photoCoord.bannerError?.message == "Could not load the selected photo.")
        photoCoord.bannerError = nil
        await RootAgentView.importPickedPhotoPayloads([1, 2], loadData: { $0 == 1 ? png : nil }, into: photoCoord)
        #expect(photoCoord.bannerError?.message == "Some selected photos could not be loaded.")
        photoCoord.clearPhotos()
        photoCoord.bannerError = nil

        // IsolatedTopBarView
        coord.activeTarget = .cloudSandbox(id: "sb-1", name: "dev-box")
        let topBar = IsolatedTopBarView(
            coordinator: coord,
            canvasState: canvasState,
            onOpenSidebar: {},
            onSelectTarget: {},
            onNewSession: {}
        )
        renderInLiveWindow(VStack {
            topBar
            topBar.targetSelectorContextMenuContent
        })
        topBar.handleOpenSandboxDetail("sb-1")
        topBar.handleRequestFindInConversation()
        topBar.handleOpenSessionChanges()
        topBar.handleSelectTargetFromMenu()

        // IsolatedComposerBarView
        @FocusState var dummyFocus: Bool
        let composer = IsolatedComposerBarView(
            coordinator: coord,
            canvasState: canvasState,
            isComposerFocused: $dummyFocus,
            onOpenDeviceLogin: {},
            onOpenTargetSwitcher: {}
        )
        // Render composer with attachmentNotice and test 4-photo-limit banners + active dictation send
        canvasState.attachmentNotice = "Extracted text from notes.txt"
        renderInLiveWindow(VStack {
            composer
            composer.composerAttachMenuContent
            composer.reasoningEffortMenuContent(efforts: [.low, .medium, .high])
            composer.imageStyleMenuContent
            composer.slashBurnDialogActions
        })
        for i in 1...4 {
            coord.addPhoto(filename: "p\(i).jpg", jpegData: png)
        }
        composer.handleCapturedCameraPhoto(png)
        composer.handleAttachPhotoFromMenu()
        composer.handleTakePhotoFromMenu()
        #expect(coord.bannerError != nil)
        coord.clearPhotos()
        coord.bannerError = nil
        coord.isDictating = true
        coord.composerDraft = "Dictated prompt"
        composer.handleSendDictatedContent()
        coord.isDictating = false
        composer.handleOpenAppSettings(urlOpener: { openedRootURLs.append($0) })
        composer.handleDismissDictationError()
        composer.handleCancelPlanFeedback()
        composer.handleSwitchFromTextOnlyVisionWarning()
        composer.handleDismissAttachmentNotice()
        composer.handleExecuteSlashCommand(
            ZDRSlashCommandItem(id: "new", command: "/new", title: "New chat", subtitle: "Start fresh", systemImage: "square.and.pencil")
        )
        composer.handleSelectWorkspaceFile(ZDRWorkspaceFileItem(path: "Sources/App.swift", isDirectory: false))
        composer.handleCapturedCameraPhoto(png)
        composer.handleCancelCameraCapture()
        composer.handleConfirmSlashBurn()
        composer.handleRemoveAttachment("a.txt")
        composer.handleBannerSignIn()
        composer.handleBannerRetryConnection()
        composer.handleBannerRetryLastTurn()
        composer.handleDismissBanner()
        composer.handleOpenBannerURL(URL(string: "https://zdr.sh")!, urlOpener: { openedRootURLs.append($0) })
        composer.handleSelectImageStyle(.sketch)
        composer.handleExitImageMode()
        composer.handleCancelEditingMessage()
        if let firstPhoto = coord.pendingPhotos.first {
            composer.handleRemovePendingPhoto(firstPhoto.id)
        }
        composer.handleToggleDictationPause()
        composer.handleDiscardDictation()
        canvasState.isDraftingPlanFeedback = true
        coord.composerDraft = "Please split step 2"
        composer.handleSendDictatedContent()
        canvasState.isDraftingPlanFeedback = false
        composer.handleSendDictatedContent()
        composer.handleStopDictation()
        composer.handleStartVoiceDictation()
        composer.handleToggleImageCreationModeFromMenu()
        composer.handleToggleImageCreationModeFromMenu()
        composer.handleTakePhotoFromMenu()
        composer.handleAttachPhotoFromMenu()
        composer.handleAttachFileFromMenu()
        composer.handleFindInChatFromMenu()
        composer.handleToggleExecutionModeFromMenu()
        composer.handleSelectReasoningEffortFromMenu(.high)
        composer.handleClearAllAttachmentsFromMenu()
        composer.handleStopGenerating()
        canvasState.isDraftingPlanFeedback = true
        coord.composerDraft = "Adjust plan"
        composer.handleSubmitComposerContent()
        canvasState.isDraftingPlanFeedback = false
        coord.composerDraft = "Regular draft"
        composer.handleSubmitComposerContent()

        // LiveDictationWaveformLeaf
        let leaf = LiveDictationWaveformLeaf(
            coordinator: coord,
            canSend: true,
            onTogglePause: {},
            onDiscard: {},
            onSend: {},
            onStop: {}
        )
        renderInLiveWindow(leaf)
        leaf.handleSelectVoiceLanguage("en-US")
        leaf.handleSelectVoiceLanguage("auto")

        // IsolatedConversationStreamView
        let streamView = IsolatedConversationStreamView(
            coordinator: coord,
            canvasState: canvasState,
            isComposerFocused: $dummyFocus
        )
        renderInLiveWindow(streamView)
        streamView.handleOpenUpdateURL(URL(string: "https://zdr.sh")!, urlOpener: { openedRootURLs.append($0) })
        streamView.handleDismissUpdateBanner()
        streamView.handleRestoreApprovalFromOverlay()
        streamView.handleScrollToBottomFromOverlay()
        streamView.handleCloseFindBar()

        // ConversationMessageRowView & LiveStreamingMessageRow
        let actions = ConversationRowActionHandler(
            coordinator: coord,
            canvasState: canvasState,
            photoSaver: { _ in .saved }
        )
        let proposal = ZDRDeviceActionProposal(id: "p1", kind: .reminder, title: "Test reminder")
        actions.triggerDeviceAction(proposal, messageID: "m1")

        let genItem = GeneratedImageItem(prompt: "Bridge", style: .sketch, pngData: png, isGenerating: false)
        let msg = ChatMessage(role: .assistant, text: "Hello", generatedImages: [genItem])
        let rowView = ConversationMessageRowView(
            message: msg,
            actions: actions,
            isActiveFindMatch: false,
            findHighlightQuery: nil,
            isBeingEdited: false,
            isCopied: false,
            canRegenerate: true,
            canEditUserMessage: true,
            modelLabel: "ZDR",
            deviceActionStates: [:],
            animateEntrance: false,
            reduceMotion: true
        )
        renderInLiveWindow(VStack {
            rowView
            rowView.userMessageContextMenuContent
            rowView.assistantContextMenuContent(sharePayloadText: "Hello")
        })
        _ = await rowView.handleSaveGeneratedImage(genItem)
        rowView.handleCopyGeneratedImage(genItem)
        rowView.handleOpenDeviceActionSettings(urlOpener: { openedRootURLs.append($0) })

        let liveRow = LiveStreamingMessageRow(
            coordinator: coord,
            message: msg,
            draft: coord.streamingDraft,
            actions: actions,
            isActiveFindMatch: false,
            findHighlightQuery: nil,
            onFirstToken: { _ in }
        )
        renderInLiveWindow(liveRow)
        _ = await liveRow.handleSaveGeneratedImage(genItem)
        liveRow.handleCopyGeneratedImage(genItem)

        // IsolatedAgentControlChromeView, IsolatedPlanTasksStripView, IsolatedEmptyCanvasView, FullScreenDiffSheet
        let controlChrome = IsolatedAgentControlChromeView(coordinator: coord, canvasState: canvasState)
        renderInLiveWindow(controlChrome)
        controlChrome.handleSelectExecutionMode(.plan)
        controlChrome.handleSelectPermissionMode(.readOnly)
        controlChrome.handleTapChanges()
        controlChrome.handlePrimarySandboxAction(id: "sb-1", sandboxState: .stopped)
        controlChrome.handleStopSandbox(id: "sb-1")
        controlChrome.handleManageSandbox(id: "sb-1")

        let planStrip = IsolatedPlanTasksStripView(coordinator: coord, canvasState: canvasState, onFocusComposer: {})
        renderInLiveWindow(planStrip)
        planStrip.handleApprovePlan()
        planStrip.handleRequestPlanChanges()

        let emptyCanvas = IsolatedEmptyCanvasView(
            coordinator: coord,
            canvasState: canvasState,
            isComposerFocused: $dummyFocus,
            onSendHaptic: {},
            onSelectionHaptic: {}
        )
        renderInLiveWindow(emptyCanvas)
        emptyCanvas.handleOpenSignIn()
        emptyCanvas.handlePairLocalComputer()
        emptyCanvas.handleDismissEmptyFocus()
        emptyCanvas.handleSelectStarterCard(
            IsolatedEmptyCanvasView.StarterCardItem(
                id: "c1",
                systemImage: "wand.and.stars",
                title: "Pic",
                subtitle: "Sub",
                prompt: "",
                activatesImageCreation: true
            )
        )
        emptyCanvas.handleSelectStarterCard(
            IsolatedEmptyCanvasView.StarterCardItem(
                id: "c2",
                systemImage: "terminal",
                title: "Prompt",
                subtitle: "Sub",
                prompt: "Hello"
            )
        )

        let diffSheet = FullScreenDiffSheet(
            payload: ExpandedDiffPayload(filePath: "A.swift", unifiedDiff: "+hi\n-lo", addedLines: 1, removedLines: 1)
        )
        renderInLiveWindow(diffSheet)
        diffSheet.handleClose()

        // ZDRCameraCaptureSheet coordinator
        var cancelled = false
        let camSheet = ZDRCameraCaptureSheet(onCaptureJPEGData: { _ in }, onCancel: { cancelled = true })
        let camCoord = camSheet.makeCoordinator()
        camCoord.imagePickerControllerDidCancel(UIImagePickerController())
        #expect(cancelled)
        camCoord.imagePickerController(UIImagePickerController(), didFinishPickingMediaWithInfo: [:])
    }

    // MARK: 4. CloudSandboxDetailSheetView & All Subviews

    @MainActor
    @Test("CloudSandboxDetailSheetView and subview extracted actions, menus & dialogs")
    func cloudSandboxDetailAndSubviewActions() async throws {
        let coord = makeCoordinator()
        let box = CloudSandboxSummary(id: "sb-det", name: "dev-box", state: "running", size: "small", image: "ubuntu")
        coord.cloudSandboxes = [box]
        let snap = CloudSandboxSnapshot(id: "sn-1", name: "snap-1", gallery: false, createdAt: "", sourceBox: "dev-box")
        coord.cloudSandboxSnapshots = [snap]

        let detailView = CloudSandboxDetailSheetView(coordinator: coord, boxID: box.id)
        renderInLiveWindow(VStack {
            detailView
            detailView.resizeConfirmationDialogActions(for: .m)
            detailView.deleteConfirmationDialogActions
            detailView.forkedAlertActions(for: box)
        })
        detailView.handleClose()
        _ = try? await detailView.handleRenameSave(boxID: box.id, newName: "dev-box-2")
        detailView.handleConfirmResize(to: .m)
        detailView.handleCancelResize()
        detailView.handleConfirmDelete()
        detailView.handleSwitchToForked(box)
        detailView.handleKeepCurrentAfterFork()
        detailView.handleTriggerLifecycle(.suspend)
        detailView.handleSetKeepAwake(true)
        detailView.handleSetAutoSleepSeconds(900)
        detailView.handleSetWakeOnStopped(true)
        detailView.handleForkSandbox()

        let renameSheet = SandboxRenameSheet(currentName: "dev-box") { _ in box }
        renderInLiveWindow(renameSheet)
        renameSheet.handleSaveRename()

        let shellView = SandboxShellSubView(coordinator: coord, boxID: box.id)
        renderInLiveWindow(NavigationStack { shellView })
        shellView.handleToggleRunOrStop()

        let filesView = SandboxFilesSubView(coordinator: coord, boxID: box.id)
        renderInLiveWindow(NavigationStack { filesView })
        filesView.handleNavigateBreadcrumb("/workspace/src")
        filesView.handleOpenDirectoryEntry("/workspace")
        try? await filesView.handleCreateNewFile(name: "note.txt", content: "hi")

        let editorView = SandboxFileEditorSubView(
            coordinator: coord,
            boxID: box.id,
            filePath: "/workspace/note.txt",
            initialReadResult: CloudSandboxFileReadResult(content: "hello", totalBytes: 5, isTruncated: false, isBinary: false)
        )
        renderInLiveWindow(VStack {
            NavigationStack { editorView }
            editorView.discardDialogActions
        })
        editorView.handleRequestDiscardBack()
        editorView.handleSaveFile()
        editorView.handleConfirmDiscardChanges()

        let newFileSheet = SandboxNewFileSheet(directory: "/workspace") { _, _ in }
        renderInLiveWindow(newFileSheet)
        newFileSheet.handleCreateFile()

        let snapsView = SandboxSnapshotsSubView(coordinator: coord, boxID: box.id, boxName: box.name)
        renderInLiveWindow(VStack {
            NavigationStack { snapsView }
            snapsView.renameSnapshotAlertActions(for: snap)
            snapsView.snapshotMenuContent(for: snap, allowMutate: true)
        })
        snapsView.handleBeginRenameSnapshot(snap)
        snapsView.handleSaveRenamedSnapshot(snap)
        snapsView.handleDeleteSnapshot(snap)

        let portsView = SandboxPortsSubView(
            coordinator: coord,
            boxID: box.id,
            initialPorts: [CloudSandboxPort(port: 8080, url: "https://zdr.sh", access: .public)]
        )
        renderInLiveWindow(NavigationStack { portsView })
        var openedPortURLs: [URL] = []
        portsView.handleOpenPublicPortURL(URL(string: "https://zdr.sh")!, urlOpener: { openedPortURLs.append($0) })
        #expect(openedPortURLs.count == 1)
        portsView.handleDeletePort(8080)

        let exposeSheet = SandboxExposePortSheet { _, _ in }
        renderInLiveWindow(exposeSheet)
        exposeSheet.handleSubmitExposePort()
    }

    // MARK: 5. Onboarding, HostedAgent (Dictation + Morphing Composer), DeviceLogin, Pairing, Approval, Lightbox, CreateSandbox, UpdateGate, SessionChanges

    @MainActor
    @Test("Onboarding, HostedAgent dictation & morphing composer, DeviceLogin, Pairing, Approval, Lightbox, CreateSandbox, UpdateGate & SessionChanges actions")
    func remainingFeatureViewsActions() async throws {
        let coord = makeCoordinator(scene: .canvasStreamingTools)

        // OnboardingSetupView
        let onboarding = OnboardingSetupView(coordinator: coord, onPairComputer: {}, onComplete: {})
        renderInLiveWindow(VStack {
            onboarding
            onboarding.readyModelMenuContent
        })
        onboarding.handleSignedInContinue()
        onboarding.handlePairComputerTap()
        onboarding.handleRequestNewCode()
        onboarding.handleCopyAndOpenVerification(userCode: "ABCD-1234", verificationURL: URL(string: "https://zdr.sh")!)
        onboarding.handleCopyUserCode("ABCD-1234")
        onboarding.handleCancelDeviceLogin()
        onboarding.handleStartDeviceLoginFromChoices()
        onboarding.handleToggleInlineAPIKey()
        onboarding.handleToggleInlineAPIKey()
        onboarding.handleSubmitAPIKey()
        onboarding.handlePasteAPIKey()
        onboarding.handleVerifyAPIKeyTap()
        onboarding.handleContinueWithoutSignIn()
        onboarding.handleSelectReadyModel(coord.selectedModelID)
        onboarding.handleSetFaceID(false)
        onboarding.handleGoToConnect()
        onboarding.handleSkipToApp()

        // HostedAgentView + HostedAgentVoiceDictationController pause/resume/discard/send/language + morphing composer
        let haSuite = "sh.zdr.b19.ha.\(UUID().uuidString)"
        let haDefaults = UserDefaults(suiteName: haSuite)!
        defer { haDefaults.removePersistentDomain(forName: haSuite) }

        let store = HostedAgentStore(transport: B19AppMockHostedTransport(), notifier: NoOpHostedAgentNotifier())
        await store.refreshAll()
        let dictation = HostedAgentVoiceDictationController(
            engine: B19AppMockVoiceEngine(),
            userDefaults: haDefaults,
            candidatesProvider: { _ in [Locale(identifier: "en-US"), Locale(identifier: "it-IT")] }
        )
        dictation.loadAvailableVoiceLanguagesIfNeeded()
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(!dictation.languageBadgeLabel.isEmpty)
        dictation.toggle(into: store)
        let startedDictation = await waitUntil { dictation.isDictating && store.draft.contains("Ciao") }
        #expect(startedDictation)
        dictation.togglePause(into: store)
        let pausedDictation = await waitUntil { dictation.isPaused && !dictation.isDictating }
        #expect(pausedDictation)
        #expect(store.draft.contains("Ciao"))
        dictation.resume(into: store)
        let resumedDictation = await waitUntil { dictation.isDictating && !dictation.isPaused }
        #expect(resumedDictation)
        dictation.setLanguage(.fixed("it-IT"), into: store)
        dictation.setLanguage(.automatic, into: store)
        await dictation.sendDictatedDraft(into: store)
        #expect(!dictation.isDictating && !dictation.isPaused)
        dictation.discard(into: store)

        let haView = HostedAgentView(
            store: store,
            onRequestSignIn: {},
            disableKeyboardLearning: true,
            initialSystemNotificationAuth: .denied,
            initialDictation: dictation
        )
        // Render both empty composer (micButton) and populated composer (appendMicButton + sendButton)
        store.draft = ""
        renderInLiveWindow(NavigationStack { haView })
        store.draft = "Check build"
        renderInLiveWindow(VStack {
            NavigationStack { haView }
            haView.rebuildConfirmationActions
            haView.deleteConfirmationActions
        })
        var openedFeatureURLs: [URL] = []
        haView.openValidatedExternalURL(URL(string: "https://zdr.sh")!, urlOpener: { openedFeatureURLs.append($0) })
        haView.openValidatedExternalURL(URL(string: "http://insecure.example.com")!, urlOpener: { openedFeatureURLs.append($0) })
        haView.handleOpenAppSettings(urlOpener: { openedFeatureURLs.append($0) })
        haView.handleDismissDictationError()
        haView.handleSelectVoiceLanguage("it-IT")
        haView.handleSelectVoiceLanguage("auto")
        haView.handleToggleDictationPause()
        haView.handleDiscardDictation()
        haView.handleSendDictatedDraft()
        haView.handleStopDictation()
        haView.handleToggleDictation()
        haView.handlePrimaryComposerAction()
        haView.handleRetryFailedMessage("Retry me")
        haView.handleConfirmRebuild()
        haView.handleConfirmDelete()
        haView.handleStopActiveRun()
        haView.handleRefreshAll()
        haView.handleSetPaused(true)

        let createView = HostedAgentCreateView(isWorking: false) { _, _ in }
        renderInLiveWindow(createView)
        createView.handleCreate()

        let approvalObj = HostedAgentApproval(
            id: "ap-1",
            runID: "r1",
            tool: "shell",
            effect: "write",
            summary: "Run migration",
            command: "migrate",
            state: .pending
        )
        var decided: HostedAgentApprovalDecision?
        let approvalRow = HostedAgentApprovalRow(approval: approvalObj, isResolving: false) { decided = $0 }
        renderInLiveWindow(approvalRow)
        approvalRow.handleAllowDecision()
        #expect(decided == .allow)
        approvalRow.handleDenyDecision()
        #expect(decided == .deny)

        let haMsg = HostedAgentMessage(id: "m1", role: .assistant, text: "Answer", state: .completed)
        let msgRow = HostedAgentMessageRow(message: haMsg, onOpenSafeURL: { _ in }, onRetry: nil)
        renderInLiveWindow(VStack {
            msgRow
            msgRow.userMessageContextMenu
            msgRow.assistantMessageContextMenu
        })
        msgRow.handleCopyText()

        let runsView = HostedAgentRunsView(store: store)
        renderInLiveWindow(NavigationStack { runsView })
        runsView.handleStopRunFromList()
        await runsView.handleRefreshRuns()

        // DeviceLoginSheetView & ManualAPIKeySheetView
        let deviceLogin = DeviceLoginSheetView(coordinator: coord)
        renderInLiveWindow(deviceLogin)
        deviceLogin.handleStartSignIn()
        deviceLogin.handleOpenManualAPIKey()
        deviceLogin.handleCopyAndOpenBrowser(userCode: "WXYZ-9999", verificationURL: URL(string: "https://zdr.sh")!)
        deviceLogin.handleCancelSignIn()
        deviceLogin.handleDismissSheet()
        deviceLogin.handleAuthStateChange(.signedOut)

        let manualKey = ManualAPIKeySheetView(coordinator: coord, initialAPIKey: "zdr_test_key")
        renderInLiveWindow(manualKey)
        manualKey.handleAPIKeyEdited()
        manualKey.handlePasteFromClipboard(readPasteboard: { "zdr_pasted_key" })
        manualKey.handlePasteFromClipboard(readPasteboard: { () -> String? in nil })
        manualKey.handleSubmitKeyField()
        await manualKey.saveKey()
        manualKey.handleScenePhaseChange(.background)

        // PairingSheetView & PairingVerificationBodyView
        coord.pairingState = .manualEntry
        let pairingView = PairingSheetView(coordinator: coord)
        renderInLiveWindow(pairingView)
        pairingView.copyPairCommand()
        pairingView.handleOpenAppSettings(urlOpener: { openedFeatureURLs.append($0) })
        pairingView.handleManualCodeChanged()
        pairingView.handlePastePairingURI(readPasteboard: { "zdr://pair/v1?bad=1" })
        pairingView.handlePastePairingURI(readPasteboard: { () -> String? in nil })
        await pairingView.handleSubmitManualPairingURI()
        coord.pairingState = .scanning
        renderInLiveWindow(pairingView)

        let pendingVerify = PendingPairingVerification(
            harnessID: "h-verify-1",
            displayName: "Mac",
            verificationCode: "123 456",
            connectionLabel: "LAN",
            expiresAt: Date().addingTimeInterval(60)
        )
        let verifyBody = PairingVerificationBodyView(coordinator: coord, pending: pendingVerify)
        renderInLiveWindow(verifyBody)
        verifyBody.handleScanNewCode()
        verifyBody.handleConfirmPairing()
        verifyBody.handleMismatchCancel()

        // ApprovalSheetView
        let challenge = ApprovalChallenge(
            challengeID: "c1",
            sessionID: "s1",
            toolCallID: "t1",
            toolName: "read_file",
            consequenceHeadline: "Read file",
            commandPreview: "git status",
            cwd: "/workspace",
            riskTier: .medium,
            sandboxKind: .seatbeltOrLandlock,
            argsBlake3: String(repeating: "0", count: 64),
            issuedAtMs: 0,
            expiresAtMs: Int64(Date().addingTimeInterval(120).timeIntervalSince1970 * 1000),
            minHoldMs: 0,
            macHex: String(repeating: "0", count: 64)
        )
        coord.pendingApproval = challenge
        let approvalView = ApprovalSheetView(coordinator: coord)
        renderInLiveWindow(VStack {
            approvalView
            approvalView.sessionRuleMenuContent(for: challenge)
        })
        approvalView.handleCopyCommand("git status")
        approvalView.handleDenyApproval()
        approvalView.handleAllowOnceApproval()

        // ImageLightboxView
        var didRegen = false
        let lightbox = ImageLightboxView(
            payload: LightboxImagePayload(id: "lb-2", prompt: "Sky", styleLabel: "Sketch", imageData: samplePNGData(), messageID: "m1", imageItemID: "i1"),
            isGenerating: false,
            onRegenerate: { didRegen = true },
            photoSaver: { _ in .saved }
        )
        renderInLiveWindow(lightbox)
        lightbox.handleOpenAppSettings(urlOpener: { openedFeatureURLs.append($0) })
        lightbox.handleSaveToPhotos()
        lightbox.handleMagnifyEnded(2.0, containerSize: CGSize(width: 300, height: 400))
        lightbox.handleRegenerate()
        #expect(didRegen)

        // CreateCloudSandboxSheetView
        let createSandbox = CreateCloudSandboxSheetView(coordinator: coord)
        renderInLiveWindow(createSandbox)
        createSandbox.handleSubmitCreate()

        // AppUpdateRequiredView
        let updateGate = AppUpdateRequiredView(coordinator: coord)
        renderInLiveWindow(VStack {
            updateGate
            updateGate.burnConfirmationDialogActions
        })
        #expect(!updateGate.updateURL.absoluteString.isEmpty)
        updateGate.handleOpenUpdateURL(urlOpener: { openedFeatureURLs.append($0) })
        #expect(openedFeatureURLs.count >= 5)
        updateGate.handleConfirmBurnAllLocalData()

        // SessionChangesSheetView
        let cp = CheckpointInfo(id: "cp-1", label: "Before edit", createdAtMs: Int64(Date().timeIntervalSince1970 * 1000))
        coord.checkpoints = [cp]
        let changesSheet = SessionChangesSheetView(coordinator: coord)
        renderInLiveWindow(VStack {
            changesSheet
            changesSheet.rewindConfirmationActions(for: cp)
        })
        changesSheet.handleRequestRewind(cp)
        changesSheet.handleCancelRewind()
        changesSheet.handleConfirmRewind(cp)
        await changesSheet.performRewind(to: cp)

        // PrivacyOverlayWindow presentations
        #expect(UnlockBiometryPresentation.presentation(for: .faceID).systemImage == "faceid")
        #expect(UnlockBiometryPresentation.presentation(for: .touchID).systemImage == "touchid")
        #expect(UnlockBiometryPresentation.presentation(for: .opticID).systemImage == "opticid")
        #expect(UnlockBiometryPresentation.presentation(for: .none).systemImage == "lock.open.fill")
        _ = UnlockBiometryPresentation.current()
    }

    // MARK: 6. SystemEventKitActionStore & ZDRDeviceAttachmentExtractor Edge Cases

    @Test("SystemEventKitActionStore saveReminder & saveCalendarEvent paths with mock EKEventStore")
    func systemEventKitActionStorePaths() throws {
        let mockStore = B19MockEKEventStore()
        let actionStore = SystemEventKitActionStore(eventStore: mockStore)

        _ = actionStore.reminderAuthorizationStatus()
        _ = actionStore.eventAuthorizationStatus()

        let remReq = ZDRReminderSaveRequest(title: "Ship", notes: "Check tests", dueDate: Date().addingTimeInterval(3600))
        let evtReq = ZDRCalendarEventSaveRequest(title: "Sync", notes: "Notes", startDate: Date(), endDate: Date().addingTimeInterval(1800))

        // Missing default calendars throw missingDefaultCalendar
        #expect(throws: ZDRDeviceEventStoreFailure.missingDefaultCalendar) {
            try actionStore.saveReminder(remReq)
        }
        #expect(throws: ZDRDeviceEventStoreFailure.missingDefaultCalendar) {
            try actionStore.saveCalendarEvent(evtReq)
        }

        // With default calendars -> succeeds for both reminder (with and without dueDate) and event
        mockStore.provideCalendars = true
        try actionStore.saveReminder(remReq)
        try actionStore.saveReminder(ZDRReminderSaveRequest(title: "No due", notes: nil, dueDate: nil))
        try actionStore.saveCalendarEvent(evtReq)
        #expect(mockStore.savedReminderCount == 2)
        #expect(mockStore.savedEventCount == 1)

        // Save error propagates
        mockStore.shouldThrowOnSave = true
        #expect(throws: ZDRDeviceEventStoreFailure.saveFailed) {
            try actionStore.saveReminder(remReq)
        }
        #expect(throws: ZDRDeviceEventStoreFailure.saveFailed) {
            try actionStore.saveCalendarEvent(evtReq)
        }
    }

    @Test("ZDRDeviceAttachmentExtractor PDF, HTML, UTF-16, truncation, binary & disambiguation edge cases")
    func deviceAttachmentExtractorEdgeCases() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("b19-attach-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // 1. UTF-16 LE with BOM
        let utf16URL = tmpDir.appendingPathComponent("notes-utf16.txt")
        var utf16Data = Data([0xFF, 0xFE])
        utf16Data.append("Hello UTF-16 World".data(using: .utf16LittleEndian)!)
        try utf16Data.write(to: utf16URL)
        let utf16Res = ZDRDeviceAttachmentExtractor.extract(from: utf16URL)
        if case .text(let text, _, _, _) = utf16Res {
            #expect(text.contains("Hello UTF-16 World"))
        } else {
            Issue.record("Expected UTF-16 text extraction")
        }

        // 2. HTML with numeric/hex/named entities & script/style stripping
        let htmlURL = tmpDir.appendingPathComponent("page.html")
        let html = "<html><head><style>body{color:red}</style><script>alert(1)</script></head><body><h1>Title &amp; &#65; &#x42;</h1><p>Para &lt;ok&gt;</p></body></html>"
        try html.write(to: htmlURL, atomically: true, encoding: .utf8)
        let htmlRes = ZDRDeviceAttachmentExtractor.extract(from: htmlURL)
        if case .text(let text, _, _, _) = htmlRes {
            #expect(text.contains("Title & A B") && !text.contains("alert(1)"))
        } else {
            Issue.record("Expected HTML text extraction")
        }

        // 3. Corrupt PDF & Valid generated PDF
        let badPDFURL = tmpDir.appendingPathComponent("broken.pdf")
        try Data("%PDF-1.4\nnot-a-real-pdf".utf8).write(to: badPDFURL)
        let badPDFRes = ZDRDeviceAttachmentExtractor.extract(from: badPDFURL)
        #expect(badPDFRes == .emptyOrUnreadableDocument)

        #if canImport(UIKit)
        let goodPDFURL = tmpDir.appendingPathComponent("valid.pdf")
        let pdfRenderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 120))
        let pdfBytes = pdfRenderer.pdfData { ctx in
            ctx.beginPage()
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 16)]
            NSString(string: "Zero Data Retention Test PDF").draw(at: CGPoint(x: 16, y: 24), withAttributes: attrs)
        }
        try pdfBytes.write(to: goodPDFURL)
        let pdfRes = ZDRDeviceAttachmentExtractor.extract(from: goodPDFURL)
        if case .text(let text, _, _, _) = pdfRes {
            #expect(text.contains("Zero Data Retention"))
        }
        #endif

        // 4. Disambiguation collision + clean multi-byte UTF-8 truncation
        let existing = ["report.txt", "report (2).txt"]
        let disamb = ZDRDeviceAttachmentExtractor.disambiguatedFilename("report.txt", existingNames: existing)
        #expect(disamb == "report (3).txt")

        let truncated = ZDRDeviceAttachmentExtractor.truncateUTF8Cleanly("Hello 🔥🚀 world", maxBytes: 8)
        #expect(truncated.utf8.count <= 8)

        // 5. Missing file, directory, empty file, RTF, PNG via Files, unsupported binary, and valid stored DOCX ZIP
        let missingRes = ZDRDeviceAttachmentExtractor.extract(from: tmpDir.appendingPathComponent("nonexistent.txt"))
        #expect(missingRes == .notRegularFile || missingRes == .emptyOrUnreadableDocument)

        let dirRes = ZDRDeviceAttachmentExtractor.extract(from: tmpDir)
        #expect(dirRes == .notRegularFile)

        let emptyURL = tmpDir.appendingPathComponent("empty.txt")
        try Data().write(to: emptyURL)
        #expect(ZDRDeviceAttachmentExtractor.extract(from: emptyURL) == .emptyFile)

        let rtfURL = tmpDir.appendingPathComponent("memo.rtf")
        try Data(#"{\rtf1\ansi Hello Rich Text}"#.utf8).write(to: rtfURL)
        if case .text(let rtfText, _, _, _) = ZDRDeviceAttachmentExtractor.extract(from: rtfURL) {
            #expect(rtfText.contains("Hello Rich Text"))
        }

        let binURL = tmpDir.appendingPathComponent("blob.bin")
        try Data([0x7F, 0x45, 0x4C, 0x46, 0x00, 0x01, 0x02, 0x03]).write(to: binURL)
        #expect(ZDRDeviceAttachmentExtractor.extract(from: binURL) == .unsupportedBinary)

        let imgURL = tmpDir.appendingPathComponent("pic.png")
        try await MainActor.run {
            try samplePNGData().write(to: imgURL)
        }
        if case .image(let imgData, let name) = ZDRDeviceAttachmentExtractor.extract(from: imgURL) {
            #expect(!imgData.isEmpty && name == "pic.png")
        } else {
            Issue.record("Expected PNG image extraction")
        }

        // Minimal valid stored-mode ZIP (.docx) containing word/document.xml
        let docxURL = tmpDir.appendingPathComponent("doc.docx")
        try makeMinimalDOCXData(text: "Hello DOCX World").write(to: docxURL)
        if case .text(let docxText, _, _, _) = ZDRDeviceAttachmentExtractor.extract(from: docxURL) {
            #expect(docxText.contains("Hello DOCX World"))
        } else {
            Issue.record("Expected DOCX text extraction")
        }
    }

    private func makeMinimalDOCXData(text: String) -> Data {
        let xml = Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?><w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body><w:p><w:r><w:t>\(text)</w:t></w:r></w:p></w:body></w:document>".utf8)
        let name = Data("word/document.xml".utf8)
        var out = Data()
        func appendLE16(_ v: UInt16) { var x = v.littleEndian; out.append(Data(bytes: &x, count: 2)) }
        func appendLE32(_ v: UInt32) { var x = v.littleEndian; out.append(Data(bytes: &x, count: 4)) }

        // Local file header (method = 0 stored)
        appendLE32(0x04034b50); appendLE16(20); appendLE16(0); appendLE16(0)
        appendLE16(0); appendLE16(0); appendLE32(0)
        appendLE32(UInt32(xml.count)); appendLE32(UInt32(xml.count))
        appendLE16(UInt16(name.count)); appendLE16(0)
        out.append(name); out.append(xml)

        let cdOffset = UInt32(out.count)
        // Central directory header
        appendLE32(0x02014b50); appendLE16(20); appendLE16(20); appendLE16(0); appendLE16(0)
        appendLE16(0); appendLE16(0); appendLE32(0)
        appendLE32(UInt32(xml.count)); appendLE32(UInt32(xml.count))
        appendLE16(UInt16(name.count)); appendLE16(0); appendLE16(0)
        appendLE16(0); appendLE16(0); appendLE32(0); appendLE32(0)
        out.append(name)

        let cdSize = UInt32(out.count) - cdOffset
        // End of central directory
        appendLE32(0x06054b50); appendLE16(0); appendLE16(0)
        appendLE16(1); appendLE16(1)
        appendLE32(cdSize); appendLE32(cdOffset); appendLE16(0)
        return out
    }

    @MainActor
    @Test("Local notification router delivers general routes and ignores retired hosted Agent actions")
    func notificationRouterLockAndRouting() {
        let router = HostedAgentNotificationRouter()
        let categories = HostedAgentNotificationRouter.allNotificationCategories()
        #expect(categories.count == 5)
        #expect(!categories.contains(where: { $0.identifier == LocalHostedAgentNotifier.approvalCategory }))
        #expect(!categories.contains(where: { $0.identifier == LocalHostedAgentNotifier.runCategory }))

        let nc = NotificationCenter()
        let receivedRoutes = OSAllocatedUnfairLock<[ZDRNotificationRoute]>(initialState: [])
        let receivedDecisions = OSAllocatedUnfairLock<[String]>(initialState: [])
        let receivedOpenAgent = OSAllocatedUnfairLock<Int>(initialState: 0)

        let tok1 = nc.addObserver(forName: HostedAgentNotificationRouter.routeNotification, object: nil, queue: nil) { note in
            if let r = note.userInfo?[HostedAgentNotificationRouter.routeKey] as? ZDRNotificationRoute {
                receivedRoutes.withLock { $0.append(r) }
            }
        }
        let tok2 = nc.addObserver(forName: HostedAgentNotificationAction.decisionNotification, object: nil, queue: nil) { note in
            if let d = note.userInfo?["decision"] as? String {
                receivedDecisions.withLock { $0.append(d) }
            }
        }
        let tok3 = nc.addObserver(forName: HostedAgentNotificationAction.openAgentNotification, object: nil, queue: nil) { _ in
            receivedOpenAgent.withLock { $0 += 1 }
        }
        defer {
            nc.removeObserver(tok1)
            nc.removeObserver(tok2)
            nc.removeObserver(tok3)
        }

        // 1. Hosted Agent allow/deny/open actions are inert at every lock state.
        for locked in [true, false] {
            router.isAppLockedProvider = { locked }
            router.handleNotificationResponse(
                actionIdentifier: HostedAgentNotificationAction.allow,
                userInfo: [HostedAgentNotificationAction.approvalIDKey: "ap-retired"],
                notificationCenter: nc
            )
            router.handleNotificationResponse(
                actionIdentifier: HostedAgentNotificationAction.deny,
                userInfo: [HostedAgentNotificationAction.approvalIDKey: "ap-retired"],
                notificationCenter: nc
            )
            router.handleNotificationResponse(
                actionIdentifier: HostedAgentNotificationAction.open,
                userInfo: [HostedAgentNotificationAction.approvalIDKey: "ap-retired"],
                notificationCenter: nc
            )
        }
        #expect(receivedDecisions.withLock { $0 }.isEmpty)
        #expect(receivedRoutes.withLock { $0 }.isEmpty)
        #expect(receivedOpenAgent.withLock { $0 } == 0)

        // 2. A stale hosted-agent route is ignored without delivering anything.
        router.handleNotificationResponse(
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            userInfo: [ZDRNotificationCategory.routeKey: "hosted_agent"],
            notificationCenter: nc
        )
        #expect(receivedRoutes.withLock { $0 }.isEmpty)
        #expect(receivedOpenAgent.withLock { $0 } == 0)

        // 3. General routes still deliver: session, approval, update and admin.
        router.handleNotificationResponse(
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            userInfo: [
                ZDRNotificationCategory.routeKey: "session",
                ZDRNotificationCategory.sessionIDKey: "session-1"
            ],
            notificationCenter: nc
        )
        router.handleNotificationResponse(
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            userInfo: [ZDRNotificationCategory.routeKey: "approval"],
            notificationCenter: nc
        )
        #expect(receivedRoutes.withLock { $0 } == [.session(id: "session-1"), .approval])
        #expect(receivedDecisions.withLock { $0 }.isEmpty)

        // 4. A direct route handler receives general routes and never the retired one.
        let handled = OSAllocatedUnfairLock<[ZDRNotificationRoute]>(initialState: [])
        router.routeHandler = { route in handled.withLock { $0.append(route) } }
        router.handleNotificationResponse(
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            userInfo: [ZDRNotificationCategory.routeKey: "app_update"],
            notificationCenter: nc
        )
        router.handleNotificationResponse(
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            userInfo: [ZDRNotificationCategory.routeKey: "hosted_agent"],
            notificationCenter: nc
        )
        #expect(handled.withLock { $0 } == [.appUpdate])
        router.routeHandler = nil
    }

}
