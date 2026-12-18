import Observation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import UserNotifications
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

// MARK: - Sheet

/// The account's hosted agent: status, conversation, approvals and runs.
///
/// This is the consumer of `HostedAgentStore`; every state the store can hold
/// has a visible, honest surface here (signed out, connecting, reconnecting,
/// offline, no agent, starting, needs attention).
struct HostedAgentSheetView: View {
    @Bindable var store: HostedAgentStore
    var onRequestSignIn: (() -> Void)? = nil
    var disableKeyboardLearning: Bool = false
    var isSignedInWithAccountKey: Bool = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            HostedAgentView(
                store: store,
                onRequestSignIn: onRequestSignIn,
                disableKeyboardLearning: disableKeyboardLearning,
                isSignedInWithAccountKey: isSignedInWithAccountKey
            )
                .navigationTitle("Agent")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(action: dismiss.callAsFunction) {
                            Image(systemName: "xmark")
                        }
                        .accessibilityLabel(Text("Close"))
                    }
                }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Local On-Device Voice Dictation Controller

private enum HostedAgentVoiceLocaleCache {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var hasLoaded = false
    nonisolated(unsafe) private static var cachedInstalledLocales: Set<Locale> = []

    static func automaticCandidates(recentDetectedIdentifiers: [String]) -> [Locale] {
        let cached: Set<Locale>? = lock.withLock { hasLoaded ? cachedInstalledLocales : nil }
        if let cached {
            return ZDRVoiceLanguageCatalog.automaticCandidateLocales(
                recentDetectedIdentifiers: recentDetectedIdentifiers,
                supportedLocales: cached,
                onDeviceCheck: { _ in true }
            )
        }
        let discovered = ZDRVoiceLanguageCatalog.automaticCandidateLocales(
            recentDetectedIdentifiers: recentDetectedIdentifiers
        )
        lock.withLock {
            cachedInstalledLocales = Set(discovered)
            hasLoaded = true
        }
        return discovered
    }

    static func prewarmIfNeeded() {
        let alreadyLoaded: Bool = lock.withLock { hasLoaded }
        guard !alreadyLoaded else { return }
        _ = automaticCandidates(recentDetectedIdentifiers: [])
    }
}

@MainActor
@Observable
final class HostedAgentVoiceDictationController {
    var isDictating = false
    var isPaused = false
    var elapsedSeconds = 0
    var audioLevel: Double = 0
    var errorMessage: String?
    var errorRequiresSettings = false
    var detectedLocale: Locale?
    var languageSelection: ZDRVoiceLanguageSelection = .automatic
    var availableVoiceLanguages: [ZDRVoiceLanguageOption] = []
    private(set) var resolvedLocale: Locale

    @ObservationIgnored private let engine: any ZDRVoiceDictationEngine
    @ObservationIgnored private let userDefaults: UserDefaults
    @ObservationIgnored private let candidatesProvider: @Sendable ([String]) -> [Locale]
    @ObservationIgnored private var accumulator = ZDRVoiceTranscriptAccumulator()
    @ObservationIgnored private var preDictationDraft = ""
    @ObservationIgnored private var dictationTask: Task<Void, Never>?
    @ObservationIgnored private var timerTask: Task<Void, Never>?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var isStopping = false
    @ObservationIgnored private var pendingStoppingDetectedLocale: Locale?

    private static let voiceLanguageKey = "sh.zdr.voiceLanguageSelection"
    private static let recentVoiceLocalesKey = "sh.zdr.recentVoiceLocales"

    init(
        engine: any ZDRVoiceDictationEngine = OnDeviceVoiceDictationEngine(),
        userDefaults: UserDefaults = .standard,
        candidatesProvider: (@Sendable ([String]) -> [Locale])? = nil
    ) {
        self.engine = engine
        self.userDefaults = userDefaults
        self.candidatesProvider = candidatesProvider ?? { recent in
            HostedAgentVoiceLocaleCache.automaticCandidates(
                recentDetectedIdentifiers: recent
            )
        }
        let savedSelection = ZDRVoiceLanguageSelection(
            rawStorageValue: userDefaults.string(forKey: Self.voiceLanguageKey)
        )
        self.languageSelection = savedSelection
        let recent = userDefaults.stringArray(forKey: Self.recentVoiceLocalesKey) ?? []
        self.resolvedLocale = Self.resolveInitialLocale(selection: savedSelection, recent: recent)
    }

    var languageBadgeLabel: String {
        ZDRVoiceLanguageCatalog.shortBadgeLabel(
            for: languageSelection,
            effectiveLocale: detectedLocale ?? resolvedLocale
        )
    }

    private static func resolveInitialLocale(
        selection: ZDRVoiceLanguageSelection,
        recent: [String]
    ) -> Locale {
        switch selection {
        case .fixed:
            return ZDRVoiceLanguageCatalog.resolveEffectiveLocale(selection: selection)
        case .automatic:
            return ZDRVoiceLanguageCatalog.resolveEffectiveLocale(
                selection: .automatic,
                preferredLanguages: recent + Locale.preferredLanguages
            )
        }
    }

    func loadAvailableVoiceLanguagesIfNeeded() {
        guard availableVoiceLanguages.isEmpty else { return }
        Task { [weak self] in
            let options = await Task.detached(priority: .utility) {
                ZDRVoiceLanguageCatalog.availableOnDeviceOptions()
            }.value
            guard let self else { return }
            self.availableVoiceLanguages = options
        }
    }

    func setLanguage(_ selection: ZDRVoiceLanguageSelection, into store: HostedAgentStore) {
        languageSelection = selection
        userDefaults.set(selection.rawStorageValue, forKey: Self.voiceLanguageKey)
        let recent = userDefaults.stringArray(forKey: Self.recentVoiceLocalesKey) ?? []
        resolvedLocale = Self.resolveInitialLocale(selection: selection, recent: recent)
        if selection != .automatic {
            detectedLocale = nil
        }
        if isDictating {
            start(into: store, preservingSession: true)
        }
    }

    func toggle(into store: HostedAgentStore) {
        if isDictating {
            stop(into: store)
        } else if isPaused {
            resume(into: store)
        } else {
            start(into: store)
        }
    }

    func togglePause(into store: HostedAgentStore) {
        if isPaused {
            resume(into: store)
        } else if isDictating {
            pause(into: store)
        }
    }

    private func flushPendingStoppingDetectedLocale() {
        guard let pending = pendingStoppingDetectedLocale else { return }
        pendingStoppingDetectedLocale = nil
        detectedLocale = pending
        rememberDetectedLocale(pending)
    }

