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
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            HostedAgentView(store: store, onRequestSignIn: onRequestSignIn)
                .navigationTitle("Agent")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            dismiss()
                        } label: {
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
    var audioLevel: Double = 0
    var errorMessage: String?
    var errorRequiresSettings = false
    var detectedLocale: Locale?
    var languageSelection: ZDRVoiceLanguageSelection = .automatic
    private(set) var resolvedLocale: Locale

    @ObservationIgnored private let engine: any ZDRVoiceDictationEngine
    @ObservationIgnored private let userDefaults: UserDefaults
    @ObservationIgnored private let candidatesProvider: @Sendable ([String]) -> [Locale]
    @ObservationIgnored private var accumulator = ZDRVoiceTranscriptAccumulator()
    @ObservationIgnored private var dictationTask: Task<Void, Never>?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var isStopping = false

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

    func toggle(into store: HostedAgentStore) {
        if isDictating {
            stop(into: store)
        } else {
            start(into: store)
        }
    }

    func start(into store: HostedAgentStore) {
        generation &+= 1
        let activeGen = generation
        dictationTask?.cancel()
        dictationTask = nil
        isStopping = false
        errorMessage = nil
        errorRequiresSettings = false
        audioLevel = 0
        detectedLocale = nil
        accumulator = ZDRVoiceTranscriptAccumulator(baseDraft: store.draft)
        isDictating = true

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
                            self.detectedLocale = detected
                            self.rememberDetectedLocale(detected)
                        }
                    case .revisedSegment(let revised):
                        let composed = self.accumulator.replaceCurrentUtterance(revised)
                        store?.draft = composed
                    case .stopped:
                        let composed = self.accumulator.commitCurrentSegment()
                        store?.draft = composed
                        self.isDictating = false
                        self.isStopping = false
                        self.audioLevel = 0
                    }
                }
                if let self, self.generation == activeGen {
                    let composed = self.accumulator.commitCurrentSegment()
                    store?.draft = composed
                    self.isDictating = false
                    self.isStopping = false
                    self.audioLevel = 0
                }
            } catch is CancellationError {
                if let self, self.generation == activeGen {
                    self.isDictating = false
                    self.isStopping = false
                    self.audioLevel = 0
                }
            } catch {
                guard let self, self.generation == activeGen else { return }
                let mapped = ZDRVoiceDictationHelpers.mapRecognitionError(error)
                let composed = self.accumulator.commitCurrentSegment()
                store?.draft = composed
                self.isDictating = false
                self.isStopping = false
                self.audioLevel = 0
                if mapped != .cancelled {
                    self.errorMessage = mapped.localizedDescription
                    self.errorRequiresSettings = mapped.requiresSettingsPermission
                }
            }
        }
    }

    func stop(into store: HostedAgentStore) {
        guard isDictating || dictationTask != nil else { return }
        let activeGen = generation
        isDictating = false
        isStopping = true
        audioLevel = 0
        let activeEngine = engine
        let runningTask = dictationTask
        Task { @MainActor [weak self, weak store] in
            await activeEngine.stopDictation()
            guard let self, self.generation == activeGen else { return }
            for _ in 0..<8 {
                if !self.isStopping || self.generation != activeGen {
                    break
                }
                await Task.yield()
            }
            guard self.generation == activeGen else { return }
            store?.draft = self.accumulator.commitCurrentSegment()
            self.isStopping = false
            runningTask?.cancel()
            if self.dictationTask == runningTask {
                self.dictationTask = nil
            }
        }
    }

    func cancel() {
        let wasActive = isDictating || isStopping || dictationTask != nil
        generation &+= 1
        dictationTask?.cancel()
        dictationTask = nil
        isDictating = false
        isStopping = false
        audioLevel = 0
        guard wasActive else { return }
        let activeEngine = engine
        Task.detached(priority: .utility) {
            await activeEngine.cancelDictation()
        }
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
        initialSystemNotificationAuth: UNAuthorizationStatus = .notDetermined,
        initialDictation: HostedAgentVoiceDictationController? = nil
    ) {
        self.store = store
        self.onRequestSignIn = onRequestSignIn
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
                if !store.pendingApprovals.isEmpty {
                    approvalSection
                }
                conversationSection
                if let agent = store.agent {
                    controlSection(for: agent)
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
            .refreshable {
                await store.refreshAll()
                await refreshSystemNotificationStatus()
            }
            .task {
                await store.refreshIfIdle()
                await refreshSystemNotificationStatus()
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

    private func openValidatedExternalURL(_ url: URL) {
        guard url.scheme?.lowercased() == "https",
              let validated = SafeURLValidator.validateExternalLink(url.absoluteString) else {
            return
        }
        openURL(validated.url)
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
                    Label("Sign in to ZDR.sh", systemImage: "person.crop.circle.badge.questionmark")
                } description: {
                    Text("Your agent runs on your ZDR account. Sign in to see its state and talk to it.")
                } actions: {
                    if let onRequestSignIn {
                        Button("Sign in") {
                            onRequestSignIn()
                        }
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
                        Button("Stop") {
                            Task { await store.stopTurn() }
                        }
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
                    Button {
                        Task { await store.refreshAll() }
                    } label: {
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
                Button {
                    Task { await store.setPaused(false) }
                } label: {
                    HStack(spacing: ZDRSpacing.sm) {
                        rowIcon("play.fill")
                        Text("Resume agent")
                            .font(.body)
                            .foregroundStyle(ZDRColor.inkPrimary)
                    }
                }
                .disabled(store.isWorkingOnAgent)
            } else {
                Button {
                    Task { await store.setPaused(true) }
                } label: {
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
                Button("Rebuild agent") {
                    Task { await store.rebuild() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Rebuilding restarts the agent environment and may interrupt active work.")
            }

            Button {
                Task { await store.refreshAll() }
            } label: {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon("arrow.clockwise")
                    Text("Refresh")
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                }
            }
            .disabled(store.isLoading)

            Button(role: .destructive) {
                showingDeleteConfirmation = true
            } label: {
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
                Button("Delete agent", role: .destructive) {
                    Task { await store.deleteAgent() }
                }
                Button("Keep it", role: .cancel) {}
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
                        {
                            guard !store.isSending, !store.isStreaming else { return }
                            store.draft = promptText
                            Task { await store.send() }
                        }
                    }
                )
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 3, leading: ZDRSpacing.md, bottom: 3, trailing: ZDRSpacing.md))
                .listRowBackground(Color.clear)
            }

            if store.isStreaming {
                VStack(alignment: .leading, spacing: ZDRSpacing.xxs) {
                    if !store.liveReasoning.isEmpty {
                        ZDRReasoningDisclosure(
                            reasoningText: store.liveReasoning,
                            isStreaming: store.liveDraft.isEmpty,
                            onCopy: { SafePasteboard.copySensitive($0) }
                        )
                        .accessibilityIdentifier("agent.liveReasoning")
                    }

                    if let toolCaption = Self.toolEventCaption(for: store.lastToolEvent) {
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
                            onCopyCode: { SafePasteboard.copySensitive($0) },
                            onOpenSafeURL: openValidatedExternalURL
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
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
                        Text("Approve, finished and attention events.")
                            .font(.footnote)
                            .foregroundStyle(ZDRColor.inkSecondary)
                    }
                }
            }
            .tint(ZDRColor.positive)
            .accessibilityIdentifier("agent.notificationsToggle")

            if systemNotificationAuth == .denied {
                HStack(alignment: .center, spacing: ZDRSpacing.sm) {
                    rowIcon("bell.slash", color: ZDRColor.warning)
                    Text("Notifications are turned off in Settings.")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: ZDRSpacing.xs)
                    #if canImport(UIKit)
                    Button("Open Settings") {
                        if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                            openURL(settingsURL)
                        }
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .accessibilityIdentifier("agent.openNotificationSettingsButton")
                    #endif
                }
            }
        } header: {
            sectionHeader("Notifications")
        } footer: {
            Text("Local notifications alert you when your agent needs approval or finishes a run.")
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    // MARK: Composer (Layer 1 Opaque Surface)

    private var composerBar: some View {
        let acceptsInput = store.agent?.state.isAcceptingTurns != false
        let isBusy = store.isStreaming || store.activeRun != nil

        return VStack(spacing: ZDRSpacing.xs) {
            ZDRHairlineDivider()

            if let errorMessage = dictation.errorMessage, !errorMessage.isEmpty {
                #if canImport(UIKit)
                if dictation.errorRequiresSettings {
                    ZDRSectionNotice(
                        systemImage: "mic.slash",
                        message: errorMessage,
                        tone: .warning,
                        actionTitle: "Open Settings",
                        onAction: {
                            if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                                openURL(settingsURL)
                            }
                        },
                        secondaryActionTitle: "Dismiss",
                        onSecondaryAction: {
                            dictation.errorMessage = nil
                            dictation.errorRequiresSettings = false
                        }
                    )
                    .padding(.horizontal, ZDRSpacing.screenMargin)
                } else {
                    ZDRSectionNotice(
                        systemImage: "mic.slash",
                        message: errorMessage,
                        tone: .warning,
                        actionTitle: "Dismiss",
                        onAction: {
                            dictation.errorMessage = nil
                            dictation.errorRequiresSettings = false
                        }
                    )
                    .padding(.horizontal, ZDRSpacing.screenMargin)
                }
                #else
                ZDRSectionNotice(
                    systemImage: "mic.slash",
                    message: errorMessage,
                    tone: .warning,
                    actionTitle: "Dismiss",
                    onAction: {
                        dictation.errorMessage = nil
                        dictation.errorRequiresSettings = false
                    }
                )
                .padding(.horizontal, ZDRSpacing.screenMargin)
                #endif
            }

            if dictation.isDictating {
                Group {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .trailing, spacing: ZDRSpacing.xxs) {
                            hostedDictationLanguageBadge
                            ZDRVoiceWaveformView(
                                audioLevel: dictation.audioLevel,
                                isListening: dictation.isDictating,
                                onStop: { dictation.stop(into: store) }
                            )
                            .accessibilityIdentifier("agent.voiceWaveform")
                        }
                    } else {
                        HStack(spacing: ZDRSpacing.xs) {
                            ZDRVoiceWaveformView(
                                audioLevel: dictation.audioLevel,
                                isListening: dictation.isDictating,
                                onStop: { dictation.stop(into: store) }
                            )
                            .accessibilityIdentifier("agent.voiceWaveform")

                            hostedDictationLanguageBadge
                        }
                    }
                }
                .padding(.horizontal, ZDRSpacing.screenMargin)
                .padding(.vertical, ZDRSpacing.xs)
            } else {
                HStack(alignment: .bottom, spacing: ZDRSpacing.xs) {
                    TextField("Message \(store.agent?.name ?? "your agent")", text: $store.draft, axis: .vertical)
                        .font(ZDRTypography.control)
                        .lineLimit(1...5)
                        .padding(.horizontal, ZDRSpacing.sm)
                        .padding(.vertical, 10)
                        .frame(minHeight: ZDRSpacing.minTouchTarget)
                        .background(ZDRColor.surface, in: RoundedRectangle(cornerRadius: ZDRRadius.composer, style: .continuous))
                        .zdrHairlineBorder(in: RoundedRectangle(cornerRadius: ZDRRadius.composer, style: .continuous), color: ZDRColor.hairline)
                        .focused($composerFocused)
                        .disabled(!acceptsInput)
                        .accessibilityIdentifier("agent.composerField")

                    if !isBusy {
                        Button {
                            composerFocused = false
                            dictation.toggle(into: store)
                        } label: {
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

                    Button {
                        if isBusy {
                            Task { await store.stopTurn() }
                        } else {
                            composerFocused = false
                            Task { await store.send() }
                        }
                    } label: {
                        Image(systemName: actionSymbol)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(ZDRColor.primaryActionInk)
                            .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                            .background(ZDRColor.primaryActionFill, in: Circle())
                            .opacity(canSend ? 1.0 : 0.35)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .accessibilityLabel(Text(isBusy ? "Stop" : "Send"))
                    .accessibilityIdentifier("agent.sendButton")
                }
                .padding(.horizontal, ZDRSpacing.screenMargin)
                .padding(.vertical, ZDRSpacing.xs)
            }
        }
        .background(groupedListBackground)
    }

    private var hostedDictationLanguageBadge: some View {
        Text(dictation.languageBadgeLabel)
            .font(ZDRTypography.metadata.weight(.medium))
            .foregroundStyle(ZDRColor.inkSecondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, ZDRSpacing.xs)
            .padding(.vertical, 6)
            .background(ZDRColor.surfaceElevated, in: Capsule())
            .zdrHairlineBorder(in: Capsule(), color: ZDRColor.hairline)
            .accessibilityIdentifier("agent.voiceLanguageBadge")
    }

    private var canSend: Bool {
        if store.isStreaming || store.activeRun != nil { return true }
        return !store.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var actionSymbol: String {
        if store.isStreaming || store.activeRun != nil {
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

private struct HostedAgentCreateView: View {
    let isWorking: Bool
    let onCreate: (String, String) async -> Void

    @State private var name = ""
    @State private var purpose = ""

    var body: some View {
        VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
            TextField("Name", text: $name)
                .textContentType(.nickname)
                .autocorrectionDisabled()
                .accessibilityIdentifier("agent.nameField")
            TextField("What should it work on?", text: $purpose, axis: .vertical)
                .lineLimit(1...3)
                .accessibilityIdentifier("agent.purposeField")

            Button {
                let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedPurpose = purpose.trimmingCharacters(in: .whitespacesAndNewlines)
                Task {
                    await onCreate(
                        trimmedName.isEmpty ? "Assistant" : trimmedName,
                        trimmedPurpose
                    )
                }
            } label: {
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

private struct HostedAgentApprovalRow: View {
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

    private func denyButton(fullWidth: Bool) -> some View {
        Button(role: .destructive) {
            onDecision(.deny)
        } label: {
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
                useLayer1OpaqueSurface: true
            ) {
                onDecision(.allow)
            }
            .frame(maxWidth: fullWidth ? .infinity : 220)
            .accessibilityIdentifier("agent.holdToAllowButton")
        } else {
            Button {
                onDecision(.allow)
            } label: {
                Text("Allow once")
                    .frame(maxWidth: fullWidth ? .infinity : nil)
            }
            .buttonStyle(Layer1PrimaryCapsuleButtonStyle())
            .accessibilityIdentifier("agent.allowButton")
        }
    }
}

// MARK: - Message row

private struct HostedAgentMessageRow: View {
    let message: HostedAgentMessage
    let onOpenSafeURL: (URL) -> Void
    let onRetry: (() -> Void)?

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
                    .contextMenu {
                        if !message.text.isEmpty {
                            Button {
                                SafePasteboard.copySensitive(message.text)
                            } label: {
                                Label("Copy message", systemImage: "doc.on.doc")
                            }
                        }
                    }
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
                        Button {
                            onRetry()
                        } label: {
                            Label("Try again", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(Layer1SecondaryCapsuleButtonStyle())
                        .accessibilityIdentifier("agent.retryMessageButton")
                    }
                }
                .contextMenu {
                    if !message.text.isEmpty {
                        Button {
                            SafePasteboard.copySensitive(message.text)
                        } label: {
                            Label("Copy response", systemImage: "doc.on.doc")
                        }
                    }
                }
            } else if !message.text.isEmpty || message.state == .stopped {
                VStack(alignment: .leading, spacing: 2) {
                    if !message.text.isEmpty {
                        EditorialMarkdownView(
                            markdown: message.text,
                            isStreaming: false,
                            streamID: "hosted-\(message.id)",
                            onCopyCode: { SafePasteboard.copySensitive($0) },
                            onOpenSafeURL: onOpenSafeURL
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contextMenu {
                            Button {
                                SafePasteboard.copySensitive(message.text)
                            } label: {
                                Label("Copy response", systemImage: "doc.on.doc")
                            }
                        }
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
                    HostedAgentRunRow(run: run) {
                        Task { await store.stopActiveRun() }
                    }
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
        .refreshable {
            await store.refreshAll()
        }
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

private struct Layer1PrimaryCapsuleButtonStyle: ButtonStyle {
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

private struct Layer1SecondaryCapsuleButtonStyle: ButtonStyle {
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