    private func drainStopAndCommit(
        generation activeGen: UInt64,
        runningTask: Task<Void, Never>?,
        into store: HostedAgentStore?
    ) async {
        await engine.stopDictation()
        guard generation == activeGen else { return }
        for attempt in 0..<40 {
            if !isStopping || generation != activeGen {
                break
            }
            if attempt < 8 {
                await Task.yield()
            } else {
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        guard generation == activeGen else { return }
        store?.draft = accumulator.commitCurrentSegment()
        flushPendingStoppingDetectedLocale()
        isStopping = false
        runningTask?.cancel()
        if dictationTask == runningTask {
            dictationTask = nil
        }
    }

    func pause(into store: HostedAgentStore) {
        guard isDictating else { return }
        let activeGen = generation
        isDictating = false
        isPaused = true
        isStopping = true
        audioLevel = 0
        stopTimer()
        let runningTask = dictationTask
        Task { @MainActor [weak self, weak store] in
            await self?.drainStopAndCommit(generation: activeGen, runningTask: runningTask, into: store)
        }
    }

    func resume(into store: HostedAgentStore) {
        guard isPaused else { return }
        start(into: store, preservingSession: true)
    }

    func discard(into store: HostedAgentStore) {
        let restored = preDictationDraft
        preDictationDraft = ""
        cancel()
        store.draft = restored
    }

    func sendDictatedDraft(into store: HostedAgentStore) async {
        if isDictating || dictationTask != nil {
            let activeGen = generation
            isDictating = false
            isPaused = false
            isStopping = true
            audioLevel = 0
            stopTimer()
            let runningTask = dictationTask
            await drainStopAndCommit(generation: activeGen, runningTask: runningTask, into: store)
        } else {
            isPaused = false
            stopTimer()
        }
        elapsedSeconds = 0
        preDictationDraft = ""
        guard !store.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        await store.send()
    }

    func start(into store: HostedAgentStore, preservingSession: Bool = false) {
        generation &+= 1
        let activeGen = generation
        dictationTask?.cancel()
        dictationTask = nil
        isStopping = false
        pendingStoppingDetectedLocale = nil
        isPaused = false
        errorMessage = nil
        errorRequiresSettings = false
        audioLevel = 0
        detectedLocale = nil
        if !preservingSession {
            preDictationDraft = store.draft
            elapsedSeconds = 0
        }
        accumulator = ZDRVoiceTranscriptAccumulator(baseDraft: store.draft)
        isDictating = true
        startTimer(generation: activeGen)

        let savedSelection = ZDRVoiceLanguageSelection(
            rawStorageValue: userDefaults.string(forKey: Self.voiceLanguageKey)
        )
        languageSelection = savedSelection
        let recent = userDefaults.stringArray(forKey: Self.recentVoiceLocalesKey) ?? []
        let locale = Self.resolveInitialLocale(selection: savedSelection, recent: recent)
        resolvedLocale = locale
        let activeEngine = engine
        let loadCandidates = candidatesProvider

        dictationTask = Task { [weak self, weak store] in
            do {
                let automaticCandidates: [Locale]
                if savedSelection == .automatic {
                    automaticCandidates = await Task.detached(priority: .utility) {
                        loadCandidates(recent)
                    }.value
                    try Task.checkCancellation()
                    guard let self, self.generation == activeGen else { return }
                } else {
                    automaticCandidates = []
                }

                let stream = activeEngine.startDictation(
                    locale: locale,
                    automaticLanguageCandidates: automaticCandidates
                )
                for try await event in stream {
                    try Task.checkCancellation()
                    guard let self, self.generation == activeGen else { return }
                    switch event {
                    case .started:
                        if !self.isStopping {
                            self.isDictating = true
                        }
                    case .audioLevel(let level):
                        if !self.isStopping {
                            self.audioLevel = min(max(level, 0.0), 1.0)
                        }
                    case .partialTranscript(let partial):
                        let composed = self.accumulator.applyPartial(partial)
                        store?.draft = composed
                    case .finalTranscript(let finalText):
                        let composed = self.accumulator.applyFinal(finalText)
                        store?.draft = composed
                    case .detectedLocale(let detected):
                        if self.languageSelection == .automatic {
                            if self.isStopping {
                                self.pendingStoppingDetectedLocale = detected
                            } else {
                                self.detectedLocale = detected
                                self.rememberDetectedLocale(detected)
                            }
                        }
                    case .revisedSegment(let revised):
                        let composed = self.accumulator.replaceCurrentUtterance(revised)
                        store?.draft = composed
                        self.flushPendingStoppingDetectedLocale()
                    case .stopped:
                        let composed = self.accumulator.commitCurrentSegment()
                        store?.draft = composed
                        self.flushPendingStoppingDetectedLocale()
                        self.isDictating = false
                        self.isStopping = false
                        self.audioLevel = 0
                        self.stopTimer()
                    }
                }
                if let self, self.generation == activeGen {
                    let composed = self.accumulator.commitCurrentSegment()
                    store?.draft = composed
                    self.flushPendingStoppingDetectedLocale()
                    self.isDictating = false
                    self.isStopping = false
                    self.audioLevel = 0
                    self.stopTimer()
                }
            } catch is CancellationError {
                if let self, self.generation == activeGen {
                    self.isDictating = false
                    self.isStopping = false
                    self.audioLevel = 0
                    self.stopTimer()
                }
            } catch {
                guard let self, self.generation == activeGen else { return }
                let mapped = ZDRVoiceDictationHelpers.mapRecognitionError(error)
                let composed = self.accumulator.commitCurrentSegment()
                store?.draft = composed
                self.isDictating = false
                self.isPaused = false
                self.isStopping = false
                self.audioLevel = 0
                self.stopTimer()
                if mapped != .cancelled {
                    self.errorMessage = mapped.localizedDescription
                    self.errorRequiresSettings = mapped.requiresSettingsPermission
                }
            }
        }
    }

    func stop(into store: HostedAgentStore) {
        guard isDictating || isPaused || dictationTask != nil else { return }
        let activeGen = generation
        let wasPausedOnly = isPaused && !isDictating && dictationTask == nil
        isDictating = false
        isPaused = false
        audioLevel = 0
        stopTimer()
        elapsedSeconds = 0
        preDictationDraft = ""
        if wasPausedOnly {
            return
        }
        isStopping = true
        let runningTask = dictationTask
        Task { @MainActor [weak self, weak store] in
            await self?.drainStopAndCommit(generation: activeGen, runningTask: runningTask, into: store)
        }
    }

    func cancel() {
        let wasActive = isDictating || isPaused || isStopping || dictationTask != nil
        generation &+= 1
        dictationTask?.cancel()
        dictationTask = nil
        stopTimer()
        isDictating = false
        isPaused = false
        isStopping = false
        pendingStoppingDetectedLocale = nil
        elapsedSeconds = 0
        audioLevel = 0
        guard wasActive else { return }
        let activeEngine = engine
        Task.detached(priority: .utility) {
            await activeEngine.cancelDictation()
        }
    }

    private func startTimer(generation activeGen: UInt64) {
        stopTimer()
        timerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.generation == activeGen, self.isDictating else {
                    return
                }
                self.elapsedSeconds += 1
            }
        }
    }

    private func stopTimer() {
        timerTask?.cancel()
        timerTask = nil
    }

    private func rememberDetectedLocale(_ locale: Locale) {
        let canonical = ZDRVoiceLanguageCatalog.canonicalBCP47(locale.identifier)
        guard !canonical.isEmpty else { return }
        let lower = canonical.lowercased()
        var existing = userDefaults.stringArray(forKey: Self.recentVoiceLocalesKey) ?? []
        existing.removeAll { $0.lowercased() == lower }
        existing.insert(canonical, at: 0)
        if existing.count > 8 {
            existing = Array(existing.prefix(8))
        }
        userDefaults.set(existing, forKey: Self.recentVoiceLocalesKey)
    }
}

// MARK: - Content

struct HostedAgentView: View {
    @Bindable var store: HostedAgentStore
    var onRequestSignIn: (() -> Void)? = nil
    var disableKeyboardLearning: Bool = false
    var isSignedInWithAccountKey: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var composerFocused: Bool

    @ScaledMetric(relativeTo: .body) private var iconColumnWidth: CGFloat = 24
    @ScaledMetric(relativeTo: .title3) private var statusIconSize: CGFloat = 28

    @State private var showingRebuildConfirmation = false
    @State private var showingDeleteConfirmation = false
    @State private var systemNotificationAuth: UNAuthorizationStatus
    @State private var dictation: HostedAgentVoiceDictationController

    init(
        store: HostedAgentStore,
        onRequestSignIn: (() -> Void)? = nil,
        disableKeyboardLearning: Bool = false,
        isSignedInWithAccountKey: Bool = false,
        initialSystemNotificationAuth: UNAuthorizationStatus = .notDetermined,
        initialDictation: HostedAgentVoiceDictationController? = nil
    ) {
        self.store = store
        self.onRequestSignIn = onRequestSignIn
        self.disableKeyboardLearning = disableKeyboardLearning
        self.isSignedInWithAccountKey = isSignedInWithAccountKey
        _systemNotificationAuth = State(initialValue: initialSystemNotificationAuth)
        _dictation = State(initialValue: initialDictation ?? HostedAgentVoiceDictationController())
    }

    private var groupedListBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    private var groupedRowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    var body: some View {
        ScrollViewReader { scrollProxy in
            List {
                statusSection
                // Approval cards are only offered for runtimes that advertise
                // the approval contract. zdrAgent never pauses a turn, so a
                // stray pending row would be a promise the machine cannot keep.
                if store.approvalsAdvertised, !store.pendingApprovals.isEmpty {
                    approvalSection
                }
                conversationSection
                if let agent = store.agent {
                    controlSection(for: agent)
                    settingsSection
                    navigationSection
                    notificationSection
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(ZDRSpacing.md)
            .scrollContentBackground(.hidden)
            .background(groupedListBackground)
            .zdrSoftScrollEdge()
            .scrollDismissesKeyboard(.interactively)
            .refreshable(action: handlePullToRefresh)
            .task {
                await store.refreshIfIdle()
                await refreshSystemNotificationStatus()
                dictation.loadAvailableVoiceLanguagesIfNeeded()
                Task.detached(priority: .utility) {
                    HostedAgentVoiceLocaleCache.prewarmIfNeeded()
                }
            }
            .onChange(of: store.messages.count) { _, _ in
                scrollToConversationBottom(using: scrollProxy)
            }
            .onChange(of: store.isStreaming) { _, isStreaming in
                if isStreaming {
                    scrollToConversationBottom(using: scrollProxy)
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    Task { await refreshSystemNotificationStatus() }
                }
            }
            .onChange(of: store.notificationsEnabled) { _, _ in
                Task { await refreshSystemNotificationStatus() }
            }
            .onDisappear {
                dictation.cancel()
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if store.agent != nil, store.agent?.state != .ending {
                    composerBar
                }
            }
            .overlay(alignment: .center) {
                if store.isLoading, store.agent == nil, store.connection != .signedOut {
                    ProgressView("Connecting to your agent")
                        .padding(ZDRSpacing.lg)
                        .background(ZDRColor.surface, in: RoundedRectangle(cornerRadius: ZDRRadius.card, style: .continuous))
                        .zdrHairlineBorder(in: RoundedRectangle(cornerRadius: ZDRRadius.card, style: .continuous), color: ZDRColor.hairline)
                }
            }
        }
    }

    private func scrollToConversationBottom(using scrollProxy: ScrollViewProxy) {
        guard !store.messages.isEmpty || store.isStreaming else { return }
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            scrollProxy.scrollTo("hosted-conversation-bottom", anchor: .bottom)
        }
    }

    private func refreshSystemNotificationStatus() async {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        systemNotificationAuth = settings.authorizationStatus
    }

    internal func openValidatedExternalURL(_ url: URL) { openValidatedExternalURL(url, urlOpener: nil) }
    internal func openValidatedExternalURL(_ url: URL, urlOpener: ((URL) -> Void)?) {
        guard url.scheme?.lowercased() == "https",
              let validated = SafeURLValidator.validateExternalLink(url.absoluteString) else {
            return
        }
        ZDRURLOpening.open(validated.url, using: openURL, override: urlOpener)
    }

    internal func handleOpenAppSettings() { handleOpenAppSettings(urlOpener: nil) }
    internal func handleOpenAppSettings(urlOpener: ((URL) -> Void)?) {
        #if canImport(UIKit)
        if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
            ZDRURLOpening.open(settingsURL, using: openURL, override: urlOpener)
        }
        #endif
    }

    internal var dictationNeedsKeyboardSettings: Bool {
        (dictation.errorMessage ?? "").localizedCaseInsensitiveContains("Enable Dictation")
    }

    internal func handleOpenDictationSettings() { handleOpenDictationSettings(urlOpener: nil) }
    internal func handleOpenDictationSettings(urlOpener: ((URL) -> Void)?) {
        #if canImport(UIKit)
        let destination = dictationNeedsKeyboardSettings
            ? "App-Prefs:root=General&path=Keyboard"
            : UIApplication.openSettingsURLString
        if let settingsURL = URL(string: destination) {
            ZDRURLOpening.open(settingsURL, using: openURL, override: urlOpener)
        }
        #endif
    }

    internal func handleDismissDictationError() {
        dictation.errorMessage = nil
        dictation.errorRequiresSettings = false
    }

    internal func handleSelectVoiceLanguage(_ id: String) {
        dictation.setLanguage(id == "auto" ? .automatic : .fixed(id), into: store)
    }

    internal func handleToggleDictationPause() {
        dictation.togglePause(into: store)
    }

    internal func handleDiscardDictation() {
        dictation.discard(into: store)
    }

    internal func handleSendDictatedDraft() {
        composerFocused = false
        Task { await dictation.sendDictatedDraft(into: store) }
    }

    internal func handleStopDictation() {
        dictation.stop(into: store)
    }

    internal func handleToggleDictation() {
        composerFocused = false
        dictation.toggle(into: store)
    }

    internal func handlePrimaryComposerAction() {
        let isBusy = store.isSending || store.isStreaming || store.activeRun != nil
        if isBusy {
            guard !store.isStopping else { return }
            Task { await store.stopTurn() }
        } else {
            composerFocused = false
            Task { await store.send() }
        }
    }

    internal func handleRetryFailedMessage(_ promptText: String) {
        guard !store.isSending, !store.isStreaming else { return }
        store.draft = promptText
        Task { await store.send() }
    }

    internal func handleConfirmRebuild() {
        Task { await store.rebuild() }
    }

    internal func handleConfirmDelete() {
        Task { await store.deleteAgent() }
    }

    internal func handleStopActiveRun() {
        Task { await store.stopTurn() }
    }

    internal func handlePullToRefresh() async {
        await store.refreshAll()
        await refreshSystemNotificationStatus()
    }

    internal func handleRefreshAll() {
        Task { await store.refreshAll() }
    }

    internal func handleSetPaused(_ paused: Bool) {
        Task { await store.setPaused(paused) }
    }

    @ViewBuilder
    internal var rebuildConfirmationActions: some View {
        Button("Rebuild agent", action: handleConfirmRebuild)
        Button("Cancel", role: .cancel) {}
    }

    @ViewBuilder
    internal var deleteConfirmationActions: some View {
        Button("Delete agent", role: .destructive, action: handleConfirmDelete)
        Button("Keep it", role: .cancel) {}
    }

    private func retryPromptText(for failedMessage: HostedAgentMessage) -> String? {
        if let turnID = failedMessage.turnID, !turnID.isEmpty,
           let matched = store.messages.last(where: { $0.role == .user && $0.turnID == turnID }) {
            let trimmed = matched.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        guard let idx = store.messages.firstIndex(where: { $0.id == failedMessage.id }) else {
            return nil
        }
        for i in stride(from: idx - 1, through: 0, by: -1) {
            let msg = store.messages[i]
            if msg.role == .user {
                let trimmed = msg.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }

    // MARK: Status

    @ViewBuilder
    private var statusSection: some View {
        if store.connection == .signedOut {
            Section {
                ContentUnavailableView {
                    Label(
                        isSignedInWithAccountKey ? "Sign in with ZDR.sh" : "Sign in to ZDR.sh",
                        systemImage: "person.crop.circle.badge.questionmark"
                    )
                } description: {
                    Text(
                        isSignedInWithAccountKey
                            ? "Hosted agent requires signing in with your ZDR.sh account rather than a manual API key."
                            : "Your agent runs on your ZDR account. Sign in to see its state and talk to it."
                    )
                } actions: {
                    if let onRequestSignIn {
                        Button(isSignedInWithAccountKey ? "Sign in with ZDR.sh" : "Sign in", action: onRequestSignIn)
                            .buttonStyle(Layer1PrimaryCapsuleButtonStyle())
                            .accessibilityIdentifier("agent.signInButton")
                    } else {
                        Text("Settings, then Sign in with ZDR.sh.")
                            .font(.footnote)
                            .foregroundStyle(ZDRColor.inkSecondary)
                    }
                }
            }
            .listRowBackground(Color.clear)
        } else if let agent = store.agent {
            Section {
                VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
                    HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                        Image(systemName: statusSymbol)
                            .font(.title3.weight(.medium))
                            .foregroundStyle(statusColor)
                            .frame(width: statusIconSize, height: statusIconSize, alignment: .center)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(agent.name)
                                .font(.headline)
                                .foregroundStyle(ZDRColor.inkPrimary)
                            Text(store.statusSummary)
                                .font(.subheadline)
                                .foregroundStyle(statusColor)
                                .accessibilityIdentifier("agent.statusLabel")
                        }
                        Spacer(minLength: 0)
                    }

                    if !agent.purpose.isEmpty {
                        Text(agent.purpose)
                            .font(.subheadline)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                            statusBadges(for: agent)
                        }
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: ZDRSpacing.xs) {
                                statusBadges(for: agent)
                            }
                            VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                                statusBadges(for: agent)
                            }
                        }
                    }
                }
                .padding(.vertical, ZDRSpacing.xxs)

                switch store.connection {
                case .reconnecting(let attempt, let retryInSeconds):
                    Label("Reconnecting · attempt \(attempt), retrying in \(retryInSeconds)s", systemImage: "arrow.triangle.2.circlepath")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.warning)
                case .offline:
                    Label("Your agent is unreachable right now.", systemImage: "wifi.slash")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.warning)
                case .failed(let message, _):
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.dangerText)
                case .streaming:
                    Label("Your agent is answering.", systemImage: "bolt.horizontal.circle")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                default:
                    EmptyView()
                }

                if let run = store.activeRun {
                    HStack(spacing: ZDRSpacing.xs) {
                        QuietThinkingStatus(text: "Working", detail: run.toolCalls > 0 ? "\(run.toolCalls.formatted(.number)) tool calls" : nil)
                        Spacer()
                        Button("Stop", action: handleStopActiveRun)
                            .buttonStyle(Layer1SecondaryCapsuleButtonStyle())
                        .disabled(store.isStopping)
                        .accessibilityIdentifier("agent.stopRunButton")
                    }
                }
            } header: {
                sectionHeader("Status")
            } footer: {
                if store.activeRun != nil {
                    Text("Stop ends the current turn immediately.")
                }
            }
            .listRowBackground(groupedRowBackground)
            .listRowSeparatorTint(ZDRColor.hairline)
        } else if store.isLoading {
            Section {
                HStack(spacing: ZDRSpacing.xs) {
                    ProgressView().controlSize(.small)
                    Text("Loading your agent")
                        .font(.subheadline)
                        .foregroundStyle(ZDRColor.inkSecondary)
                }
            }
            .listRowBackground(groupedRowBackground)
        } else if let message = loadFailureMessage {
            Section {
                VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
                    Label(message, systemImage: "wifi.exclamationmark")
                        .font(.subheadline)
                        .foregroundStyle(ZDRColor.dangerText)
                    Button(action: handleRefreshAll) {
                        Label("Try again", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(Layer1SecondaryCapsuleButtonStyle())
                    .accessibilityIdentifier("agent.retryButton")
                }
                .padding(.vertical, ZDRSpacing.xxs)
            } header: {
                sectionHeader("Connection")
            }
            .listRowBackground(groupedRowBackground)
        } else if store.connection != .signedOut {
            Section {
                HostedAgentCreateView(isWorking: store.isWorkingOnAgent) { name, purpose in
                    await store.createAgent(name: name, purpose: purpose)
                }
            } header: {
                sectionHeader("Set up your agent")
            } footer: {
                Text("Your agent runs in a private machine on your account. Setup takes about a minute.")
            }
            .listRowBackground(groupedRowBackground)
        }
    }

    @ViewBuilder
    private func statusBadges(for agent: HostedAgent) -> some View {
        ZDRMicroBadge(agentKindBadgeLabel(for: agent), systemImage: "cpu")
        ZDRMicroBadge(
            agent.health.displayName,
            systemImage: "heart.text.square",
            tone: agent.health == .healthy ? .positive : .warning
        )
        if agent.billingSuspended {
            ZDRMicroBadge("Account limit", systemImage: "exclamationmark.circle", tone: .warning)
        }
    }

    private func agentKindBadgeLabel(for agent: HostedAgent) -> String {
        if let match = store.kinds.first(where: { $0.id == agent.kind }), !match.name.isEmpty {
            return match.name
        }
        let trimmed = agent.kind.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Hosted agent" : trimmed.capitalized
    }

    private func controlSection(for agent: HostedAgent) -> some View {
        Section {
            if agent.state == .paused {
                Button { handleSetPaused(false) } label: {
                    HStack(spacing: ZDRSpacing.sm) {
                        rowIcon("play.fill")
                        Text("Resume agent")
                            .font(.body)
                            .foregroundStyle(ZDRColor.inkPrimary)
                    }
                }
                .disabled(store.isWorkingOnAgent)
            } else {
                Button { handleSetPaused(true) } label: {
                    HStack(spacing: ZDRSpacing.sm) {
                        rowIcon("pause.fill")
                        Text("Pause agent")
                            .font(.body)
                            .foregroundStyle(ZDRColor.inkPrimary)
                    }
                }
                .disabled(store.isWorkingOnAgent || agent.state == .starting)
            }

            Button {
                showingRebuildConfirmation = true
            } label: {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon("hammer")
                    Text("Rebuild agent")
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                }
            }
            .disabled(store.isWorkingOnAgent)
            .accessibilityIdentifier("agent.rebuildButton")
            .confirmationDialog(
                "Rebuild your agent?",
                isPresented: $showingRebuildConfirmation,
                titleVisibility: .visible
            ) {
                rebuildConfirmationActions
            } message: {
                Text("Rebuilding restarts the agent environment and may interrupt active work.")
            }

            Button(action: handleRefreshAll) {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon("arrow.clockwise")
                    Text("Refresh")
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                }
            }
            .disabled(store.isLoading)

            Button(role: .destructive) { showingDeleteConfirmation = true } label: {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon("trash", color: ZDRColor.danger)
                    Text("Delete agent")
                        .font(.body)
                        .foregroundStyle(ZDRColor.dangerText)
                }
            }
            .disabled(store.isWorkingOnAgent)
            .confirmationDialog(
                "Delete your agent?",
                isPresented: $showingDeleteConfirmation,
                titleVisibility: .visible
            ) {
                deleteConfirmationActions
            } message: {
                Text("Its machine and workspace are erased. This cannot be undone.")
            }
        } header: {
            sectionHeader("Control")
        } footer: {
            Text(controlFooterText(for: agent))
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    private func controlFooterText(for agent: HostedAgent) -> String {
        if let transition = store.transitions.first {
            let parsedState = HostedAgentState(wire: transition.state)
            let readableState = parsedState == .unknown
                ? transition.state.replacingOccurrences(of: "_", with: " ")
                : parsedState.displayName
            if let date = HostedAgentDateParsing.parse(transition.at) {
                return "Last state change: \(readableState) · \(date.formatted(date: .abbreviated, time: .shortened))"
            }
            return "Last state change: \(readableState) at \(transition.at)"
        }
        if let lastCheckedAt = agent.lastCheckedAt, let date = HostedAgentDateParsing.parse(lastCheckedAt) {
            return "Last checked \(date.formatted(date: .abbreviated, time: .shortened))"
        }
        return "The platform has not checked this agent recently."
    }

    /// A load failure is not an empty account. Show the reason and a retry
    /// instead of offering to create a second agent.
    private var loadFailureMessage: String? {
        switch store.connection {
        case .offline:
            return "Your agent is unreachable right now."
        case .failed(let message, let requestID):
            if let requestID, !requestID.isEmpty {
                return "\(message) (request \(requestID))"
            }
            return message
        default:
            return nil
        }
    }

    // MARK: Approvals

    @ViewBuilder
    private var approvalSection: some View {
        Section {
            ForEach(store.pendingApprovals) { approval in
                HostedAgentApprovalRow(
                    approval: approval,
                    isResolving: store.resolvingApprovalIDs.contains(approval.id)
                        || store.pendingApprovalDecisionIDs.contains(approval.id)
                ) { decision in
                    Task { await store.resolve(approval, decision: decision) }
                }
            }
        } header: {
            sectionHeader("Waiting for you")
        } footer: {
            Text("Approve or deny the action your agent is blocked on. High-risk actions need a hold.")
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    // MARK: Conversation

    @ViewBuilder
    private var conversationSection: some View {
        Section {
            if store.messages.isEmpty, !store.isStreaming, let agent = store.agent {
                Text("Ask \(agent.name) to do something, or ask what it is working on.")
                    .font(.subheadline)
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, ZDRSpacing.xs)
            }

            ForEach(store.messages) { message in
                let retryPrompt: String? = (message.role == .assistant && message.state == .failed)
                    ? retryPromptText(for: message)
                    : nil
                HostedAgentMessageRow(
                    message: message,
                    onOpenSafeURL: openValidatedExternalURL,
                    onRetry: retryPrompt.map { promptText in
                        { handleRetryFailedMessage(promptText) }
                    }
                )
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 3, leading: ZDRSpacing.md, bottom: 3, trailing: ZDRSpacing.md))
                .listRowBackground(Color.clear)
            }

            if store.isStreaming {
                HostedAgentLiveStreamLeaf(
                    store: store,
                    onOpenSafeURL: openValidatedExternalURL
                )
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 3, leading: ZDRSpacing.md, bottom: 3, trailing: ZDRSpacing.md))
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("agent.liveDraft")
            }

            if !store.messages.isEmpty || store.isStreaming {
                Color.clear
                    .frame(height: 1)
                    .id("hosted-conversation-bottom")
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .accessibilityHidden(true)
            }
        } header: {
            if store.agent != nil {
                sectionHeader("Conversation")
            }
        } footer: {
            if let error = store.lastError {
                Text(error)
                    .foregroundStyle(ZDRColor.dangerText)
            }
        }
        .listRowBackground(Color.clear)
    }

    nonisolated static func toolEventCaption(for event: HostedAgentToolEvent?) -> String? {
        guard let event else { return nil }
        let tool = event.tool.trimmingCharacters(in: .whitespacesAndNewlines)
        let subject = event.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = event.message.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tool.isEmpty && !subject.isEmpty {
            return "\(tool) · \(subject)"
        }
        if !subject.isEmpty {
            return subject
        }
        if !tool.isEmpty {
            return tool
        }
        return message.isEmpty ? nil : message
    }

    // MARK: Navigation & notifications

    private var settingsSection: some View {
        Section {
            NavigationLink {
                HostedAgentSettingsView(store: store)
            } label: {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon("slider.horizontal.3")
                    Text("Agent settings")
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                }
            }
            .accessibilityIdentifier("agent.settingsRow")
        } header: {
            sectionHeader("Settings")
        } footer: {
            Text("Model, reasoning effort, external effects, instructions, box size and vault.")
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    private var navigationSection: some View {
        Section {
            NavigationLink {
                HostedAgentRunsView(store: store)
            } label: {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon("list.bullet.rectangle")
                    Text("Runs")
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                }
            }
            .accessibilityIdentifier("agent.runsRow")
        } header: {
            sectionHeader("History")
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    private var notificationSection: some View {
        Section {
            Toggle(isOn: $store.notificationsEnabled) {
                HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                    rowIcon("bell")
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Alerts on this device")
                            .font(.body)
                            .foregroundStyle(ZDRColor.inkPrimary)
                        Text(
                            store.approvalsAdvertised
                                ? "Approve, finished and attention events."
                                : "Finished and attention events."
                        )
                            .font(.footnote)
                            .foregroundStyle(ZDRColor.inkSecondary)
                    }
                }
            }
            .tint(ZDRColor.positive)
            .accessibilityIdentifier("agent.notificationsToggle")

            if systemNotificationAuth == .denied {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                        HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                            rowIcon("bell.slash", color: ZDRColor.warning)
                                .padding(.top, 2)
                            Text("Notifications are turned off in Settings.")
                                .font(.footnote)
                                .foregroundStyle(ZDRColor.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        #if canImport(UIKit)
                        Button("Open Settings", action: handleOpenAppSettings)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .accessibilityIdentifier("agent.openNotificationSettingsButton")
                        #endif
                    }
                    .padding(.vertical, 2)
                } else {
                    HStack(alignment: .center, spacing: ZDRSpacing.sm) {
                        rowIcon("bell.slash", color: ZDRColor.warning)
                        Text("Notifications are turned off in Settings.")
                            .font(.footnote)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: ZDRSpacing.xs)
                        #if canImport(UIKit)
                        Button("Open Settings", action: handleOpenAppSettings)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .accessibilityIdentifier("agent.openNotificationSettingsButton")
                        #endif
                    }
                }
            }
        } header: {
            sectionHeader("Notifications")
        } footer: {
            Text(
                store.approvalsAdvertised
                    ? "Local notifications alert you when your agent needs approval or finishes a run."
                    : "Local notifications alert you when your agent finishes a run or needs attention."
            )
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    // MARK: Composer (Layer 1 Opaque Surface)

    private var composerBar: some View {
        let acceptsInput = store.agent?.state.isAcceptingTurns != false
        let isBusy = store.isSending || store.isStreaming || store.activeRun != nil

        return VStack(spacing: ZDRSpacing.xs) {
            ZDRHairlineDivider()

            if let errorMessage = dictation.errorMessage, !errorMessage.isEmpty {
                #if canImport(UIKit)
                if dictation.errorRequiresSettings {
                    ZDRSectionNotice(
                        systemImage: "mic.slash",
                        message: errorMessage,
                        tone: .warning,
                        actionTitle: dictationNeedsKeyboardSettings ? "Open Keyboard Settings" : "Open Settings",
                        onAction: handleOpenDictationSettings,
                        secondaryActionTitle: "Dismiss",
                        onSecondaryAction: handleDismissDictationError
                    )
                    .padding(.horizontal, ZDRSpacing.screenMargin)
                } else {
                    ZDRSectionNotice(
                        systemImage: "mic.slash",
                        message: errorMessage,
                        tone: .warning,
                        actionTitle: "Dismiss",
                        onAction: handleDismissDictationError
                    )
                    .padding(.horizontal, ZDRSpacing.screenMargin)
                }
                #else
                ZDRSectionNotice(
                    systemImage: "mic.slash",
                    message: errorMessage,
                    tone: .warning,
                    actionTitle: "Dismiss",
                    onAction: handleDismissDictationError
                )
                .padding(.horizontal, ZDRSpacing.screenMargin)
                #endif
            }

            let hasDraft = !store.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let isDictationActive = dictation.isDictating || dictation.isPaused
            let inputShape = RoundedRectangle(cornerRadius: ZDRRadius.composer, style: .continuous)

            if isDictationActive {
                HostedAgentDictationWaveformLeaf(
                    store: store,
                    dictation: dictation,
                    acceptsInput: acceptsInput,
                    isBusy: isBusy,
                    onSelectLanguage: handleSelectVoiceLanguage,
                    onTogglePause: handleToggleDictationPause,
                    onDiscard: handleDiscardDictation,
                    onSend: handleSendDictatedDraft,
                    onStop: handleStopDictation
                )
            } else {
                let showAppendMic = !isBusy && hasDraft && acceptsInput
                HStack(alignment: .bottom, spacing: ZDRSpacing.xs) {
                    HStack(alignment: .bottom, spacing: 2) {
                        TextField("Message \(store.agent?.name ?? "your agent")", text: $store.draft, axis: .vertical)
                            .font(ZDRTypography.control)
                            .lineLimit(1...5)
                            .autocorrectionDisabled(disableKeyboardLearning)
                            .padding(.vertical, 10)
                            .focused($composerFocused)
                            .disabled(!acceptsInput)
                            .accessibilityIdentifier("agent.composerField")

                        if showAppendMic {
                            Button(action: handleToggleDictation) {
                                Image(systemName: "mic")
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(ZDRColor.inkSecondary)
                                    .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text("Dictate more"))
                            .accessibilityIdentifier("agent.appendMicButton")
                        }
                    }
                    .padding(.leading, ZDRSpacing.sm)
                    .padding(.trailing, showAppendMic ? 4 : ZDRSpacing.sm)
                    .frame(minHeight: ZDRSpacing.minTouchTarget)
                    .background(ZDRColor.surface, in: inputShape)
                    .zdrHairlineBorder(in: inputShape, color: ZDRColor.hairline)

                    if isBusy || hasDraft {
                        Button(action: handlePrimaryComposerAction) {
                            Image(systemName: actionSymbol)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(ZDRColor.primaryActionInk)
                                .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                                .background(ZDRColor.primaryActionFill, in: Circle())
                                .opacity(canSend ? 1.0 : 0.45)
                        }
                        .buttonStyle(.plain)
                        .disabled(!canSend)
                        .accessibilityLabel(Text(isBusy ? "Stop" : "Send"))
                        .accessibilityIdentifier("agent.sendButton")
                    } else {
                        Button(action: handleToggleDictation) {
                            Image(systemName: "mic")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(ZDRColor.inkPrimary)
                                .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                                .background(ZDRColor.surface, in: Circle())
                                .zdrHairlineBorder(in: Circle(), color: ZDRColor.hairline)
                                .opacity(acceptsInput ? 1.0 : 0.35)
                        }
                        .buttonStyle(.plain)
                        .disabled(!acceptsInput)
                        .accessibilityLabel(Text("Dictate message"))
                        .accessibilityIdentifier("agent.micButton")
                    }
                }
                .animation(ZDRMotion.snappy(reduceMotion: reduceMotion), value: hasDraft)
                .animation(ZDRMotion.snappy(reduceMotion: reduceMotion), value: isBusy)
                .padding(.horizontal, ZDRSpacing.screenMargin)
                .padding(.vertical, ZDRSpacing.xs)
            }
        }
        .background(groupedListBackground)
    }

    private var canSend: Bool {
        if store.isSending || store.isStreaming || store.activeRun != nil {
            return !store.isStopping
        }
        return acceptsInputForSend && !store.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var acceptsInputForSend: Bool {
        store.agent?.state.isAcceptingTurns != false
    }

    private var actionSymbol: String {
        if store.isSending || store.isStreaming || store.activeRun != nil {
            return "stop.fill"
        }
        return "arrow.up"
    }

    // MARK: Status styling

    private var statusTone: ZDRStatusTone {
        if store.needsAttention { return .warning }
        switch store.connection {
        case .ready, .streaming: return .positive
        case .connecting, .reconnecting: return .warning
        case .offline, .failed: return .danger
        case .signedOut, .idle: return .neutral
        }
    }

    private var statusSymbol: String {
        if store.needsAttention { return "hand.raised" }
        switch store.connection {
        case .ready: return "checkmark.shield"
        case .streaming: return "bolt.horizontal.circle"
        case .connecting, .reconnecting: return "arrow.triangle.2.circlepath"
        case .offline: return "wifi.slash"
        case .failed: return "exclamationmark.triangle"
        case .signedOut, .idle: return "sparkles"
        }
    }

    private var statusColor: Color {
        switch statusTone {
        case .positive: ZDRColor.positive
        case .warning: ZDRColor.warning
        case .danger: ZDRColor.dangerText
        case .neutral: ZDRColor.inkSecondary
        }
    }

    private func rowIcon(_ systemName: String, color: Color = ZDRColor.inkSecondary) -> some View {
        Image(systemName: systemName)
            .font(.body)
            .foregroundStyle(color)
            .frame(width: iconColumnWidth, alignment: .center)
            .accessibilityHidden(true)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.footnote.weight(.medium))
            .foregroundStyle(ZDRColor.inkSecondary)
            .textCase(nil)
    }
}

// MARK: - Create

struct HostedAgentCreateView: View {
    let isWorking: Bool
    let onCreate: (String, String) async -> Void

    @State private var name = ""
    @State private var purpose = ""

    internal func handleCreate() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPurpose = purpose.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            await onCreate(
                trimmedName.isEmpty ? "Assistant" : trimmedName,
                trimmedPurpose
            )
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
            TextField("Name", text: $name)
                .textContentType(.nickname)
                .autocorrectionDisabled()
                .accessibilityIdentifier("agent.nameField")
            TextField("What should it work on?", text: $purpose, axis: .vertical)
                .lineLimit(1...3)
                .accessibilityIdentifier("agent.purposeField")

            Button(action: handleCreate) {
                HStack(spacing: ZDRSpacing.xs) {
                    if isWorking {
                        ProgressView().controlSize(.small)
                    }
                    Text(isWorking ? "Setting up" : "Set up agent")
                        .font(ZDRTypography.control)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(Layer1PrimaryCapsuleButtonStyle())
            .disabled(isWorking)
            .accessibilityIdentifier("agent.createButton")
        }
        .padding(.vertical, ZDRSpacing.xxs)
    }
}

// MARK: - Approval row

struct HostedAgentApprovalRow: View {
    let approval: HostedAgentApproval
    let isResolving: Bool
    let onDecision: (HostedAgentApprovalDecision) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 24

    var body: some View {
        VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
            HStack(alignment: .top, spacing: ZDRSpacing.xs) {
                Image(systemName: approval.risk.isHighRisk ? "exclamationmark.triangle.fill" : "hand.raised")
                    .font(.body.weight(.medium))
                    .foregroundStyle(approval.risk.isHighRisk ? ZDRColor.danger : ZDRColor.warning)
                    .frame(width: iconWidth, alignment: .center)
                    .padding(.top, 2)
                    .accessibilityHidden(true)

                Text(approval.summary.isEmpty ? "Your agent needs approval" : approval.summary)
                    .font(.body.weight(.medium))
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !approval.command.isEmpty {
                Text(approval.command)
                    .font(ZDRTypography.codeBlock)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .textSelection(.enabled)
                    .padding(ZDRSpacing.xs)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ZDRColor.codeWell, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .zdrHairlineBorder(in: RoundedRectangle(cornerRadius: 10, style: .continuous), color: ZDRColor.hairline)
            }

            Text("Risk · \(approval.risk.rawValue.capitalized)")
                .font(.caption)
                .foregroundStyle(approval.risk.isHighRisk ? ZDRColor.dangerText : ZDRColor.inkSecondary)

            if isResolving {
                HStack(spacing: ZDRSpacing.xs) {
                    ProgressView().controlSize(.small)
                    Text("Sending your decision")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                }
            } else if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                    allowControl(fullWidth: true)
                    denyButton(fullWidth: true)
                }
            } else {
                HStack(spacing: ZDRSpacing.sm) {
                    denyButton(fullWidth: false)
                    Spacer(minLength: 0)
                    allowControl(fullWidth: false)
                }
            }
        }
        .padding(.vertical, ZDRSpacing.xxs)
    }

    internal func handleAllowDecision() {
        onDecision(.allow)
    }

    internal func handleDenyDecision() {
        onDecision(.deny)
    }

    private func denyButton(fullWidth: Bool) -> some View {
        Button(role: .destructive, action: handleDenyDecision) {
            Text("Deny")
                .frame(minWidth: fullWidth ? nil : 72, maxWidth: fullWidth ? .infinity : nil)
        }
        .buttonStyle(Layer1SecondaryCapsuleButtonStyle(foreground: ZDRColor.dangerText, minHeight: approval.risk.isHighRisk ? 52 : ZDRSpacing.minTouchTarget))
        .accessibilityIdentifier("agent.denyButton")
    }

    @ViewBuilder
    private func allowControl(fullWidth: Bool) -> some View {
        if approval.risk.isHighRisk {
            HoldToConfirmCapsule(
                title: "Hold to allow",
                holdingTitle: "Keep holding",
                completedTitle: "Allowed",
                holdDurationMs: max(approval.minimumHoldMilliseconds, 900),
                isDestructive: false,
                systemImage: "checkmark",
                useLayer1OpaqueSurface: true,
                onComplete: handleAllowDecision
            )
            .frame(maxWidth: fullWidth ? .infinity : 220)
            .accessibilityIdentifier("agent.holdToAllowButton")
        } else {
            Button(action: handleAllowDecision) {
                Text("Allow once")
                    .frame(maxWidth: fullWidth ? .infinity : nil)
            }
            .buttonStyle(Layer1PrimaryCapsuleButtonStyle())
            .accessibilityIdentifier("agent.allowButton")
        }
    }
}

// MARK: - Message row

struct HostedAgentMessageRow: View {
    let message: HostedAgentMessage
    let onOpenSafeURL: (URL) -> Void
    let onRetry: (() -> Void)?

    internal func handleCopyText() {
        SafePasteboard.copySensitive(message.text)
    }

    @ViewBuilder
    internal var userMessageContextMenu: some View {
        if !message.text.isEmpty {
            Button(action: handleCopyText) {
                Label("Copy message", systemImage: "doc.on.doc")
            }
        }
    }

    @ViewBuilder
    internal var assistantMessageContextMenu: some View {
        if !message.text.isEmpty {
            Button(action: handleCopyText) {
                Label("Copy response", systemImage: "doc.on.doc")
            }
        }
    }

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 48)
                Text(message.text)
                    .font(ZDRTypography.userMessage)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .padding(.horizontal, ZDRSpacing.sm)
                    .padding(.vertical, ZDRSpacing.xs)
                    .background(ZDRColor.surface, in: RoundedRectangle(cornerRadius: ZDRRadius.bubble, style: .continuous))
                    .zdrHairlineBorder(in: RoundedRectangle(cornerRadius: ZDRRadius.bubble, style: .continuous), color: ZDRColor.hairline)
                    .textSelection(.enabled)
                    .contextMenu { userMessageContextMenu }
            }
            .accessibilityElement(children: .combine)

        case .assistant:
            if message.state == .failed {
                VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                    Text(message.text.isEmpty ? "Your agent stopped before finishing this answer." : message.text)
                        .font(ZDRTypography.prose)
                        .lineSpacing(4)
                        .foregroundStyle(ZDRColor.dangerText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)

                    if let onRetry {
                        Button(action: onRetry) {
                            Label("Try again", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(Layer1SecondaryCapsuleButtonStyle())
                        .accessibilityIdentifier("agent.retryMessageButton")
                    }
                }
                .contextMenu { assistantMessageContextMenu }
            } else if !message.text.isEmpty || message.state == .stopped {
                VStack(alignment: .leading, spacing: 2) {
                    if !message.text.isEmpty {
                        EditorialMarkdownView(
                            markdown: message.text,
                            isStreaming: false,
                            streamID: "hosted-\(message.id)",
                            onCopyCode: SafePasteboard.copySensitiveDefault,
                            onOpenSafeURL: onOpenSafeURL
                        )
                        .equatable()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contextMenu { assistantMessageContextMenu }
                    }
                    if message.state == .stopped {
                        Text("Stopped")
                            .font(.caption)
                            .foregroundStyle(ZDRColor.inkTertiary)
                            .accessibilityLabel(Text("This turn stopped before it finished"))
                    }
                }
            }

        case .notice:
            Text(message.text)
                .font(.footnote)
                .foregroundStyle(ZDRColor.inkSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Isolated leaf trapping live streaming draft & reasoning token updates so the
/// outer `HostedAgentView` `List` never re-evaluates historical rows on every flush.
private struct HostedAgentLiveStreamLeaf: View {
    let store: HostedAgentStore
    let onOpenSafeURL: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: ZDRSpacing.xxs) {
            if !store.liveReasoning.isEmpty {
                ZDRReasoningDisclosure(
                    reasoningText: store.liveReasoning,
                    isStreaming: store.liveDraft.isEmpty,
                    onCopy: SafePasteboard.copySensitiveDefault
                )
                .accessibilityIdentifier("agent.liveReasoning")
            }

            if let toolCaption = HostedAgentView.toolEventCaption(for: store.lastToolEvent) {
                HStack(spacing: ZDRSpacing.xxs) {
                    Image(systemName: "wrench.and.screwdriver")
                        .font(.caption2)
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .accessibilityHidden(true)
                    Text(toolCaption)
                        .font(.caption)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .lineLimit(2)
                }
                .accessibilityIdentifier("agent.liveToolEvent")
            }

            if store.liveDraft.isEmpty {
                if store.liveReasoning.isEmpty {
                    HStack(alignment: .center, spacing: ZDRSpacing.xs) {
                        ProgressView().controlSize(.small)
                        Text("Thinking")
                            .font(ZDRTypography.prose)
                            .foregroundStyle(ZDRColor.inkSecondary)
                    }
                }
            } else {
                EditorialMarkdownView(
                    markdown: store.liveDraft,
                    isStreaming: true,
                    streamID: "hosted-live-\(store.agent?.id ?? store.conversationID ?? "agent")",
                    onCopyCode: SafePasteboard.copySensitiveDefault,
                    onOpenSafeURL: onOpenSafeURL
                )
                .equatable()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// Isolated leaf trapping 40 Hz `dictation.audioLevel` updates so live voice dictation
/// never invalidates the entire `HostedAgentView` `List`.
private struct HostedAgentDictationWaveformLeaf: View {
    let store: HostedAgentStore
    let dictation: HostedAgentVoiceDictationController
    let acceptsInput: Bool
    let isBusy: Bool
    let onSelectLanguage: (String) -> Void
    let onTogglePause: () -> Void
    let onDiscard: () -> Void
    let onSend: () -> Void
    let onStop: () -> Void

    var body: some View {
        let hasDraft = !store.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let inputShape = RoundedRectangle(cornerRadius: ZDRRadius.composer, style: .continuous)
        let languageOptions: [(id: String, title: String, isSelected: Bool)] = [
            ("auto", "Automatic (All languages)", dictation.languageSelection == .automatic)
        ] + dictation.availableVoiceLanguages.map { option in
            (option.id, option.displayName, dictation.languageSelection == .fixed(option.id))
        }

        VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
            if hasDraft {
                Text(store.draft)
                    .font(ZDRTypography.control)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, ZDRSpacing.sm)
                    .padding(.vertical, ZDRSpacing.xs)
                    .background(ZDRColor.surface, in: inputShape)
                    .zdrHairlineBorder(in: inputShape, color: ZDRColor.hairline)
                    .accessibilityIdentifier("agent.dictationPreview")
            }

            ZDRVoiceWaveformView(
                audioLevel: dictation.audioLevel,
                isListening: dictation.isDictating,
                isPaused: dictation.isPaused,
                elapsedSeconds: dictation.elapsedSeconds,
                languageBadge: dictation.languageBadgeLabel,
                languageOptions: languageOptions,
                onSelectLanguage: onSelectLanguage,
                canSend: hasDraft && acceptsInput && !isBusy,
                onTogglePause: onTogglePause,
                onDiscard: onDiscard,
                onSend: onSend,
                onStop: onStop
            )
            .accessibilityIdentifier("agent.voiceWaveform")
        }
        .padding(.horizontal, ZDRSpacing.screenMargin)
        .padding(.vertical, ZDRSpacing.xs)
    }
}

// MARK: - Runs

struct HostedAgentRunsView: View {
    @Bindable var store: HostedAgentStore

    @Environment(\.colorScheme) private var colorScheme

    private var groupedListBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    private var groupedRowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    internal func handleStopRunFromList() {
        Task { await store.stopActiveRun() }
    }

    internal func handleRefreshRuns() async {
        await store.refreshAll()
    }

    var body: some View {
        List {
            if store.runs.isEmpty {
                ContentUnavailableView(
                    "No runs yet",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Runs appear here after your agent works.")
                )
                .listRowBackground(Color.clear)
            } else {
                ForEach(store.runs) { run in
                    HostedAgentRunRow(run: run, onStop: handleStopRunFromList)
                        .listRowBackground(groupedRowBackground)
                        .listRowSeparatorTint(ZDRColor.hairline)
                }
            }
        }
        .navigationTitle("Runs")
        .navigationBarTitleDisplayMode(.inline)
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(groupedListBackground)
        .zdrSoftScrollEdge()
        .refreshable(action: handleRefreshRuns)
    }
}

private struct HostedAgentRunRow: View {
    let run: HostedAgentRun
    let onStop: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    Text(run.state.displayName)
                        .font(.body.weight(.medium))
                        .foregroundStyle(stateColor)
                    if let started = HostedAgentDateParsing.parse(run.startedAt) {
                        Text(started, format: .dateTime.month(.abbreviated).day().hour().minute())
                            .font(.caption)
                            .foregroundStyle(ZDRColor.inkTertiary)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(run.toolCalls.formatted(.number)) tool calls")
                    Text("\(run.inputTokens.formatted(.number)) in · \(run.outputTokens.formatted(.number)) out").monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(ZDRColor.inkSecondary)
            } else {
                HStack {
                    Text(run.state.displayName)
                        .font(.body.weight(.medium))
                        .foregroundStyle(stateColor)
                    Spacer()
                    if let started = HostedAgentDateParsing.parse(run.startedAt) {
                        Text(started, format: .dateTime.month(.abbreviated).day().hour().minute())
                            .font(.caption)
                            .foregroundStyle(ZDRColor.inkTertiary)
                    }
                }
                HStack(spacing: ZDRSpacing.sm) {
                    Text("\(run.toolCalls.formatted(.number)) tool calls")
                    Text("\(run.inputTokens.formatted(.number)) in · \(run.outputTokens.formatted(.number)) out").monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(ZDRColor.inkSecondary)
            }

            if let error = run.error, !error.isEmpty {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(ZDRColor.dangerText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if run.state == .running {
                Button("Stop", action: onStop)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(ZDRColor.dangerText)
            }
        }
        .padding(.vertical, 2)
    }

    private var stateColor: Color {
        switch run.state {
        case .running: ZDRColor.warning
        case .ok: ZDRColor.positive
        case .failed: ZDRColor.dangerText
        case .stopped, .unknown: ZDRColor.inkSecondary
        }
    }
}

// MARK: - Layer-1 Opaque Capsule Buttons & Small Helpers

struct Layer1PrimaryCapsuleButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(ZDRTypography.control)
            .foregroundStyle(ZDRColor.primaryActionInk)
            .padding(.horizontal, ZDRSpacing.md)
            .frame(minHeight: ZDRSpacing.minTouchTarget)
            .background(ZDRColor.primaryActionFill, in: Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.84 : 1.0) : 0.45)
            .contentShape(Capsule())
    }
}

struct Layer1SecondaryCapsuleButtonStyle: ButtonStyle {
    var foreground: Color = ZDRColor.inkPrimary
    var minHeight: CGFloat = ZDRSpacing.minTouchTarget
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(ZDRTypography.control)
            .foregroundStyle(foreground)
            .padding(.horizontal, ZDRSpacing.md)
            .frame(minHeight: minHeight)
            .background(ZDRColor.surface, in: Capsule())
            .zdrHairlineBorder(in: Capsule(), color: ZDRColor.hairline)
            .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1.0) : 0.45)
            .contentShape(Capsule())
    }
}

private struct QuietThinkingStatus: View {
    let text: String
    let detail: String?

    var body: some View {
        HStack(spacing: ZDRSpacing.xs) {
            ProgressView().controlSize(.small)
            Text(detail.map { "\(text) · \($0)" } ?? text)
                .font(.footnote)
                .foregroundStyle(ZDRColor.inkSecondary)
                .monospacedDigit()
        }
    }
}
