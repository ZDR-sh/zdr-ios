import ImageIO
import Observation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

/// Calm, read-only status shown in the composer while a paired computer is
/// connecting or automatically reconnecting. Kept as a pure value so the states
/// can be unit-tested without rendering SwiftUI.
struct RootConnectionStatusNotice: Equatable {
    let systemImage: String
    let message: String
    let actionTitle: String?
    let showsSwitch: Bool
}

/// Screen 1: Main Agent Canvas.
/// Strict 2-layer Liquid Glass separation: floating top bar and bottom composer use
/// Liquid Glass; the conversation stream, prose, user bubbles, tools, diffs, and starter
/// cards stay completely opaque on `ZDRColor.canvas` for razor-sharp legibility.
/// Hosts the interactive full-height Slide-Over Sessions Sidebar from the leading edge.
///
/// Observation isolation guarantee:
/// `RootAgentView.body` NEVER reads `coordinator.messages`, `coordinator.thinkingElapsedSeconds`,
/// `coordinator.activeStatusVerb`, `coordinator.isGenerating`, or `coordinator.composerDraft`.
/// High-frequency streaming updates stay strictly confined inside `IsolatedConversationStreamView`
/// and `IsolatedThinkingRowView`, ensuring `IsolatedTopBarView` and `IsolatedComposerBarView`
/// have ZERO re-renders and ZERO Liquid Glass flicker during token streaming.
struct RootAgentView: View {
    @Bindable var coordinator: HarnessCoordinator

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled
    @Environment(\.openURL) private var openURL

    @FocusState private var isComposerFocused: Bool

    private let initialIsNearBottom: Bool
    @State private var canvasState: RootCanvasUIState
    @State private var sidebarDetentHapticTick = 0
    @State private var containerWidth: CGFloat = 393

    init(
        coordinator: HarnessCoordinator,
        initialIsNearBottom: Bool = true,
        initialExpandedDiff: ExpandedDiffPayload? = nil,
        initialLightboxImage: LightboxImagePayload? = nil,
        initialPendingExternalURL: ValidatedExternalURL? = nil,
        initialHasLaunched: Bool? = nil
    ) {
        self.coordinator = coordinator
        self.initialIsNearBottom = initialIsNearBottom
        _canvasState = State(
            initialValue: RootCanvasUIState(
                expandedDiff: initialExpandedDiff,
                lightboxImage: initialLightboxImage,
                pendingExternalURL: initialPendingExternalURL,
                hasMessages: !coordinator.messages.isEmpty,
                hasComposerDraft: !coordinator.composerDraft.isEmpty,
                hasSessionChanges: !coordinator.sessionDiffs.isEmpty || !coordinator.checkpoints.isEmpty,
                hasLaunched: initialHasLaunched ?? ZDRAppSessionController.isQASceneActive(),
                onDeviceActionFailed: Self.makeDeviceActionFailureHandler(coordinator: coordinator)
            )
        )
    }

    private var isSidebarOpen: Bool {
        coordinator.activeSheet == .sessionDrawer
    }

    private var isShowingOnboarding: Bool {
        coordinator.shouldPresentOnboarding
    }

    /// Routes all non-sidebar sheets through native `.sheet(item:)` while letting
    /// `.sessionDrawer` drive the integrated interactive Slide-Over Sidebar.
    private var modalSheetBinding: Binding<ActiveCoordinatorSheet?> {
        Binding(
            get: { RootCanvasUIState.modalSheet(from: coordinator.activeSheet) },
            set: { RootCanvasUIState.applyModalSheet($0, to: coordinator) }
        )
    }

    nonisolated static func sidebarProgress(for width: CGFloat, isOpen: Bool, dragTranslation: CGFloat) -> CGFloat {
        guard width > 0 else { return isOpen ? 1 : 0 }
        if isOpen {
            return max(0, min(1, 1 + dragTranslation / width))
        }
        return max(0, min(1, dragTranslation / width))
    }

    nonisolated static func shouldOpenSidebar(translationX: CGFloat, predictedX: CGFloat, width: CGFloat) -> Bool {
        translationX > width * 0.28 || predictedX > width * 0.45
    }

    nonisolated static func shouldCloseSidebar(translationX: CGFloat, predictedX: CGFloat, width: CGFloat) -> Bool {
        translationX < -width * 0.28 || predictedX < -width * 0.45
    }

    nonisolated static func isLeadingEdgeOpenDrag(startX: CGFloat, translation: CGSize) -> Bool {
        startX <= 24
            && translation.width > 0
            && abs(translation.width) > abs(translation.height) * 1.4
    }

    nonisolated static func isHorizontalCloseDrag(translation: CGSize) -> Bool {
        translation.width < 0
            && abs(translation.width) > abs(translation.height) * 1.35
    }

    private func sidebarProgress(for width: CGFloat) -> CGFloat {
        canvasState.sidebarDrag.progress(for: width, isOpen: isSidebarOpen)
    }

    internal func openSidebar() {
        isComposerFocused = false
        sidebarDetentHapticTick += 1
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            canvasState.openSidebar(on: coordinator)
        }
    }

    internal func closeSidebar() { closeSidebar(after: {}) }

    internal func closeSidebar(after action: () -> Void) {
        sidebarDetentHapticTick += 1
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            canvasState.closeSidebar(on: coordinator, after: action)
        }
    }

    internal func finishCloseDrag(translationX: CGFloat, predictedX: CGFloat, width: CGFloat) {
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            if canvasState.finishCloseDrag(
                on: coordinator,
                translationX: translationX,
                predictedX: predictedX,
                width: width
            ) {
                sidebarDetentHapticTick += 1
            }
        }
    }

    internal func handleSidebarSelectSession(_ session: ConversationSession) {
        closeSidebar { coordinator.openSession(session) }
    }

    internal func handleSidebarSelectRemoteSession(_ summary: SessionSummaryView) {
        closeSidebar {
            Task { await coordinator.openRemoteSession(summary) }
        }
    }

    internal func handleSidebarNewSession() {
        closeSidebar { coordinator.startNewSession() }
    }

    internal func handleSidebarOpenSettings() {
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            canvasState.openSettingsFromSidebar(on: coordinator)
        }
    }

    internal func handleSidebarOpenSignIn() {
        closeSidebar()
        canvasState.showDeviceLogin = true
    }

    internal func handleSidebarOpenAccount() {
        isComposerFocused = false
        canvasState.sidebarDrag.reset()
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            coordinator.activeSheet = .accountHub
        }
    }

    internal func handleSidebarCloseDragChanged(translationX: CGFloat, sidebarWidth: CGFloat) {
        canvasState.sidebarDrag.updateCloseDrag(
            isSidebarOpen: isSidebarOpen,
            translationX: translationX,
            width: sidebarWidth
        )
    }

    internal func handleScrimCloseDragChanged(translation: CGSize, sidebarWidth: CGFloat) {
        guard Self.isHorizontalCloseDrag(translation: translation) else { return }
        handleSidebarCloseDragChanged(translationX: translation.width, sidebarWidth: sidebarWidth)
    }

    internal func handleOpenExternalLink(_ validated: ValidatedExternalURL, urlOpener: ((URL) -> Void)? = nil) {
        ZDRURLOpening.open(validated.url, using: openURL, override: urlOpener)
        canvasState.pendingExternalURL = nil
    }

    internal func handleCancelExternalLink() {
        canvasState.pendingExternalURL = nil
    }

    internal func handleKeyboardNewConversation() {
        isComposerFocused = false
        coordinator.startNewSession()
    }

    internal func handleKeyboardOpenTargets() {
        isComposerFocused = false
        coordinator.activeSheet = .harnessSwitcher
    }

    internal func handleKeyboardFindInConversation() {
        guard canvasState.hasMessages else { return }
        isComposerFocused = false
        canvasState.requestFindInConversation()
    }

    internal func handleKeyboardOpenSettings() {
        isComposerFocused = false
        coordinator.activeSheet = .settings
    }

    internal func handleKeyboardToggleSessions() {
        if isSidebarOpen {
            closeSidebar()
        } else {
            openSidebar()
        }
    }

    internal func handleDismissComposerFocus() {
        isComposerFocused = false
    }

    internal func handleOpenDeviceLoginFromComposer() {
        isComposerFocused = false
        canvasState.showDeviceLogin = true
    }

    internal func handleRegenerateLightboxImage(_ payload: LightboxImagePayload) {
        guard !coordinator.isGenerating,
              let messageID = payload.messageID,
              let imageID = payload.imageItemID else { return }
        canvasState.requestScrollToBottom()
        Task { await coordinator.regenerateImage(messageID: messageID, imageID: imageID) }
    }

    internal func handleSheetDismissed() {
        canvasState.flushPendingSheetTransitionAfterDismiss(on: coordinator)
    }

    internal func handleActiveSheetChange(oldSheet: ActiveCoordinatorSheet?, newSheet: ActiveCoordinatorSheet?) {
        if newSheet != nil {
            isComposerFocused = false
        }
        if oldSheet == .pairing && newSheet != .pairing {
            switch coordinator.pairingState {
            case .connecting, .verifying:
                Task { await coordinator.cancelPendingPairing() }
            default:
                break
            }
        }
    }

    var body: some View {
        let sidebarWidth = min(max(containerWidth, 240) * 0.85, 348)
        let progress = sidebarProgress(for: sidebarWidth)

        ZStack(alignment: .leading) {
            mainCanvasContent
                .offset(x: reduceMotion ? 0 : progress * min(sidebarWidth * 0.22, 68))
                .allowsHitTesting(!isSidebarOpen && !isShowingOnboarding)
                .accessibilityHidden(isSidebarOpen || isShowingOnboarding)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 14, coordinateSpace: .global)
                        .onChanged { value in
                            handleEdgeOpenDragChanged(startX: value.startLocation.x, translation: value.translation, sidebarWidth: sidebarWidth)
                        }
                        .onEnded { value in
                            handleEdgeOpenDragEnded(translationX: value.translation.width, predictedX: value.predictedEndTranslation.width, sidebarWidth: sidebarWidth)
                        }
                )

            // Dimmed depth scrim over canvas while sidebar is open or dragging
            if progress > 0.001 {
                let scrimMaxOpacity = colorScheme == .dark ? 0.62 : 0.28
                Color.black
                    .opacity(scrimMaxOpacity * Double(progress))
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        closeSidebar()
                    }
                    .gesture(sidebarCloseDragGesture(sidebarWidth: sidebarWidth))
                    .accessibilityLabel(Text("Close sessions sidebar"))
                    .accessibilityAddTraits(.isButton)
            }

            // Full-height curated Slide-Over Sessions Sidebar
            if isSidebarOpen || progress > 0.001 {
                SessionSidebarView(
                    coordinator: coordinator,
                    onClose: closeSidebar,
                    onSelectSession: handleSidebarSelectSession,
                    onSelectRemoteSession: handleSidebarSelectRemoteSession,
                    onNewSession: handleSidebarNewSession,
                    onOpenSettings: handleSidebarOpenSettings,
                    onOpenSignIn: handleSidebarOpenSignIn,
                    onOpenAccount: handleSidebarOpenAccount,
                    onCloseDragChanged: { translationX in
                        handleSidebarCloseDragChanged(translationX: translationX, sidebarWidth: sidebarWidth)
                    },
                    onCloseDragEnded: { translationX, predictedX in
                        finishCloseDrag(
                            translationX: translationX,
                            predictedX: predictedX,
                            width: sidebarWidth
                        )
                    }
                )
                .frame(width: sidebarWidth)
                .offset(x: -sidebarWidth * (1 - progress))
                .shadow(color: Color.black.opacity(0.22 * Double(progress)), radius: 20, x: 4, y: 0)
            }

            // Seamless First-Run Onboarding Setup Flow (dissolves cleanly into live canvas;
            // never blocks PrivacyOverlayWindow at UIWindow.Level.alert + 1)
            if isShowingOnboarding {
                OnboardingSetupView(
                    coordinator: coordinator,
                    onPairComputer: handleOnboardingPairComputer,
                    onComplete: handleOnboardingComplete
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .opacity.combined(with: .scale(scale: 0.985))
                )
                .zIndex(10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            if newWidth > 0 && abs(newWidth - containerWidth) > 0.5 {
                containerWidth = newWidth
            }
        }
        .animation(
            canvasState.sidebarDrag.isDragging ? nil : ZDRMotion.snappy(reduceMotion: reduceMotion),
            value: isSidebarOpen
        )
        .animation(
            ZDRMotion.smooth(reduceMotion: reduceMotion),
            value: isShowingOnboarding
        )
        .sheet(
            item: modalSheetBinding,
            onDismiss: handleSheetDismissed,
            content: sheetContent
        )
        .background {
            Color.clear
                .sheet(item: $canvasState.expandedDiff, content: FullScreenDiffSheet.init(payload:))
        }
        .background {
            Color.clear
                .sheet(isPresented: $canvasState.showDeviceLogin) {
                    DeviceLoginSheetView(coordinator: coordinator)
                }
        }
        .background {
            Color.clear
                .sheet(isPresented: $canvasState.showSessionChanges) {
                    SessionChangesSheetView(coordinator: coordinator)
                }
        }
        .fullScreenCover(item: $canvasState.lightboxImage) { payload in
            ImageLightboxView(
                payload: payload,
                isGenerating: coordinator.isGenerating,
                onRegenerate: (payload.messageID != nil && payload.imageItemID != nil) ? {
                    handleRegenerateLightboxImage(payload)
                } : nil
            )
        }
        .onChange(of: coordinator.activeSessionID) { _, _ in
            canvasState.resetTransientOverlays()
            isComposerFocused = false
        }
        .background {
            keyboardShortcutBridges
        }
        .onChange(of: coordinator.activeSheet) { oldSheet, newSheet in
            handleActiveSheetChange(oldSheet: oldSheet, newSheet: newSheet)
        }
        .alert(
            "Open external link?",
            isPresented: Binding(
                get: { canvasState.pendingExternalURL != nil },
                set: { if !$0 { canvasState.pendingExternalURL = nil } }
            ),
            presenting: canvasState.pendingExternalURL
        ) { validated in
            Button("Open in Safari") { handleOpenExternalLink(validated) }
            Button("Cancel", role: .cancel, action: handleCancelExternalLink)
        } message: { validated in
            Text(Self.externalLinkConfirmationMessage(for: validated))
        }
        .zdrSensoryFeedback(.impact(weight: .light, intensity: 0.55), trigger: sidebarDetentHapticTick, enabled: hapticsEnabled)
        .onAppear {
            canvasState.markLaunched()
        }
        .onDisappear {
            canvasState.cancelCopyReset()
        }
    }

    @ViewBuilder
    private var keyboardShortcutBridges: some View {
        if !isShowingOnboarding {
            Group {
                Button("New conversation", action: handleKeyboardNewConversation)
                    .keyboardShortcut("n", modifiers: .command)

                Button("Targets", action: handleKeyboardOpenTargets)
                    .keyboardShortcut("k", modifiers: .command)

                Button("Find in conversation", action: handleKeyboardFindInConversation)
                    .keyboardShortcut("f", modifiers: .command)

                Button("Settings", action: handleKeyboardOpenSettings)
                    .keyboardShortcut(",", modifiers: .command)

                Button("Toggle sessions", action: handleKeyboardToggleSessions)
                    .keyboardShortcut("s", modifiers: [.command, .shift])
            }
            .frame(width: 0, height: 0)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    internal func sheetContent(for sheet: ActiveCoordinatorSheet) -> some View {
        switch sheet {
        case .harnessSwitcher:
            TargetsSheetView(
                coordinator: coordinator,
                onRequestSheetTransition: { nextSheet in
                    canvasState.queueActiveSheetTransition(to: nextSheet, on: coordinator)
                }
            )
        case .approval:
            ApprovalSheetView(coordinator: coordinator)
        case .pairing:
            PairingSheetView(coordinator: coordinator)
        case .sessionDrawer:
            EmptyView()
        case .settings:
            SettingsSheetView(
                coordinator: coordinator,
                onRequestSheetTransition: { nextSheet in
                    canvasState.queueActiveSheetTransition(to: nextSheet, on: coordinator)
                }
            )
        case .cloudSandboxDetail(let boxID):
            CloudSandboxDetailSheetView(coordinator: coordinator, boxID: boxID)
        case .createCloudSandbox:
            CreateCloudSandboxSheetView(coordinator: coordinator)
        case .accountHub:
            AccountHubSheetView(
                coordinator: coordinator,
                onOpenTargets: {
                    canvasState.queueActiveSheetTransition(to: .harnessSwitcher, on: coordinator)
                }
            )
        }
    }

    internal func handleEdgeOpenDragChanged(startX: CGFloat, translation: CGSize, sidebarWidth: CGFloat) {
        if canvasState.sidebarDrag.updateEdgeOpenDrag(
            isSidebarOpen: isSidebarOpen,
            hasActiveSheet: coordinator.activeSheet != nil || isShowingOnboarding,
            startX: startX,
            translation: translation,
            width: sidebarWidth
        ) {
            isComposerFocused = false
        }
    }

    internal func handleEdgeOpenDragEnded(translationX: CGFloat, predictedX: CGFloat, sidebarWidth: CGFloat) {
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            if canvasState.finishEdgeOpenDrag(
                on: coordinator,
                translationX: translationX,
                predictedX: predictedX,
                width: sidebarWidth
            ) {
                isComposerFocused = false
                sidebarDetentHapticTick += 1
            }
        }
    }

    private func sidebarCloseDragGesture(sidebarWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 16, coordinateSpace: .global)
            .onChanged { value in
                handleScrimCloseDragChanged(translation: value.translation, sidebarWidth: sidebarWidth)
            }
            .onEnded { value in
                finishCloseDrag(
                    translationX: value.translation.width,
                    predictedX: value.predictedEndTranslation.width,
                    width: sidebarWidth
                )
            }
    }

    internal func handleOnboardingPairComputer() {
        isComposerFocused = false
        coordinator.beginPairingSheet()
    }

    internal func handleOnboardingComplete() {
        withAnimation(ZDRMotion.smooth(reduceMotion: reduceMotion)) {
            coordinator.completeOnboarding()
        }
    }

    private var mainCanvasContent: some View {
        ZStack {
            ZDRColor.canvas
                .ignoresSafeArea()
                .onTapGesture(perform: handleDismissComposerFocus)

            IsolatedConversationStreamView(
                coordinator: coordinator,
                canvasState: canvasState,
                isComposerFocused: $isComposerFocused,
                initialIsNearBottom: initialIsNearBottom
            )
        }
        .safeAreaBar(edge: .top, spacing: 0) {
            IsolatedTopBarView(
                coordinator: coordinator,
                canvasState: canvasState,
                onOpenSidebar: openSidebar,
                onSelectTarget: handleKeyboardOpenTargets,
                onNewSession: handleKeyboardNewConversation
            )
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            IsolatedComposerBarView(
                coordinator: coordinator,
                canvasState: canvasState,
                isComposerFocused: $isComposerFocused,
                onOpenDeviceLogin: handleOpenDeviceLoginFromComposer,
                onOpenTargetSwitcher: handleKeyboardOpenTargets
            )
        }
    }

    // MARK: - Shared Pure Helpers

    func hasPrecedingUserPrompt(for assistantMessageID: String) -> Bool {
        Self.hasPrecedingUserPrompt(for: assistantMessageID, in: coordinator.messages)
    }

    nonisolated static func hasPrecedingUserPrompt(
        for assistantMessageID: String,
        in messages: [ChatMessage]
    ) -> Bool {
        guard let idx = messages.firstIndex(where: { $0.id == assistantMessageID }) else {
            return false
        }
        for i in stride(from: idx - 1, through: 0, by: -1) {
            let msg = messages[i]
            if msg.role == .user && !msg.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return true
            }
        }
        return false
    }

    func toolStatus(for tool: ToolCallItem) -> ZDRToolRowStatus {
        Self.toolStatus(for: tool)
    }

    nonisolated static func toolStatus(for tool: ToolCallItem) -> ZDRToolRowStatus {
        if tool.isRunning {
            return .running
        }
        if tool.isError {
            return .failed(summary: tool.summary.isEmpty ? "Failed" : tool.summary)
        }
        if let diff = tool.diff {
            return .diff(added: diff.addedLines, removed: diff.removedLines)
        }
        return .completed(summary: tool.summary.isEmpty ? nil : tool.summary)
    }

    nonisolated static func toolCommandPreview(for tool: ToolCallItem) -> String? {
        tool.commandPreview
    }

    nonisolated static func toolSearchText(for toolCalls: [ToolCallItem]) -> String? {
        guard !toolCalls.isEmpty else { return nil }
        var segments: [String] = []
        for tool in toolCalls {
            let title = tool.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty { segments.append(title) }
            let output = tool.output.trimmingCharacters(in: .whitespacesAndNewlines)
            if !output.isEmpty { segments.append(output) }
            if let diffText = tool.diff?.unifiedDiff.trimmingCharacters(in: .whitespacesAndNewlines),
               !diffText.isEmpty {
                segments.append(diffText)
            }
            let args = tool.argumentsPretty.trimmingCharacters(in: .whitespacesAndNewlines)
            if !args.isEmpty && args != "{}" {
                segments.append(args)
            }
        }
        guard !segments.isEmpty else { return nil }
        return segments.joined(separator: "\n")
    }

    nonisolated static func toolCallMatchesQuery(_ tool: ToolCallItem, query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if tool.title.localizedCaseInsensitiveContains(trimmed) { return true }
        if tool.output.localizedCaseInsensitiveContains(trimmed) { return true }
        if let diff = tool.diff?.unifiedDiff, diff.localizedCaseInsensitiveContains(trimmed) { return true }
        if tool.argumentsPretty != "{}" && tool.argumentsPretty.localizedCaseInsensitiveContains(trimmed) { return true }
        return false
    }

    nonisolated static func cloudSandboxState(for sandbox: CloudSandboxSummary?) -> ZDRCloudSandboxState {
        guard let sandbox else { return .running }
        return ZDRCloudSandboxState(rawState: sandbox.state, errorMessage: sandbox.stopReason)
    }

    /// Surfaces the transport's automatic reconnect progress instead of leaving
    /// the composer silent while the socket is down. Rendered only between
    /// attempts; failures and offline sends keep the existing error banner.
    nonisolated static func connectionStatusNotice(
        target: TargetSelection,
        targetName: String,
        connectionState: TransportConnectionState
    ) -> RootConnectionStatusNotice? {
        guard target.isHarness else { return nil }
        let trimmedName = targetName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmedName.isEmpty ? "your computer" : trimmedName
        switch connectionState {
        case .connecting:
            return RootConnectionStatusNotice(
                systemImage: "arrow.triangle.2.circlepath",
                message: "Connecting to \(name)...",
                actionTitle: nil,
                showsSwitch: true
            )
        case .handshaking:
            return RootConnectionStatusNotice(
                systemImage: "lock.shield",
                message: "Securing the connection to \(name)...",
                actionTitle: nil,
                showsSwitch: true
            )
        case .reconnecting(let attempt):
            let attemptSuffix = attempt > 1 ? " Attempt \(attempt)." : ""
            return RootConnectionStatusNotice(
                systemImage: "arrow.triangle.2.circlepath",
                message: "Reconnecting to \(name)...\(attemptSuffix) Your draft is saved.",
                actionTitle: "Retry now",
                showsSwitch: true
            )
        case .connected, .disconnected, .failed:
            return nil
        }
    }

    nonisolated static func planStepDisplayItems(from plan: PlanDocument?) -> [ZDRPlanStepDisplayItem] {
        guard let plan else { return [] }
        return plan.steps.map { step in
            ZDRPlanStepDisplayItem(
                id: step.index,
                title: step.title,
                completed: step.completed,
                files: step.files
            )
        }
    }

    nonisolated static func todoDisplayItems(from todos: [TodoItem]) -> [ZDRTodoDisplayItem] {
        todos.map { item in
            let status: ZDRTodoStatus = switch item.status {
            case .pending: .pending
            case .inProgress: .inProgress
            case .completed: .completed
            }
            return ZDRTodoDisplayItem(id: item.id, title: item.content, status: status)
        }
    }

    func effortLabel(_ effort: ReasoningEffort) -> String {
        Self.effortLabel(effort)
    }

    nonisolated static func effortLabel(_ effort: ReasoningEffort) -> String {
        switch effort {
        case .off: return "Off"
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        case .max: return "Max"
        }
    }

    nonisolated static var supportedAttachmentContentTypes: [UTType] {
        var types: [UTType] = [
            .pdf,
            .plainText,
            .sourceCode,
            .json,
            .yaml,
            .commaSeparatedText,
            .rtf,
            .html,
            .image,
            .data
        ]
        if let docx = UTType(filenameExtension: "docx") {
            types.insert(docx, at: 1)
        }
        return types
    }

    @MainActor
    static func addPickedPhotos(rawDataItems: [Data], into coordinator: HarnessCoordinator) {
        var hitLimit = false
        for rawData in rawDataItems {
            if coordinator.pendingPhotos.count >= 4 {
                hitLimit = true
                break
            }
            let jpegData = encodePickedPhotoJPEG(rawData)
            let filename = ZDRDeviceAttachmentExtractor.uniquePhotoFilename(
                existingNames: coordinator.pendingPhotos.map(\.filename)
            )
            coordinator.addPhoto(filename: filename, jpegData: jpegData)
        }
        if hitLimit {
            coordinator.bannerError = CanvasBannerError(
                kind: .general,
                message: "You can attach up to 4 photos per message.",
                retryable: true
            )
        }
    }

    /// Single-pass thumbnail downscale + bounded JPEG encoder safe to run off `@MainActor` (`P1.1`).
    /// Produces a JPEG within `AttachedPhotoItem.maxJPEGBytes` so `HarnessCoordinator.addPhoto`
    /// hits the O(1) pass-through fast path without decoding or re-encoding on the main thread.
    nonisolated static func encodePickedPhotoJPEG(
        _ rawData: Data,
        maxBytes: Int = AttachedPhotoItem.maxJPEGBytes
    ) -> Data {
        guard !rawData.isEmpty else { return rawData }
        guard let source = CGImageSourceCreateWithData(rawData as CFData, nil),
              CGImageSourceGetCount(source) > 0 else {
            return rawData
        }

        let maxDimensions: [CGFloat] = [1600, 1280, 960, 720, 512]
        let qualities: [CGFloat] = [0.80, 0.65, 0.50, 0.38]
        var smallestEncoded: Data?

        for maxDim in maxDimensions {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: false,
                kCGImageSourceThumbnailMaxPixelSize: maxDim
            ]
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                continue
            }
            for quality in qualities {
                let encoded = NSMutableData()
                guard let dest = CGImageDestinationCreateWithData(
                    encoded as CFMutableData,
                    UTType.jpeg.identifier as CFString,
                    1,
                    nil
                ) else {
                    continue
                }
                CGImageDestinationAddImage(
                    dest,
                    thumb,
                    [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
                )
                guard CGImageDestinationFinalize(dest) else { continue }
                let bytes = encoded as Data
                if smallestEncoded == nil || bytes.count < smallestEncoded!.count {
                    smallestEncoded = bytes
                }
                if bytes.count <= maxBytes {
                    return bytes
                }
            }
        }
        return smallestEncoded ?? rawData
    }

    /// Downscales and JPEG-encodes raw image bytes off `@MainActor` and returns a ready payload.
    nonisolated static func prepareAttachedPhoto(
        from rawData: Data,
        filename: String? = nil
    ) -> (filename: String?, jpegData: Data) {
        (filename: filename, jpegData: encodePickedPhotoJPEG(rawData))
    }

    /// Loads picked photos and downscales/JPEG-encodes them off `@MainActor` (`P1.1`).
    @MainActor
    static func importPickedPhotoItems(
        _ items: [PhotosPickerItem],
        into coordinator: HarnessCoordinator
    ) async {
        await importPickedPhotoPayloads(
            items,
            loadData: { try await $0.loadTransferable(type: Data.self) },
            into: coordinator
        )
    }

    @MainActor
    static func importPickedPhotoPayloads<Item: Sendable>(
        _ items: [Item],
        loadData: (Item) async throws -> Data?,
        into coordinator: HarnessCoordinator
    ) async {
        guard !items.isEmpty else { return }
        let originSessionID = coordinator.activeSessionID
        var rawPayloads: [Data] = []
        rawPayloads.reserveCapacity(items.count)
        var failedCount = 0
        for item in items {
            do {
                if let rawData = try await loadData(item), !rawData.isEmpty {
                    rawPayloads.append(rawData)
                } else {
                    failedCount += 1
                }
            } catch {
                failedCount += 1
            }
        }
        await addPickedPhotosOffMainActor(rawPayloads, originSessionID: originSessionID, into: coordinator)
        guard coordinator.activeSessionID == originSessionID else { return }
        if failedCount > 0 {
            if rawPayloads.isEmpty {
                coordinator.bannerError = CanvasBannerError(
                    kind: .general,
                    message: "Could not load the selected photo.",
                    retryable: true
                )
            } else if coordinator.bannerError == nil {
                coordinator.bannerError = CanvasBannerError(
                    kind: .general,
                    message: "Some selected photos could not be loaded.",
                    retryable: true
                )
            }
        }
    }

    @MainActor
    static func addPickedPhotosOffMainActor(
        _ rawPayloads: [Data],
        originSessionID: String,
        into coordinator: HarnessCoordinator
    ) async {
        guard !rawPayloads.isEmpty else { return }
        let encodedPhotos: [Data] = await Task.detached(priority: .userInitiated) {
            rawPayloads.map { encodePickedPhotoJPEG($0) }
        }.value
        guard coordinator.activeSessionID == originSessionID else { return }
        var hitLimit = false
        for jpegData in encodedPhotos {
            if coordinator.pendingPhotos.count >= 4 {
                hitLimit = true
                break
            }
            let filename = ZDRDeviceAttachmentExtractor.uniquePhotoFilename(
                existingNames: coordinator.pendingPhotos.map(\.filename)
            )
            coordinator.addPhoto(filename: filename, jpegData: jpegData)
        }
        if hitLimit {
            coordinator.bannerError = CanvasBannerError(
                kind: .general,
                message: "You can attach up to 4 photos per message.",
                retryable: true
            )
        }
    }

    @MainActor
    static func handleFileImporterResult(
        _ result: Result<[URL], any Error>,
        into coordinator: HarnessCoordinator,
        canvasState: RootCanvasUIState? = nil
    ) {
        switch result {
        case .success(let urls):
            Task { @MainActor in
                await importAttachedFilesAsync(from: urls, into: coordinator, canvasState: canvasState)
            }
        case .failure:
            coordinator.bannerError = CanvasBannerError(
                kind: .general,
                message: "Could not open the selected file.",
                retryable: true
            )
        }
    }

    nonisolated static func primarySandboxLifecycleAction(
        for state: ZDRCloudSandboxState
    ) -> CloudSandboxLifecycleAction? {
        switch state {
        case .running: .suspend
        case .suspended: .resume
        case .stopped, .failed: .start
        default: nil
        }
    }

    private enum PreparedImportedFile: Sendable {
        case text(
            suggestedName: String,
            content: String,
            wasTruncated: Bool,
            ocrPageCount: Int
        )
        case photo(suggestedName: String, jpegData: Data)
        case failure(ZDRDeviceAttachmentExtractionResult)
    }

    /// Reads security-scoped and iCloud-coordinated attachment URLs off `@MainActor`
    /// using `ZDRDeviceAttachmentExtractor` (PDF + Vision OCR, DOCX, RTF, HTML, images, text)
    /// and applies validated results on `@MainActor`.
    @MainActor
    static func importAttachedFilesAsync(
        from urls: [URL],
        into coordinator: HarnessCoordinator,
        canvasState: RootCanvasUIState? = nil
    ) async {
        let originSessionID = coordinator.activeSessionID
        let maxTextBytes = maxAttachmentTextBytes

        let prepared: [PreparedImportedFile] = await Task.detached(priority: .userInitiated) {
            var collected: [PreparedImportedFile] = []
            collected.reserveCapacity(urls.count)
            for url in urls {
                let name = url.lastPathComponent
                guard !name.isEmpty else { continue }
                let outcome = ZDRDeviceAttachmentExtractor.extract(
                    from: url,
                    maxTextBytes: maxTextBytes
                )
                switch outcome {
                case let .text(content, wasTruncated, _, ocrPageCount):
                    collected.append(
                        .text(
                            suggestedName: name,
                            content: content,
                            wasTruncated: wasTruncated,
                            ocrPageCount: ocrPageCount
                        )
                    )
                case let .image(data, suggestedFilename):
                    let preparedPhoto = prepareAttachedPhoto(from: data, filename: suggestedFilename)
                    collected.append(
                        .photo(
                            suggestedName: preparedPhoto.filename ?? name,
                            jpegData: preparedPhoto.jpegData
                        )
                    )
                case let failure:
                    collected.append(.failure(failure))
                }
            }
            return collected
        }.value

        guard coordinator.activeSessionID == originSessionID else { return }
        applyPreparedImportedFiles(prepared, into: coordinator, canvasState: canvasState)
    }

    @MainActor
    private static func applyPreparedImportedFiles(
        _ prepared: [PreparedImportedFile],
        into coordinator: HarnessCoordinator,
        canvasState: RootCanvasUIState?
    ) {
        var firstErrorMessage: String?
        var infoNotice: String?
        var importedAny = false

        for item in prepared {
            switch item {
            case let .text(suggestedName, content, wasTruncated, ocrPageCount):
                if coordinator.pendingAttachments.count >= 8 {
                    if firstErrorMessage == nil {
                        firstErrorMessage = "You can attach up to 8 files per message."
                    }
                    continue
                }
                let uniqueName = ZDRDeviceAttachmentExtractor.disambiguatedFilename(
                    suggestedName,
                    existingNames: coordinator.pendingAttachments
                )
                coordinator.addAttachment(name: uniqueName, textContent: content)
                importedAny = true
                if infoNotice == nil {
                    if ocrPageCount > 0 && wasTruncated {
                        let pageWord = ocrPageCount == 1 ? "page" : "pages"
                        infoNotice = "Extracted text from \(ocrPageCount) scanned \(pageWord) in \(uniqueName) (trimmed to 48 KB)."
                    } else if ocrPageCount > 0 {
                        let pageWord = ocrPageCount == 1 ? "page" : "pages"
                        infoNotice = "Extracted text from \(ocrPageCount) scanned \(pageWord) in \(uniqueName)."
                    } else if wasTruncated {
                        infoNotice = "Attached \(uniqueName) (trimmed to 48 KB)."
                    }
                }

            case let .photo(suggestedName, jpegData):
                if coordinator.pendingPhotos.count >= 4 {
                    if firstErrorMessage == nil {
                        firstErrorMessage = "You can attach up to 4 photos per message."
                    }
                    continue
                }
                let uniquePhotoName = ZDRDeviceAttachmentExtractor.uniquePhotoFilename(
                    preferredName: suggestedName,
                    existingNames: coordinator.pendingPhotos.map(\.filename)
                )
                coordinator.addPhoto(filename: uniquePhotoName, jpegData: jpegData)
                importedAny = true

            case let .failure(failure):
                let failureMessage = ZDRDeviceAttachmentExtractor.failureMessage(for: failure)
                if firstErrorMessage == nil {
                    firstErrorMessage = failureMessage
                }
                recordAttachmentExtractionFailureTelemetry(failure, message: failureMessage, into: coordinator)
            }
        }

        if let errorMessage = firstErrorMessage {
            coordinator.bannerError = CanvasBannerError(
                kind: .general,
                message: errorMessage,
                retryable: true
            )
        } else if importedAny, coordinator.bannerError?.kind == .general {
            coordinator.bannerError = nil
        }

        if let infoNotice {
            canvasState?.attachmentNotice = infoNotice
        } else if importedAny {
            canvasState?.attachmentNotice = nil
        }
    }

    @MainActor
    static func recordAttachmentExtractionFailureTelemetry(
        _ failure: ZDRDeviceAttachmentExtractionResult,
        message: String?,
        into coordinator: HarnessCoordinator
    ) {
        switch failure {
        case .text, .image:
            return
        default:
            break
        }
        coordinator.recordError(
            category: .tool,
            errorType: "tool.attachment_extract_failed",
            summary: message ?? "Attachment extraction failed"
        )
    }

    @MainActor
    static func makeDeviceActionFailureHandler(
        coordinator: HarnessCoordinator
    ) -> @MainActor (ZDRDeviceActionKind, String) -> Void {
        { [weak coordinator] kind, message in
            _ = kind
            coordinator?.recordError(
                category: .ui,
                errorType: "ui.device_action_failed",
                summary: message
            )
        }
    }

    static func bannerError(forPhotoSaveResult result: ZDRPhotoSaveResult) -> CanvasBannerError? {
        switch result {
        case .saved:
            return nil
        case .permissionDenied:
            return CanvasBannerError(
                kind: .general,
                message: "Allow photo library access in Settings to save pictures.",
                retryable: true,
                actionURL: URL(string: UIApplication.openSettingsURLString)
            )
        case .failed:
            return CanvasBannerError(
                kind: .general,
                message: "Could not save picture to Photos.",
                retryable: true
            )
        }
    }

    static func externalLinkConfirmationMessage(for validated: ValidatedExternalURL) -> String {
        if validated.isPunycodeHost {
            return "Destination host: \(validated.displayHost). This address contains internationalized characters. Confirm you trust this domain before opening."
        }
        return "Destination host: \(validated.displayHost)"
    }

    enum FileAttachmentReadResult: Equatable, Sendable {
        case text(String)
        case notRegularFile
        case fileTooLarge
        case binaryOrUnreadable
    }

    nonisolated static let maxAttachmentFileSizeBytes: Int = 2 * 1024 * 1024
    nonisolated static let maxAttachmentTextBytes: Int = 48 * 1024

    @MainActor
    static func importAttachedFiles(from urls: [URL], into coordinator: HarnessCoordinator) {
        let richExtensions: Set<String> = [
            "pdf", "docx", "rtf", "html", "htm",
            "png", "jpg", "jpeg", "heic", "heif", "webp", "gif", "bmp", "tif", "tiff"
        ]
        var firstRejection: FileAttachmentReadResult?
        var firstErrorMessage: String?
        var importedAny = false

        for url in urls {
            let name = url.lastPathComponent
            guard !name.isEmpty else { continue }

            if richExtensions.contains(url.pathExtension.lowercased()) {
                switch ZDRDeviceAttachmentExtractor.extract(
                    from: url,
                    maxTextBytes: maxAttachmentTextBytes
                ) {
                case let .text(content, _, _, _):
                    if coordinator.pendingAttachments.count >= 8 {
                        firstErrorMessage = firstErrorMessage ?? "You can attach up to 8 files per message."
                        continue
                    }
                    let uniqueName = ZDRDeviceAttachmentExtractor.disambiguatedFilename(
                        name,
                        existingNames: coordinator.pendingAttachments
                    )
                    coordinator.addAttachment(name: uniqueName, textContent: content)
                    importedAny = true
                case let .image(data, suggestedFilename):
                    if coordinator.pendingPhotos.count >= 4 {
                        firstErrorMessage = firstErrorMessage ?? "You can attach up to 4 photos per message."
                        continue
                    }
                    let prepared = prepareAttachedPhoto(from: data, filename: suggestedFilename)
                    let uniquePhotoName = ZDRDeviceAttachmentExtractor.uniquePhotoFilename(
                        preferredName: prepared.filename ?? name,
                        existingNames: coordinator.pendingPhotos.map(\.filename)
                    )
                    coordinator.addPhoto(filename: uniquePhotoName, jpegData: prepared.jpegData)
                    importedAny = true
                case let failure:
                    let failureMessage = ZDRDeviceAttachmentExtractor.failureMessage(for: failure)
                    firstErrorMessage = firstErrorMessage ?? failureMessage
                    recordAttachmentExtractionFailureTelemetry(failure, message: failureMessage, into: coordinator)
                }
                continue
            }

            switch readValidatedTextAttachment(
                from: url,
                maxFileSizeBytes: maxAttachmentFileSizeBytes,
                maxTextBytes: maxAttachmentTextBytes
            ) {
            case .text(let content):
                if coordinator.pendingAttachments.count >= 8 {
                    firstErrorMessage = firstErrorMessage ?? "You can attach up to 8 files per message."
                    continue
                }
                let uniqueName = ZDRDeviceAttachmentExtractor.disambiguatedFilename(
                    name,
                    existingNames: coordinator.pendingAttachments
                )
                coordinator.addAttachment(name: uniqueName, textContent: content)
                importedAny = true
            case let rejection:
                if firstRejection == nil {
                    firstRejection = rejection
                }
            }
        }

        if let errorMessage = firstErrorMessage {
            coordinator.bannerError = CanvasBannerError(
                kind: .general,
                message: errorMessage,
                retryable: true
            )
        } else if let rejection = firstRejection {
            coordinator.bannerError = bannerError(forAttachmentRejection: rejection)
        } else if importedAny, coordinator.bannerError?.kind == .general {
            coordinator.bannerError = nil
        }
    }

    static func bannerError(forAttachmentRejection rejection: FileAttachmentReadResult) -> CanvasBannerError? {
        switch rejection {
        case .text:
            return nil
        case .notRegularFile:
            return CanvasBannerError(
                kind: .general,
                message: "Folders cannot be attached. Choose a plain text file instead.",
                retryable: true
            )
        case .fileTooLarge:
            return CanvasBannerError(
                kind: .general,
                message: "Files larger than 2 MB cannot be attached.",
                retryable: true
            )
        case .binaryOrUnreadable:
            return CanvasBannerError(
                kind: .general,
                message: "Only plain text files can be attached.",
                retryable: true
            )
        }
    }

    nonisolated static func readValidatedTextAttachment(
        from url: URL,
        maxFileSizeBytes: Int = maxAttachmentFileSizeBytes,
        maxTextBytes: Int = maxAttachmentTextBytes
    ) -> FileAttachmentReadResult {
        guard maxFileSizeBytes > 0, maxTextBytes > 0 else {
            return .binaryOrUnreadable
        }
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey]) else {
            return .binaryOrUnreadable
        }
        if values.isDirectory == true || values.isRegularFile == false {
            return .notRegularFile
        }
        if let fileSize = values.fileSize {
            if fileSize <= 0 {
                return .binaryOrUnreadable
            }
            if fileSize > maxFileSizeBytes {
                return .fileTooLarge
            }
        }

        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return .binaryOrUnreadable
        }
        defer { try? handle.close() }

        guard let data = try? handle.read(upToCount: maxTextBytes),
              !data.isEmpty,
              !data.contains(0) else {
            return .binaryOrUnreadable
        }

        if let text = decodeBoundedUTF8(data, wasPossiblyTruncated: data.count == maxTextBytes) {
            return .text(text)
        }
        return .binaryOrUnreadable
    }

    nonisolated static func decodeBoundedUTF8(_ data: Data, wasPossiblyTruncated: Bool) -> String? {
        ZDRDeviceAttachmentExtractor.decodeBoundedUTF8(data, wasPossiblyTruncated: wasPossiblyTruncated)
    }

    static func readBoundedUTF8Text(from url: URL, maxBytes: Int) -> String? {
        switch readValidatedTextAttachment(
            from: url,
            maxFileSizeBytes: maxAttachmentFileSizeBytes,
            maxTextBytes: maxBytes
        ) {
        case .text(let text):
            return text
        case .notRegularFile, .fileTooLarge, .binaryOrUnreadable:
            return nil
        }
    }

    nonisolated static func availableSlashCommands(
        isHarnessTarget: Bool,
        hasMessages: Bool = false
    ) -> [ZDRSlashCommandItem] {
        var items: [ZDRSlashCommandItem] = [
            ZDRSlashCommandItem(
                id: "image",
                command: "/image",
                title: "Create image",
                subtitle: "Create a picture with ZDR.sh",
                systemImage: "wand.and.stars"
            ),
            ZDRSlashCommandItem(
                id: "new",
                command: "/new",
                title: "New conversation",
                subtitle: "Start a fresh conversation",
                systemImage: "square.and.pencil"
            )
        ]
        if hasMessages {
            items.append(
                ZDRSlashCommandItem(
                    id: "find",
                    command: "/find",
                    title: "Find in conversation",
                    subtitle: "Search messages in this chat",
                    systemImage: "magnifyingglass"
                )
            )
        }
        if isHarnessTarget {
            items.append(
                ZDRSlashCommandItem(
                    id: "plan",
                    command: "/plan",
                    title: "Plan mode",
                    subtitle: "Review steps before editing",
                    systemImage: "list.bullet.clipboard"
                )
            )
            items.append(
                ZDRSlashCommandItem(
                    id: "build",
                    command: "/build",
                    title: "Build mode",
                    subtitle: "Run tools and apply changes",
                    systemImage: "hammer"
                )
            )
        }
        items.append(
            ZDRSlashCommandItem(
                id: "models",
                command: "/models",
                title: "Models and targets",
                subtitle: "Switch cloud model or computer",
                systemImage: "cpu"
            )
        )
        items.append(
            ZDRSlashCommandItem(
                id: "burn",
                command: "/burn",
                title: "Burn sessions",
                subtitle: "Erase all local conversations",
                systemImage: "flame"
            )
        )
        return items
    }

    nonisolated static func slashCommandRemainder(from draft: String, command: String) -> String {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix(command.lowercased()) else { return "" }
        return trimmed.dropFirst(command.count).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Resolves a direct slash command entered into the composer when the user taps Send
    /// instead of tapping a row in `ZDRSlashCommandBar`, preventing literal `/burn` or `/models`
    /// commands from ever being transmitted to an LLM.
    nonisolated static func resolveDirectSlashCommand(
        for draft: String,
        isHarnessTarget: Bool,
        hasMessages: Bool
    ) -> ZDRSlashCommandItem? {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        let firstToken = trimmed.split(maxSplits: 1, whereSeparator: { $0.isWhitespace || $0.isNewline }).first.map(String.init) ?? trimmed
        let normalized = firstToken.lowercased()
        let available = availableSlashCommands(isHarnessTarget: isHarnessTarget, hasMessages: hasMessages)
        guard let matched = available.first(where: { $0.command.lowercased() == normalized }) else {
            return nil
        }
        let remainder = slashCommandRemainder(from: trimmed, command: matched.command)
        switch matched.id {
        case "find":
            return matched
        case "image":
            // Bare `/image` switches into image mode; `/image <prompt>` goes straight to generation.
            return remainder.isEmpty ? matched : nil
        default:
            return remainder.isEmpty ? matched : nil
        }
    }

    /// Executes a composer slash command and returns `true` when the composer should stay focused.
    @MainActor
    @discardableResult
    static func executeSlashCommand(
        _ item: ZDRSlashCommandItem,
        on coordinator: HarnessCoordinator,
        onOpenTargetSwitcher: () -> Void,
        onRequestBurnConfirmation: () -> Void,
        onRequestFindInConversation: (String) -> Void = { _ in }
    ) -> Bool {
        let draft = coordinator.composerDraft
        switch item.id {
        case "image":
            coordinator.cancelEditingMessage()
            coordinator.composerDraft = slashCommandRemainder(from: draft, command: "/image")
            coordinator.isImageCreationMode = true
            return true
        case "find":
            let query = slashCommandRemainder(from: draft, command: "/find")
            coordinator.composerDraft = ""
            onRequestFindInConversation(query)
            return false
        case "new":
            coordinator.composerDraft = ""
            coordinator.startNewSession()
            return false
        case "plan":
            coordinator.composerDraft = ""
            if coordinator.activeTarget.isAgentTarget {
                Task { await coordinator.setExecutionMode(.plan) }
            }
            return false
        case "build":
            coordinator.composerDraft = ""
            if coordinator.activeTarget.isAgentTarget {
                Task { await coordinator.setExecutionMode(.build) }
            }
            return false
        case "models":
            coordinator.composerDraft = ""
            onOpenTargetSwitcher()
            return false
        case "burn":
            coordinator.composerDraft = ""
            onRequestBurnConfirmation()
            return false
        default:
            coordinator.composerDraft = ""
            return false
        }
    }
}

// MARK: - Isolated Layer 2: Floating Glass Top Bar

/// Strictly isolated top navigation bar.
/// Reads ONLY `activeTarget`, `selectedModelID`, `models`, `activeGitBranch`, `isHarnessOffline`,
/// `isGenerating`, and latched `canvasState.hasMessages` / `hasComposerDraft` booleans.
/// NEVER reads `coordinator.messages`, `coordinator.thinkingElapsedSeconds`, or `coordinator.composerDraft`.
struct IsolatedTopBarView: View {
    let coordinator: HarnessCoordinator
    let canvasState: RootCanvasUIState
    let onOpenSidebar: () -> Void
    let onSelectTarget: () -> Void
    let onNewSession: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @State private var selectionHapticTick = 0

    private var hasActiveConversation: Bool {
        canvasState.hasMessages || coordinator.isGenerating || canvasState.hasComposerDraft
    }

    private var topPillPrimaryTitle: String {
        switch coordinator.activeTarget {
        case .zdrCloud:
            return coordinator.activeModelDisplayName
        case .cloudSandbox(_, let name):
            return name
        case .pairedHarness, .loopback:
            return coordinator.targetDisplayName
        }
    }

    private var targetStatusSymbol: String {
        switch coordinator.activeTarget {
        case .zdrCloud:
            return "cloud"
        case .cloudSandbox:
            return "cube.fill"
        case .pairedHarness, .loopback:
            return coordinator.isHarnessOffline ? "wifi.slash" : "lock.shield.fill"
        }
    }

    private var targetStatusColor: Color {
        switch coordinator.activeTarget {
        case .zdrCloud:
            return ZDRColor.inkSecondary
        case .cloudSandbox:
            return RootAgentView.cloudSandboxState(for: coordinator.activeCloudSandbox).badgeTint
        case .pairedHarness, .loopback:
            return coordinator.isHarnessOffline ? ZDRColor.warning : ZDRColor.positive
        }
    }

    var body: some View {
        GlassEffectContainer(spacing: ZDRSpacing.sm) {
            HStack(spacing: ZDRSpacing.xs) {
                Button(action: onOpenSidebar) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .zdrGlassChrome(in: Circle(), interactive: true)
                .accessibilityIdentifier("topBar.sessionsButton")
                .accessibilityLabel(Text("Sessions"))

                Spacer(minLength: ZDRSpacing.xxs)

                targetSelectorPill

                Spacer(minLength: ZDRSpacing.xxs)

                Button {
                    selectionHapticTick += 1
                    onNewSession()
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .zdrGlassChrome(in: Circle(), interactive: true)
                .opacity(hasActiveConversation ? 1.0 : 0.42)
                .disabled(!hasActiveConversation)
                .accessibilityIdentifier("topBar.newChatButton")
                .accessibilityLabel(Text("New conversation"))
            }
            .padding(.horizontal, ZDRSpacing.screenMargin)
            .padding(.vertical, ZDRSpacing.xs)
        }
        .zdrLaunchReveal(
            appeared: canvasState.hasLaunched,
            delay: 0.08,
            offsetY: -6,
            blurRadius: 0,
            scale: 0.99
        )
        .zdrSensoryFeedback(.selection, trigger: selectionHapticTick, enabled: hapticsEnabled)
    }

    private var targetSelectorPill: some View {
        Button {
            selectionHapticTick += 1
            onSelectTarget()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: targetStatusSymbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(targetStatusColor)
                    .contentTransition(.symbolEffect(.replace))
                    .accessibilityHidden(true)

                Text(topPillPrimaryTitle)
                    .font(ZDRTypography.control)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .layoutPriority(1)

                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(ZDRColor.inkTertiary)
                    .accessibilityHidden(true)
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .padding(.horizontal, ZDRSpacing.sm)
            .frame(minHeight: ZDRSpacing.minTouchTarget)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .zdrGlassChrome(in: Capsule(), interactive: true)
        .contextMenu {
            targetSelectorContextMenuContent
        }
        .animation(ZDRMotion.morph(reduceMotion: reduceMotion), value: topPillPrimaryTitle)
        .animation(ZDRMotion.morph(reduceMotion: reduceMotion), value: coordinator.activeGitBranch)
        .accessibilityIdentifier("topBar.targetPill")
        .accessibilityLabel(Text("Target: \(topPillPrimaryTitle)"))
        .accessibilityHint(Text("Double tap to switch ZDR Cloud models or paired computers."))
    }

    internal func handleOpenSandboxDetail(_ boxID: String) {
        selectionHapticTick += 1
        coordinator.openCloudSandboxDetail(boxID: boxID)
    }

    internal func handleRequestFindInConversation() {
        selectionHapticTick += 1
        canvasState.requestFindInConversation()
    }

    internal func handleOpenSessionChanges() {
        selectionHapticTick += 1
        canvasState.showSessionChanges = true
    }

    internal func handleSelectTargetFromMenu() {
        selectionHapticTick += 1
        onSelectTarget()
    }

    @ViewBuilder
    internal var targetSelectorContextMenuContent: some View {
        if coordinator.activeTarget == .zdrCloud {
            Menu {
                ForEach(CloudModelCatalogPresentation.groups(coordinator.models.filter { !$0.isEmbedding })) { group in
                    Section(group.title) {
                        ForEach(group.models) { model in
                            Button {
                                selectionHapticTick += 1
                                Task { await coordinator.selectModelForActiveTarget(model.id) }
                            } label: {
                                if model.id == coordinator.selectedModelID {
                                    Label(model.displayName, systemImage: "checkmark")
                                } else {
                                    Text(model.displayName)
                                }
                            }
                        }
                    }
                }
            } label: {
                Label("Switch model", systemImage: "cpu")
            }

            let supportedEfforts = coordinator.activeModelSupportedReasoningEfforts
            if !supportedEfforts.isEmpty {
                let currentEffort = coordinator.effectiveCloudReasoningEffort(for: coordinator.selectedModelID)
                Menu {
                    ForEach(supportedEfforts, id: \.self) { effort in
                        Button {
                            selectionHapticTick += 1
                            Task { await coordinator.setReasoningEffort(effort) }
                        } label: {
                            if effort == currentEffort {
                                Label(effort.displayName, systemImage: "checkmark")
                            } else {
                                Text(effort.displayName)
                            }
                        }
                    }
                } label: {
                    Label("Reasoning effort", systemImage: "lightbulb")
                }
            }
        }
        if case .cloudSandbox(let boxID, _) = coordinator.activeTarget {
            Button { handleOpenSandboxDetail(boxID) } label: {
                Label("Manage sandbox", systemImage: "slider.horizontal.3")
            }
        }
        if canvasState.hasMessages {
            Button(action: handleRequestFindInConversation) {
                Label("Find in conversation", systemImage: "magnifyingglass")
            }
        }
        if coordinator.activeTarget.isAgentTarget && canvasState.hasSessionChanges {
            Button(action: handleOpenSessionChanges) {
                Label("Session changes", systemImage: "doc.text.magnifyingglass")
            }
        }
        Button(action: handleSelectTargetFromMenu) {
            Label("Switch model or computer", systemImage: "cpu")
        }
    }
}

// MARK: - Isolated Layer 2: Floating Glass Composer Bar

/// Strictly isolated bottom composer bar residing exclusively inside `.safeAreaBar(edge: .bottom)`.
/// Reads ONLY composer-specific state (`composerDraft`, `isGenerating`, `isDictating`,
/// `dictationAudioLevel`, `dictationError`, `isImageCreationMode`, `selectedImageStyle`,
/// `pendingPhotos`, `pendingAttachments`, `activeTarget`, `executionMode`, `isHarnessOffline`,
/// `bannerError`, `connectionState`, `targetDisplayName`, `selectedModelID`, `models`,
/// `disableKeyboardLearning`).
/// NEVER reads `coordinator.messages`, `coordinator.thinkingElapsedSeconds`, or scroll state,
/// guaranteeing ZERO Liquid Glass re-renders or flicker while tokens stream.
struct IsolatedComposerBarView: View {
    @Bindable var coordinator: HarnessCoordinator
    let canvasState: RootCanvasUIState
    let isComposerFocused: FocusState<Bool>.Binding
    let onOpenDeviceLogin: () -> Void
    let onOpenTargetSwitcher: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @Namespace private var composerNamespace
    @State private var isImportingFile = false
    @State private var isPickingPhotos = false
    @State private var isTakingPhoto = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showSlashBurnConfirmation = false
    @State private var workspaceFileQueryTask: Task<Void, Never>?

    @State private var sendHapticTick = 0
    @State private var stopHapticTick = 0
    @State private var selectionHapticTick = 0
    @State private var burnHapticTick = 0

    private var matchedSlashCommands: [ZDRSlashCommandItem] {
        guard !coordinator.isDictating,
              !coordinator.isDictationPaused,
              !coordinator.isEditingMessage,
              !canvasState.isDraftingPlanFeedback else { return [] }
        let available = RootAgentView.availableSlashCommands(
            isHarnessTarget: coordinator.activeTarget.isAgentTarget,
            hasMessages: canvasState.hasMessages
        )
        return ZDRSlashCommandMatcher.filter(draft: coordinator.composerDraft, commands: available)
    }

    private var activeWorkspaceFileQuery: String? {
        guard coordinator.activeTarget.isAgentTarget,
              !coordinator.isDictating,
              !coordinator.isDictationPaused,
              !coordinator.isEditingMessage,
              !canvasState.isDraftingPlanFeedback else {
            return nil
        }
        return ZDRWorkspaceFileMatcher.activeQuery(in: coordinator.composerDraft)
    }

    private var matchedWorkspaceFiles: [ZDRWorkspaceFileItem] {
        guard let query = activeWorkspaceFileQuery else { return [] }
        let items = coordinator.workspaceFiles.map { entry in
            ZDRWorkspaceFileItem(path: entry.path, isDirectory: entry.isDirectory)
        }
        return ZDRWorkspaceFileMatcher.filter(query: query, files: items)
    }

    private var resolvedComposerPlaceholder: String {
        if canvasState.isDraftingPlanFeedback {
            return "Describe plan changes"
        }
        if dynamicTypeSize.isAccessibilitySize {
            return coordinator.isImageCreationMode ? "Describe picture" : "Message"
        }
        return coordinator.composerPlaceholder
    }

    private var showTextOnlyVisionWarning: Bool {
        guard !coordinator.isImageCreationMode,
              !coordinator.pendingPhotos.isEmpty,
              case .zdrCloud = coordinator.activeTarget,
              let activeModel = coordinator.activeModelInfo else {
            return false
        }
        return !activeModel.supportsVisionInput
    }

    internal func handleOpenAppSettings() { handleOpenAppSettings(urlOpener: nil) }
    internal func handleOpenAppSettings(urlOpener: ((URL) -> Void)?) {
        if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
            ZDRURLOpening.open(settingsURL, using: openURL, override: urlOpener)
        }
    }

    /// "Enable Dictation" lives under Settings → General → Keyboard, not in
    /// this app's own Settings page. Permission errors still use the app pane.
    internal var dictationNeedsKeyboardSettings: Bool {
        (coordinator.dictationError ?? "").localizedCaseInsensitiveContains("Enable Dictation")
    }

    internal func handleOpenDictationSettings() { handleOpenDictationSettings(urlOpener: nil) }
    internal func handleOpenDictationSettings(urlOpener: ((URL) -> Void)?) {
        let destination = dictationNeedsKeyboardSettings
            ? "App-Prefs:root=General&path=Keyboard"
            : UIApplication.openSettingsURLString
        if let settingsURL = URL(string: destination) {
            ZDRURLOpening.open(settingsURL, using: openURL, override: urlOpener)
        }
    }

    internal func handleDismissDictationError() {
        coordinator.dictationError = nil
        coordinator.dictationErrorRequiresSettings = false
    }

    internal func handleCancelPlanFeedback() {
        selectionHapticTick += 1
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            canvasState.isDraftingPlanFeedback = false
        }
        isComposerFocused.wrappedValue = false
    }

    internal func handleSwitchFromTextOnlyVisionWarning() {
        selectionHapticTick += 1
        onOpenTargetSwitcher()
    }

    internal func handleDismissAttachmentNotice() {
        canvasState.attachmentNotice = nil
    }

    internal func handleExecuteSlashCommand(_ command: ZDRSlashCommandItem) {
        selectionHapticTick += 1
        let keepFocus = withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            RootAgentView.executeSlashCommand(
                command,
                on: coordinator,
                onOpenTargetSwitcher: onOpenTargetSwitcher,
                onRequestBurnConfirmation: {
                    showSlashBurnConfirmation = true
                },
                onRequestFindInConversation: { initialQuery in
                    canvasState.requestFindInConversation(initialQuery: initialQuery)
                }
            )
        }
        isComposerFocused.wrappedValue = keepFocus
    }

    internal func handleSelectWorkspaceFile(_ selectedFile: ZDRWorkspaceFileItem) {
        selectionHapticTick += 1
        coordinator.composerDraft = ZDRWorkspaceFileMatcher.applyingSelection(
            selectedFile.path,
            to: coordinator.composerDraft
        )
        isComposerFocused.wrappedValue = true
    }

    internal func handleCapturedCameraPhoto(_ jpegData: Data) {
        isTakingPhoto = false
        guard coordinator.pendingPhotos.count < 4 else {
            coordinator.bannerError = CanvasBannerError(
                kind: .general,
                message: "You can attach up to 4 photos per message.",
                retryable: true
            )
            return
        }
        let filename = ZDRDeviceAttachmentExtractor.uniquePhotoFilename(
            preferredName: "camera-photo.jpg",
            existingNames: coordinator.pendingPhotos.map(\.filename)
        )
        coordinator.addPhoto(filename: filename, jpegData: jpegData)
    }

    internal func handleCancelCameraCapture() {
        isTakingPhoto = false
    }

    internal func handleConfirmSlashBurn() {
        isComposerFocused.wrappedValue = false
        burnHapticTick += 1
        Task {
            await coordinator.burnAllSessions()
            ZDRIntentRouter.wipeVolatileCaches()
        }
    }

    internal func handleRemoveAttachment(_ filename: String) {
        coordinator.removeAttachment(filename)
    }

    internal func handleBannerSignIn() {
        coordinator.bannerError = nil
        onOpenDeviceLogin()
    }

    internal func handleBannerRetryConnection() {
        Task { await coordinator.retryConnection() }
    }

    internal func handleBannerRetryLastTurn() {
        sendHapticTick += 1
        canvasState.requestScrollToBottom()
        Task { await coordinator.retryLastTurn() }
    }

    internal func handleBannerReconnectAndRetryLastTurn() {
        sendHapticTick += 1
        canvasState.requestScrollToBottom()
        Task { await coordinator.retryConnectionAndLastTurn() }
    }

    internal func handleDismissBanner() {
        coordinator.bannerError = nil
    }

    internal func handleOpenBannerURL(_ url: URL, urlOpener: ((URL) -> Void)? = nil) {
        ZDRURLOpening.open(url, using: openURL, override: urlOpener)
    }

    internal func handleSelectImageStyle(_ style: ZDRImageStyle) {
        selectionHapticTick += 1
        coordinator.selectedImageStyle = style
    }

    internal func handleExitImageMode() {
        selectionHapticTick += 1
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            coordinator.isImageCreationMode = false
        }
    }

    internal func handleCancelEditingMessage() {
        selectionHapticTick += 1
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            coordinator.cancelEditingMessage()
        }
        isComposerFocused.wrappedValue = false
    }

    internal func handleRemovePendingPhoto(_ photoID: String) {
        selectionHapticTick += 1
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            coordinator.removePhoto(id: photoID)
        }
    }

    internal func handleToggleDictationPause() {
        selectionHapticTick += 1
        if coordinator.isDictationPaused {
            coordinator.resumeVoiceDictation()
        } else {
            coordinator.pauseVoiceDictation()
        }
    }

    internal func handleDiscardDictation() {
        selectionHapticTick += 1
        coordinator.cancelVoiceDictation()
    }

    internal func handleSendDictatedContent() {
        sendHapticTick += 1
        isComposerFocused.wrappedValue = false
        if canvasState.isDraftingPlanFeedback {
            Task {
                await coordinator.stopVoiceDictationAndFlush()
                let feedback = coordinator.composerDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !feedback.isEmpty else { return }
                coordinator.composerDraft = ""
                withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                    canvasState.isDraftingPlanFeedback = false
                }
                canvasState.requestScrollToBottom()
                await coordinator.reviewActivePlan(decision: .requestChanges, feedback: feedback)
            }
        } else {
            canvasState.attachmentNotice = nil
            Task { await coordinator.sendDictatedDraft() }
        }
    }

    internal func handleStopDictation() {
        stopHapticTick += 1
        coordinator.stopVoiceDictation()
    }

    internal func handleStartVoiceDictation() {
        selectionHapticTick += 1
        isComposerFocused.wrappedValue = false
        coordinator.toggleVoiceDictation()
    }

    internal func handleToggleImageCreationModeFromMenu() {
        selectionHapticTick += 1
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            canvasState.isDraftingPlanFeedback = false
            coordinator.isImageCreationMode.toggle()
        }
        if coordinator.isImageCreationMode {
            isComposerFocused.wrappedValue = true
        }
    }

    internal func handleTakePhotoFromMenu() {
        selectionHapticTick += 1
        isComposerFocused.wrappedValue = false
        if coordinator.pendingPhotos.count >= 4 {
            coordinator.bannerError = CanvasBannerError(
                kind: .general,
                message: "You can attach up to 4 photos per message.",
                retryable: true
            )
        } else {
            isTakingPhoto = true
        }
    }

    internal func handleAttachPhotoFromMenu() {
        selectionHapticTick += 1
        isComposerFocused.wrappedValue = false
        if coordinator.pendingPhotos.count >= 4 {
            coordinator.bannerError = CanvasBannerError(
                kind: .general,
                message: "You can attach up to 4 photos per message.",
                retryable: true
            )
        } else {
            isPickingPhotos = true
        }
    }

    internal func handleAttachFileFromMenu() {
        isComposerFocused.wrappedValue = false
        isImportingFile = true
    }

    internal func handleFindInChatFromMenu() {
        selectionHapticTick += 1
        isComposerFocused.wrappedValue = false
        canvasState.requestFindInConversation()
    }

    internal func handleToggleExecutionModeFromMenu() {
        selectionHapticTick += 1
        let nextMode: ExecutionMode = coordinator.executionMode == .plan ? .build : .plan
        Task { await coordinator.setExecutionMode(nextMode) }
    }

    internal func handleSelectReasoningEffortFromMenu(_ effort: ReasoningEffort) {
        selectionHapticTick += 1
        Task { await coordinator.setReasoningEffort(effort) }
    }

    internal func handleClearAllAttachmentsFromMenu() {
        coordinator.clearAttachments()
        coordinator.clearPhotos()
        canvasState.attachmentNotice = nil
    }

    internal func handleStopGenerating() {
        stopHapticTick += 1
        coordinator.cancelActiveGeneration()
    }

    internal func handleSubmitComposerContent() {
        if canvasState.isDraftingPlanFeedback {
            let feedback = coordinator.composerDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !feedback.isEmpty else { return }
            sendHapticTick += 1
            isComposerFocused.wrappedValue = false
            coordinator.composerDraft = ""
            withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                canvasState.isDraftingPlanFeedback = false
            }
            canvasState.requestScrollToBottom()
            Task {
                await coordinator.reviewActivePlan(decision: .requestChanges, feedback: feedback)
            }
        } else if !coordinator.isImageCreationMode,
                  !coordinator.isEditingMessage,
                  let directCommand = RootAgentView.resolveDirectSlashCommand(
                      for: coordinator.composerDraft,
                      isHarnessTarget: coordinator.activeTarget.isAgentTarget,
                      hasMessages: canvasState.hasMessages
                  ) {
            handleExecuteSlashCommand(directCommand)
        } else {
            sendHapticTick += 1
            isComposerFocused.wrappedValue = false
            canvasState.attachmentNotice = nil
            Task { await coordinator.sendDraft() }
        }
    }

    @ViewBuilder
    internal var composerAttachMenuContent: some View {
        Button(action: handleToggleImageCreationModeFromMenu) {
            Label(
                coordinator.isImageCreationMode ? "Exit image mode" : "Create image",
                systemImage: "wand.and.stars"
            )
        }

        if !coordinator.isImageCreationMode {
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button(action: handleTakePhotoFromMenu) {
                    Label("Take photo", systemImage: "camera")
                }
            }

            Button(action: handleAttachPhotoFromMenu) {
                Label("Attach photo", systemImage: "photo")
            }

            Button(action: handleAttachFileFromMenu) {
                Label("Attach file", systemImage: "paperclip")
            }
        }

        if canvasState.hasMessages {
            Button(action: handleFindInChatFromMenu) {
                Label("Find in chat", systemImage: "magnifyingglass")
            }
        }

        if coordinator.activeTarget.isAgentTarget {
            Button(action: handleToggleExecutionModeFromMenu) {
                Label(
                    coordinator.executionMode == .plan ? "Switch to Build mode" : "Switch to Plan mode",
                    systemImage: coordinator.executionMode == .plan ? "hammer" : "list.bullet.clipboard"
                )
            }
        }

        let efforts = coordinator.activeModelSupportedReasoningEfforts
        if !efforts.isEmpty {
            Menu {
                reasoningEffortMenuContent(efforts: efforts)
            } label: {
                Label("Reasoning", systemImage: "brain")
            }
        }

        if !coordinator.pendingAttachments.isEmpty || !coordinator.pendingPhotos.isEmpty {
            Button(role: .destructive, action: handleClearAllAttachmentsFromMenu) {
                Label("Clear attachments", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    internal func reasoningEffortMenuContent(efforts: [ReasoningEffort]) -> some View {
        ForEach(efforts, id: \.self) { effort in
            Button { handleSelectReasoningEffortFromMenu(effort) } label: {
                if coordinator.effectiveCloudReasoningEffort(for: coordinator.selectedModelID) == effort {
                    Label(RootAgentView.effortLabel(effort), systemImage: "checkmark")
                } else {
                    Text(RootAgentView.effortLabel(effort))
                }
            }
        }
    }

    @ViewBuilder
    internal var imageStyleMenuContent: some View {
        ForEach(ZDRImageStyle.allCases) { style in
            Button { handleSelectImageStyle(style) } label: {
                if coordinator.selectedImageStyle == style {
                    Label(style.displayName, systemImage: "checkmark")
                } else {
                    Label(style.displayName, systemImage: style.sfSymbolName)
                }
            }
        }
    }

    @ViewBuilder
    internal var slashBurnDialogActions: some View {
        Button("Burn all sessions", role: .destructive, action: handleConfirmSlashBurn)
        Button("Cancel", role: .cancel) {}
    }

    var body: some View {
        VStack(spacing: ZDRSpacing.xs) {
            connectionStatusBanner

            if let banner = coordinator.bannerError {
                bannerNoticeView(banner)
                    .padding(.horizontal, ZDRSpacing.screenMargin)
                    .transition(.opacity)
            }

            if let dictationError = coordinator.dictationError, !dictationError.isEmpty {
                if coordinator.dictationErrorRequiresSettings {
                    ZDRSectionNotice(
                        systemImage: "mic.slash",
                        message: dictationError,
                        tone: .warning,
                        actionTitle: dictationNeedsKeyboardSettings ? "Open Keyboard Settings" : "Open Settings",
                        onAction: handleOpenDictationSettings,
                        secondaryActionTitle: "Dismiss",
                        onSecondaryAction: handleDismissDictationError
                    )
                    .padding(.horizontal, ZDRSpacing.screenMargin)
                    .accessibilityIdentifier("composer.dictationErrorBanner")
                    .transition(.opacity)
                } else {
                    ZDRSectionNotice(
                        systemImage: "mic.slash",
                        message: dictationError,
                        tone: .warning,
                        actionTitle: "Dismiss",
                        onAction: handleDismissDictationError
                    )
                    .padding(.horizontal, ZDRSpacing.screenMargin)
                    .accessibilityIdentifier("composer.dictationErrorBanner")
                    .transition(.opacity)
                }
            }

            if canvasState.isDraftingPlanFeedback {
                ZDRSectionNotice(
                    systemImage: "list.bullet.clipboard",
                    message: "Describe the changes you want for the plan.",
                    tone: .neutral,
                    actionTitle: "Cancel",
                    onAction: handleCancelPlanFeedback
                )
                .padding(.horizontal, ZDRSpacing.screenMargin)
                .accessibilityIdentifier("composer.planFeedbackBanner")
                .transition(.opacity)
            } else if coordinator.isImageCreationMode {
                GlassEffectContainer(spacing: ZDRSpacing.xs) {
                    HStack(spacing: 0) {
                        imageCreationModePill
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, ZDRSpacing.screenMargin)
                }
                .transition(.opacity)
            } else if coordinator.isEditingMessage {
                GlassEffectContainer(spacing: ZDRSpacing.xs) {
                    HStack(spacing: 0) {
                        editingMessagePill
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, ZDRSpacing.screenMargin)
                }
                .transition(.opacity)
            }

            if showTextOnlyVisionWarning {
                ZDRSectionNotice(
                    systemImage: "eye.slash",
                    message: "Selected model is text-only. Switch models to analyze photos.",
                    tone: .warning,
                    actionTitle: "Switch",
                    onAction: handleSwitchFromTextOnlyVisionWarning
                )
                .padding(.horizontal, ZDRSpacing.screenMargin)
                .accessibilityIdentifier("composer.textOnlyVisionWarning")
                .transition(.opacity)
            }

            if let attachmentNotice = canvasState.attachmentNotice, !attachmentNotice.isEmpty {
                ZDRSectionNotice(
                    systemImage: "doc.text",
                    message: attachmentNotice,
                    tone: .neutral,
                    actionTitle: "Dismiss",
                    onAction: handleDismissAttachmentNotice
                )
                .padding(.horizontal, ZDRSpacing.screenMargin)
                .accessibilityIdentifier("composer.attachmentInfoNotice")
                .transition(.opacity)
            }

            if !coordinator.pendingPhotos.isEmpty {
                pendingPhotosStrip
                    .transition(.opacity)
            }

            if !coordinator.pendingAttachments.isEmpty {
                pendingAttachmentsStrip
            }

            if !matchedSlashCommands.isEmpty {
                ZDRSlashCommandBar(commands: matchedSlashCommands, onSelect: { handleExecuteSlashCommand($0) })
                    .padding(.horizontal, ZDRSpacing.screenMargin)
                    .transition(.opacity)
            } else {
                let matchedFiles = matchedWorkspaceFiles
                if !matchedFiles.isEmpty {
                    ZDRWorkspaceFileBar(files: matchedFiles, onSelect: { handleSelectWorkspaceFile($0) })
                        .padding(.horizontal, ZDRSpacing.screenMargin)
                        .transition(.opacity)
                }
            }

            composerRow
        }
        .padding(.bottom, ZDRSpacing.xs)
        .zdrLaunchReveal(
            appeared: canvasState.hasLaunched,
            delay: 0.14,
            offsetY: 10,
            blurRadius: 0,
            scale: 0.99
        )
        .onChange(of: coordinator.composerDraft.isEmpty, initial: true) { _, isEmpty in
            canvasState.updateHasComposerDraft(!isEmpty)
        }
        .onChange(of: activeWorkspaceFileQuery) { _, newQuery in
            workspaceFileQueryTask?.cancel()
            guard let newQuery else {
                workspaceFileQueryTask = nil
                return
            }
            workspaceFileQueryTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(130))
                guard !Task.isCancelled else { return }
                await coordinator.requestWorkspaceFiles(query: newQuery)
            }
        }
        .onDisappear {
            workspaceFileQueryTask?.cancel()
            workspaceFileQueryTask = nil
        }
        .photosPicker(
            isPresented: $isPickingPhotos,
            selection: $selectedPhotoItems,
            maxSelectionCount: max(1, 4 - coordinator.pendingPhotos.count),
            matching: .images
        )
        .onChange(of: selectedPhotoItems) { _, items in handlePickedPhotoItems(items) }
        .onChange(of: canvasState.pendingFileImporterToken) { _, _ in
            isComposerFocused.wrappedValue = false
            isImportingFile = true
        }
        .fileImporter(
            isPresented: $isImportingFile,
            allowedContentTypes: RootAgentView.supportedAttachmentContentTypes,
            allowsMultipleSelection: true
        ) { result in
            RootAgentView.handleFileImporterResult(result, into: coordinator, canvasState: canvasState)
        }
        .fullScreenCover(isPresented: $isTakingPhoto, content: cameraCaptureCoverContent)
        .zdrSensoryFeedback(.impact(weight: .light, intensity: 0.65), trigger: sendHapticTick, enabled: hapticsEnabled)
        .zdrSensoryFeedback(.impact(weight: .medium, intensity: 0.8), trigger: stopHapticTick, enabled: hapticsEnabled)
        .zdrSensoryFeedback(.selection, trigger: selectionHapticTick, enabled: hapticsEnabled)
        .zdrSensoryFeedback(.impact(weight: .heavy, intensity: 0.78), trigger: burnHapticTick, enabled: hapticsEnabled)
        .confirmationDialog(
            "Erase all sessions on this device?",
            isPresented: $showSlashBurnConfirmation,
            titleVisibility: .visible
        ) {
            slashBurnDialogActions
        } message: {
            Text("This permanently erases all local conversation history and clears memory buffers.")
        }
    }

    internal func handlePickedPhotoItems(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        selectedPhotoItems = []
        Task { @MainActor in
            await RootAgentView.importPickedPhotoItems(items, into: coordinator)
        }
    }

    @ViewBuilder
    internal func cameraCaptureCoverContent() -> some View {
        ZDRCameraCaptureSheet(
            onCaptureJPEGData: handleCapturedCameraPhoto,
            onCancel: handleCancelCameraCapture
        )
        .ignoresSafeArea()
    }

    private var pendingAttachmentsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: ZDRSpacing.xs) {
                ForEach(coordinator.pendingAttachments, id: \.self) { filename in
                    HStack(spacing: 6) {
                        Image(systemName: "paperclip")
                            .font(.caption2)
                            .accessibilityHidden(true)
                        Text(filename)
                            .font(ZDRTypography.micro.monospaced())
                            .lineLimit(1)
                        Button { handleRemoveAttachment(filename) } label: {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.semibold))
                                .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Remove \(filename)"))
                    }
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .padding(.leading, ZDRSpacing.sm)
                    .padding(.trailing, 2)
                    .frame(minHeight: ZDRSpacing.minTouchTarget)
                    .background(ZDRColor.surface, in: Capsule())
                    .zdrHairlineBorder(in: Capsule())
                }
            }
            .padding(.horizontal, ZDRSpacing.screenMargin)
        }
    }

    @ViewBuilder
    private var connectionStatusBanner: some View {
        if coordinator.bannerError?.kind != .offline,
           let notice = RootAgentView.connectionStatusNotice(
               target: coordinator.activeTarget,
               targetName: coordinator.targetDisplayName,
               connectionState: coordinator.connectionState
           ) {
            let retryAction: (() -> Void)? = notice.actionTitle == nil
                ? nil
                : { handleBannerRetryConnection() }
            let switchAction: (() -> Void)? = notice.showsSwitch
                ? { onOpenTargetSwitcher() }
                : nil
            ZDRSectionNotice(
                systemImage: notice.systemImage,
                message: notice.message,
                tone: .neutral,
                actionTitle: notice.actionTitle,
                onAction: retryAction,
                secondaryActionTitle: notice.showsSwitch ? "Switch" : nil,
                onSecondaryAction: switchAction
            )
            .padding(.horizontal, ZDRSpacing.screenMargin)
            .accessibilityIdentifier("canvas.connectionStatusBanner")
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private func bannerNoticeView(_ banner: CanvasBannerError) -> some View {
        switch banner.kind {
        case .unauthorized:
            ZDRSectionNotice(
                systemImage: "person.crop.circle.badge.exclamationmark",
                message: banner.message,
                tone: .warning,
                actionTitle: "Sign in",
                onAction: handleBannerSignIn
            )
            .accessibilityIdentifier("canvas.unauthorizedBanner")

        case .offline:
            if banner.recovery == .retryLastTurn {
                ZDRSectionNotice(
                    systemImage: "wifi.exclamationmark",
                    message: banner.message,
                    tone: .warning,
                    actionTitle: "Try again",
                    onAction: handleBannerRetryLastTurn,
                    secondaryActionTitle: "Dismiss",
                    onSecondaryAction: handleDismissBanner
                )
                .accessibilityIdentifier("canvas.offlineBanner")
            } else if banner.recovery == .reconnectAndRetryLastTurn {
                ZDRSectionNotice(
                    systemImage: "wifi.exclamationmark",
                    message: banner.message,
                    tone: .warning,
                    actionTitle: "Try again",
                    onAction: handleBannerReconnectAndRetryLastTurn,
                    secondaryActionTitle: "Switch",
                    onSecondaryAction: onOpenTargetSwitcher
                )
                .accessibilityIdentifier("canvas.offlineBanner")
            } else {
                ZDRSectionNotice(
                    systemImage: "wifi.slash",
                    message: banner.message,
                    tone: .warning,
                    actionTitle: "Retry",
                    onAction: handleBannerRetryConnection,
                    secondaryActionTitle: "Switch",
                    onSecondaryAction: onOpenTargetSwitcher
                )
                .accessibilityIdentifier("canvas.offlineBanner")
            }

        case .zdrBlocked:
            if banner.recovery == .retryLastTurn {
                ZDRSectionNotice(
                    systemImage: "shield.slash",
                    message: banner.message,
                    tone: .danger,
                    actionTitle: "Try again",
                    onAction: handleBannerRetryLastTurn
                )
                .accessibilityIdentifier("canvas.zdrErrorBanner")
            } else {
                ZDRSectionNotice(
                    systemImage: "shield.slash",
                    message: banner.message,
                    tone: .danger,
                    actionTitle: "Dismiss",
                    onAction: handleDismissBanner
                )
                .accessibilityIdentifier("canvas.zdrErrorBanner")
            }

        case .insufficientBalance:
            ZDRSectionNotice(
                systemImage: "info.circle",
                message: banner.message,
                tone: .warning,
                actionTitle: "Dismiss",
                onAction: handleDismissBanner
            )

        case .rateLimited, .general:
            if let actionURL = banner.actionURL {
                ZDRSectionNotice(
                    systemImage: "exclamationmark.circle",
                    message: banner.message,
                    tone: .warning,
                    actionTitle: "Open Settings",
                    onAction: { handleOpenBannerURL(actionURL) },
                    secondaryActionTitle: "Dismiss",
                    onSecondaryAction: handleDismissBanner
                )
            } else if banner.recovery == .retryLastTurn {
                ZDRSectionNotice(
                    systemImage: "exclamationmark.triangle",
                    message: banner.message,
                    tone: banner.kind == .rateLimited ? .warning : .danger,
                    actionTitle: "Try again",
                    onAction: handleBannerRetryLastTurn,
                    secondaryActionTitle: "Dismiss",
                    onSecondaryAction: handleDismissBanner
                )
            } else {
                ZDRSectionNotice(
                    systemImage: "exclamationmark.triangle",
                    message: banner.message,
                    tone: banner.kind == .rateLimited ? .warning : .danger,
                    actionTitle: banner.retryable ? "Dismiss" : nil,
                    onAction: handleDismissBanner
                )
            }
        }
    }

    private var imageCreationModePill: some View {
        HStack(spacing: 6) {
            Image(systemName: "wand.and.stars")
                .font(.caption.weight(.medium))
                .foregroundStyle(ZDRColor.inkPrimary)
                .accessibilityHidden(true)

            Text("Image")
                .font(ZDRTypography.metadata.weight(.semibold))
                .foregroundStyle(ZDRColor.inkPrimary)

            Text("·")
                .font(ZDRTypography.metadata)
                .foregroundStyle(ZDRColor.inkTertiary)
                .accessibilityHidden(true)

            Menu {
                imageStyleMenuContent
            } label: {
                HStack(spacing: 4) {
                    Text(coordinator.selectedImageStyle.displayName)
                        .font(ZDRTypography.metadata.weight(.medium))
                        .foregroundStyle(ZDRColor.inkSecondary)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 34)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("Image style: \(coordinator.selectedImageStyle.displayName)"))

            Button(action: handleExitImageMode) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .frame(minWidth: 36, minHeight: 36)
                    .contentShape(Rectangle().inset(by: -6))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Exit image creation mode"))
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(minHeight: 36)
        .zdrGlassChrome(in: Capsule(), interactive: true)
        .zdrGlassTransition(.materialize, reduceMotion: reduceMotion)
        .accessibilityIdentifier("composer.imageModePill")
    }

    private var editingMessagePill: some View {
        HStack(spacing: 6) {
            Image(systemName: "pencil.line")
                .font(.caption.weight(.medium))
                .foregroundStyle(ZDRColor.inkPrimary)
                .accessibilityHidden(true)

            Text("Editing message")
                .font(ZDRTypography.metadata.weight(.semibold))
                .foregroundStyle(ZDRColor.inkPrimary)

            Button(action: handleCancelEditingMessage) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .frame(minWidth: 36, minHeight: 36)
                    .contentShape(Rectangle().inset(by: -6))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("composer.cancelEditButton")
            .accessibilityLabel(Text("Cancel editing message"))
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(minHeight: 36)
        .zdrGlassChrome(in: Capsule(), interactive: true)
        .zdrGlassTransition(.materialize, reduceMotion: reduceMotion)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.editingPill")
    }

    private var pendingPhotosStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: ZDRSpacing.xs) {
                ForEach(coordinator.pendingPhotos) { photo in
                    PendingPhotoThumbnailView(photo: photo) {
                        handleRemovePendingPhoto(photo.id)
                    }
                }
            }
            .padding(.horizontal, ZDRSpacing.screenMargin)
        }
    }

    private var composerRow: some View {
        let isPlanMode = coordinator.activeTarget.isAgentTarget && coordinator.executionMode == .plan
        let isDictationActive = coordinator.isDictating || coordinator.isDictationPaused
        let hasDraft = !coordinator.composerDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasPendingPhotos = !coordinator.isImageCreationMode && !coordinator.pendingPhotos.isEmpty
        let hasPendingAttachments = !coordinator.isImageCreationMode && !coordinator.pendingAttachments.isEmpty
        let hasContentToSend = canvasState.isDraftingPlanFeedback
            ? hasDraft
            : (hasDraft || hasPendingPhotos || hasPendingAttachments)
        let canSend = hasContentToSend && (
            canvasState.isDraftingPlanFeedback
                || coordinator.isImageCreationMode
                || !coordinator.isHarnessOffline
        )
        let inputShape = RoundedRectangle(cornerRadius: ZDRRadius.composer, style: .continuous)

        return GlassEffectContainer(spacing: 10) {
            if isDictationActive {
                VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                    if hasDraft {
                        DictationTranscriptPreview(
                            text: coordinator.composerDraft,
                            shape: inputShape
                        )
                    }

                    LiveDictationWaveformLeaf(
                        coordinator: coordinator,
                        canSend: hasDraft && (
                            canvasState.isDraftingPlanFeedback
                                || coordinator.isImageCreationMode
                                || !coordinator.isHarnessOffline
                        ),
                        onTogglePause: handleToggleDictationPause,
                        onDiscard: handleDiscardDictation,
                        onSend: handleSendDictatedContent,
                        onStop: handleStopDictation
                    )
                    .glassEffectID("composerAction", in: composerNamespace)
                    .zdrGlassTransition(.materialize, reduceMotion: reduceMotion)
                    .accessibilityIdentifier("composer.voiceWaveform")
                }
                .padding(.horizontal, ZDRSpacing.screenMargin)
            } else {
                let showAppendMic = !coordinator.isGenerating && hasContentToSend
                HStack(alignment: .bottom, spacing: 10) {
                    composerAttachMenu

                    HStack(alignment: .bottom, spacing: 2) {
                        TextField(
                            resolvedComposerPlaceholder,
                            text: $coordinator.composerDraft,
                            axis: .vertical
                        )
                        .font(ZDRTypography.prose)
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .lineLimit(1...5)
                        .textInputAutocapitalization(.sentences)
                        .autocorrectionDisabled(coordinator.disableKeyboardLearning)
                        .focused(isComposerFocused)
                        .padding(.vertical, 10)
                        .accessibilityIdentifier("composer.textField")

                        if showAppendMic {
                            Button(action: handleStartVoiceDictation) {
                                Image(systemName: "mic")
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(ZDRColor.inkSecondary)
                                    .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("composer.appendMicButton")
                            .accessibilityLabel(Text("Dictate more"))
                        }
                    }
                    .padding(.leading, ZDRSpacing.md)
                    .padding(.trailing, showAppendMic ? 4 : ZDRSpacing.md)
                    .frame(minHeight: ZDRSpacing.minTouchTarget)
                    .background(ZDRColor.surface.opacity(0.78), in: inputShape)
                    .zdrGlassChrome(
                        in: inputShape,
                        interactive: false,
                        borderColor: (isPlanMode || canvasState.isDraftingPlanFeedback) ? ZDRColor.brandAccent.opacity(0.75) : nil
                    )

                    composerActionButton(hasContentToSend: hasContentToSend, canSend: canSend)
                        .animation(ZDRMotion.snappy(reduceMotion: reduceMotion), value: coordinator.isGenerating)
                }
                .padding(.horizontal, ZDRSpacing.screenMargin)
            }
        }
        .animation(ZDRMotion.morph(reduceMotion: reduceMotion), value: isDictationActive)
    }

    private var composerAttachMenu: some View {
        Menu {
            composerAttachMenuContent
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(ZDRColor.inkPrimary)
                .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                .contentShape(Circle())
        }
        .zdrGlassChrome(in: Circle(), interactive: true)
        .accessibilityIdentifier("composer.attachMenu")
        .accessibilityLabel(Text("Add context or switch mode"))
    }

    @ViewBuilder
    private func composerActionButton(hasContentToSend: Bool, canSend: Bool) -> some View {
        if coordinator.isGenerating {
            Button(action: handleStopGenerating) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(ZDRColor.primaryActionInk)
                    .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                    .background(ZDRColor.primaryActionFill, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glassEffectID("composerAction", in: composerNamespace)
            .contentTransition(.symbolEffect(.replace))
            .accessibilityIdentifier("composer.actionButton")
            .accessibilityLabel(Text("Stop generating"))
        } else if hasContentToSend {
            Button(action: handleSubmitComposerContent) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(ZDRColor.primaryActionInk)
                    .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                    .background(ZDRColor.primaryActionFill, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .opacity(canSend ? 1.0 : 0.35)
            .glassEffectID("composerAction", in: composerNamespace)
            .contentTransition(.symbolEffect(.replace))
            .accessibilityIdentifier("composer.actionButton")
            .accessibilityLabel(
                Text(
                    canvasState.isDraftingPlanFeedback
                        ? "Send plan feedback"
                        : (coordinator.isImageCreationMode ? "Create image" : "Send message")
                )
            )
        } else {
            Button(action: handleStartVoiceDictation) {
                Image(systemName: "mic")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .zdrGlassChrome(in: Circle(), interactive: true)
            .glassEffectID("composerAction", in: composerNamespace)
            .contentTransition(.symbolEffect(.replace))
            .accessibilityIdentifier("composer.micButton")
            .accessibilityLabel(Text("Start voice dictation"))
        }
    }
}

// MARK: - Async Pending Photo Thumbnail & Camera Capture Sheet

private struct PendingPhotoThumbnailView: View {
    let photo: AttachedPhotoItem
    let onRemove: () -> Void

    @State private var uiImage: UIImage?
    @State private var isDecoding: Bool

    init(photo: AttachedPhotoItem, onRemove: @escaping () -> Void) {
        self.photo = photo
        self.onRemove = onRemove
        let cached = ZDRDecodedImageCache.shared.cachedImage(
            forKey: photo.id,
            data: photo.jpegData,
            bucket: .thumb144
        )
        _uiImage = State(initialValue: cached)
        _isDecoding = State(initialValue: cached == nil && !photo.jpegData.isEmpty)
    }

    var body: some View {
        let thumbShape = RoundedRectangle(cornerRadius: 12, style: .continuous)

        Group {
            if let uiImage {
                ZStack(alignment: .topTrailing) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 48, height: 48)
                        .clipShape(thumbShape)
                        .zdrHairlineBorder(in: thumbShape)

                    removeOverlayButton
                }
                .padding(.top, 12)
                .padding(.trailing, 12)
            } else if isDecoding {
                ZStack(alignment: .topTrailing) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(ZDRColor.surface)
                        .frame(width: 48, height: 48)
                        .overlay {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(ZDRColor.inkTertiary)
                        }
                        .zdrHairlineBorder(in: thumbShape)

                    removeOverlayButton
                }
                .padding(.top, 12)
                .padding(.trailing, 12)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.caption)
                        .foregroundStyle(ZDRColor.warning)
                        .accessibilityHidden(true)
                    Text(photo.filename)
                        .font(ZDRTypography.micro.monospaced())
                        .lineLimit(1)
                    Button(action: onRemove) {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.semibold))
                            .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Remove \(photo.filename)"))
                }
                .foregroundStyle(ZDRColor.inkSecondary)
                .padding(.leading, ZDRSpacing.sm)
                .padding(.trailing, 2)
                .frame(minHeight: ZDRSpacing.minTouchTarget)
                .background(ZDRColor.surface, in: Capsule())
                .zdrHairlineBorder(in: Capsule())
            }
        }
        .task(id: photo.id) {
            if let cached = ZDRDecodedImageCache.shared.cachedImage(
                forKey: photo.id,
                data: photo.jpegData,
                bucket: .thumb144
            ) {
                uiImage = cached
                isDecoding = false
                return
            }
            guard !photo.jpegData.isEmpty else {
                uiImage = nil
                isDecoding = false
                return
            }
            isDecoding = true
            let decoded = await ZDRDecodedImageCache.shared.loadImageAsync(
                forKey: photo.id,
                data: photo.jpegData,
                bucket: .thumb144
            )
            guard !Task.isCancelled else { return }
            uiImage = decoded
            isDecoding = false
        }
    }

    private var removeOverlayButton: some View {
        Button(action: onRemove) {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 16, weight: .semibold))
                .symbolRenderingMode(.palette)
                .foregroundStyle(ZDRColor.primaryActionInk, ZDRColor.primaryActionFill)
                .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .offset(x: 16, y: -16)
        .accessibilityLabel(Text("Remove \(photo.filename)"))
    }
}

struct ZDRCameraCaptureSheet: UIViewControllerRepresentable {
    let onCaptureJPEGData: @MainActor @Sendable (Data) -> Void
    let onCancel: @MainActor @Sendable () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onCaptureJPEGData: onCaptureJPEGData, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            picker.sourceType = .camera
            picker.cameraCaptureMode = .photo
        }
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        private let onCaptureJPEGData: @MainActor @Sendable (Data) -> Void
        private let onCancel: @MainActor @Sendable () -> Void

        init(
            onCaptureJPEGData: @escaping @MainActor @Sendable (Data) -> Void,
            onCancel: @escaping @MainActor @Sendable () -> Void
        ) {
            self.onCaptureJPEGData = onCaptureJPEGData
            self.onCancel = onCancel
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            onCancel()
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            let capturedImage = (info[.editedImage] as? UIImage) ?? (info[.originalImage] as? UIImage)
            guard let capturedImage else {
                onCancel()
                return
            }
            let deliver = onCaptureJPEGData
            let cancel = onCancel
            Task.detached(priority: .userInitiated) {
                let rawJPEG = capturedImage.jpegData(compressionQuality: 0.85)
                let bounded = rawJPEG.map { RootAgentView.encodePickedPhotoJPEG($0) }
                await MainActor.run {
                    if let bounded, !bounded.isEmpty {
                        deliver(bounded)
                    } else {
                        cancel()
                    }
                }
            }
        }
    }
}

// MARK: - Scrollable Live Dictation Transcript Preview

private struct DictationTranscriptPreview: View {
    let text: String
    let shape: RoundedRectangle

    @State private var measuredHeight: CGFloat = 44

    var body: some View {
        let clampedHeight = min(max(measuredHeight, 40), 160)
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: measuredHeight > 160) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(text)
                        .font(ZDRTypography.prose)
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)

                    Color.clear
                        .frame(height: 1)
                        .id("dictation-preview-bottom")
                }
                .padding(.horizontal, ZDRSpacing.md)
                .padding(.vertical, ZDRSpacing.xs)
                .onGeometryChange(for: CGFloat.self) { geo in
                    geo.size.height
                } action: { newHeight in
                    if abs(newHeight - measuredHeight) > 0.5 {
                        measuredHeight = newHeight
                    }
                }
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: clampedHeight)
            .background(ZDRColor.surface, in: shape)
            .zdrHairlineBorder(in: shape)
            .onChange(of: text) { _, _ in
                proxy.scrollTo("dictation-preview-bottom", anchor: .bottom)
            }
            .accessibilityIdentifier("composer.dictationPreview")
        }
    }
}

// MARK: - Isolated 40 Hz Voice Dictation Waveform Leaf (`P1.4`)

/// Confines 40 Hz `coordinator.dictationAudioLevel` and 1 Hz `dictationElapsedSeconds` updates
/// to the waveform leaf so `IsolatedComposerBarView` never re-renders buttons, pills, or attachments.
struct LiveDictationWaveformLeaf: View {
    let coordinator: HarnessCoordinator
    let canSend: Bool
    let onTogglePause: () -> Void
    let onDiscard: () -> Void
    let onSend: () -> Void
    let onStop: () -> Void

    internal func handleSelectVoiceLanguage(_ id: String) {
        coordinator.setVoiceLanguage(id == "auto" ? .automatic : .fixed(id))
    }

    var body: some View {
        let languageOptions: [(id: String, title: String, isSelected: Bool)] = [
            ("auto", "Automatic (All languages)", coordinator.voiceLanguageSelection == .automatic)
        ] + coordinator.availableVoiceLanguages.map { option in
            (option.id, option.displayName, coordinator.voiceLanguageSelection == .fixed(option.id))
        }

        ZDRVoiceWaveformView(
            audioLevel: coordinator.dictationAudioLevel,
            isListening: coordinator.isDictating,
            isPaused: coordinator.isDictationPaused,
            elapsedSeconds: coordinator.dictationElapsedSeconds,
            languageBadge: coordinator.voiceLanguageBadgeLabel,
            languageOptions: languageOptions,
            onSelectLanguage: handleSelectVoiceLanguage,
            canSend: canSend,
            onTogglePause: onTogglePause,
            onDiscard: onDiscard,
            onSend: onSend,
            onStop: onStop
        )
    }
}

// MARK: - Lazy Transferable Share Payloads (`P0.1`)

/// Lazily runs `coordinator.redactedShareText(_:)` ONLY when the user taps Share,
/// eliminating synchronous Keychain IPC and 6-regex `SecretScanner.redact` from SwiftUI `body`.
struct ZDRRedactedTextTransferable: Transferable, Sendable {
    let rawText: String
    private let computeRedacted: @Sendable () async -> String

    @MainActor
    init(rawText: String, coordinator: HarnessCoordinator) {
        self.rawText = rawText
        self.computeRedacted = { [weak coordinator] in
            await MainActor.run {
                guard let coordinator else {
                    return SecretScanner.redact(rawText).redacted
                }
                return coordinator.redactedShareText(rawText)
            }
        }
    }

    func exportData() async -> Data {
        let redacted = await computeRedacted()
        return Data(redacted.utf8)
    }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .utf8PlainText) { item in
            await item.exportData()
        }
    }
}

/// Lazily runs `coordinator.exportSessionMarkdown(id:)` ONLY when the user taps Share in the sidebar.
struct ZDRSessionMarkdownTransferable: Transferable, Sendable {
    let sessionID: String
    let sessionTitle: String
    private let computeMarkdown: @Sendable () async -> String

    @MainActor
    init(sessionID: String, sessionTitle: String, coordinator: HarnessCoordinator) {
        self.sessionID = sessionID
        self.sessionTitle = sessionTitle
        self.computeMarkdown = { [weak coordinator] in
            await MainActor.run {
                guard let coordinator else { return "" }
                return coordinator.exportSessionMarkdown(id: sessionID)
            }
        }
    }

    func exportData() async -> Data {
        let markdown = await computeMarkdown()
        return Data(markdown.utf8)
    }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .utf8PlainText) { item in
            await item.exportData()
        }
    }
}

// MARK: - Non-Observable 120 Hz Scroll & Milestone Tracker (`P0.3`)

/// Plain reference box held in `@State` so 120 Hz scroll-geometry and milestone mutations
/// never invalidate `IsolatedConversationStreamView.body`.
@MainActor
final class StreamScrollTracker {
    static let autoFollowMinInterval: Duration = .milliseconds(75)

    var latestMetrics: StreamScrollMetrics = .zero
    var autoFollow: StreamAutoFollowState
    var hapticTracker = StreamHapticMilestoneTracker()
    var lastAutoFollowScrollAt: ContinuousClock.Instant?

    init(isAutoFollowing: Bool = true) {
        self.autoFollow = StreamAutoFollowState(isAutoFollowing: isAutoFollowing)
    }

    func shouldPerformThrottledAutoFollow(now: ContinuousClock.Instant = .now) -> Bool {
        if let last = lastAutoFollowScrollAt, now - last < Self.autoFollowMinInterval {
            return false
        }
        lastAutoFollowScrollAt = now
        return true
    }

    func resetForSessionSwitch() {
        autoFollow.resetForSessionSwitch()
        latestMetrics = .zero
        hapticTracker.reset()
        lastAutoFollowScrollAt = nil
    }
}

// MARK: - Isolated Layer 1: Conversation Stream, Smooth Auto-Follow & Floating Overlays

/// Strictly isolated conversation leaf view owning the `ScrollView`, `LazyVStack`,
/// streaming `messages`, isolated thinking row, smooth native iOS 26/27 bottom-following,
/// and non-layout-shifting `.overlay(alignment: .bottom)` controls (Scroll-to-Bottom orb
/// & Minimized Approval pill).
struct IsolatedConversationStreamView: View {
    let coordinator: HarnessCoordinator
    let canvasState: RootCanvasUIState
    let isComposerFocused: FocusState<Bool>.Binding

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @FocusState private var isFindFieldFocused: Bool
    @State private var scrollTracker: StreamScrollTracker
    @State private var showScrollToBottomOrb: Bool
    @State private var baselineMessageIDs: Set<String> = []
    @State private var cachedSearchableMessages: [ZDRSearchableMessage] = []
    @State private var sendHapticTick = 0
    @State private var selectionHapticTick = 0
    @State private var firstTokenHapticTick = 0
    @State private var streamCompletedHapticTick = 0

    init(
        coordinator: HarnessCoordinator,
        canvasState: RootCanvasUIState,
        isComposerFocused: FocusState<Bool>.Binding,
        initialIsNearBottom: Bool = true
    ) {
        self.coordinator = coordinator
        self.canvasState = canvasState
        self.isComposerFocused = isComposerFocused
        _scrollTracker = State(initialValue: StreamScrollTracker(isAutoFollowing: initialIsNearBottom))
        _showScrollToBottomOrb = State(initialValue: !initialIsNearBottom)
    }

    internal func handleOpenUpdateURL(_ updateURL: URL, urlOpener: ((URL) -> Void)? = nil) {
        ZDRURLOpening.open(updateURL, using: openURL, override: urlOpener)
    }

    internal func handleDismissUpdateBanner() {
        selectionHapticTick += 1
        coordinator.isUpdateBannerDismissed = true
    }

    internal func handleRestoreApprovalFromOverlay() {
        selectionHapticTick += 1
        coordinator.restoreMinimizedApproval()
    }

    internal func handleScrollToBottomFromOverlay() {
        selectionHapticTick += 1
        canvasState.requestScrollToBottom()
    }

    internal func handleCloseFindBar() {
        isFindFieldFocused = false
        cachedSearchableMessages = []
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            canvasState.findState.closeAndWipe()
        }
    }

    var body: some View {
        let isEmpty = coordinator.messages.isEmpty
        let hasPlanOrTodos = coordinator.activePlan != nil || !coordinator.todos.isEmpty
        let shouldShowScrollOrb = showScrollToBottomOrb
            && !isEmpty
            && !isComposerFocused.wrappedValue
            && !coordinator.isEditingMessage

        VStack(spacing: 0) {
            if canvasState.findState.isPresented && !isEmpty {
                ZDRConversationFindBar(
                    query: Binding(
                        get: { canvasState.findState.query },
                        set: { newValue in
                            let snapshot = cachedSearchableMessages.isEmpty
                                ? buildSearchableMessages()
                                : cachedSearchableMessages
                            canvasState.findState.updateQuery(newValue, in: snapshot)
                        }
                    ),
                    matchCounterLabel: canvasState.findState.matchCounterLabel,
                    hasMatches: !canvasState.findState.matchedMessageIDs.isEmpty,
                    disableKeyboardLearning: coordinator.disableKeyboardLearning,
                    isFocused: $isFindFieldFocused,
                    onPrevious: {
                        canvasState.findState.stepPrevious()
                    },
                    onNext: {
                        canvasState.findState.stepNext()
                    },
                    onClose: handleCloseFindBar
                )
                .padding(.horizontal, ZDRSpacing.screenMargin)
                .padding(.top, ZDRSpacing.xs)
                .padding(.bottom, ZDRSpacing.xxs)
                .transition(.opacity)
            }

            if case .updateRecommended(let manifest, let graceEndsAt, let updateURL) = coordinator.appUpdateStatus,
               !coordinator.isUpdateBannerDismissed {
                ZDRSectionNotice(
                    systemImage: "arrow.down.circle",
                    message: Self.updateRecommendedBannerMessage(
                        manifest: manifest,
                        graceEndsAt: graceEndsAt
                    ),
                    tone: graceEndsAt != nil ? .warning : .neutral,
                    actionTitle: "Update",
                    onAction: { handleOpenUpdateURL(updateURL) },
                    secondaryActionTitle: "Later",
                    onSecondaryAction: handleDismissUpdateBanner
                )
                .padding(.horizontal, ZDRSpacing.screenMargin)
                .padding(.top, ZDRSpacing.xs)
                .padding(.bottom, ZDRSpacing.xxs)
                .accessibilityIdentifier("canvas.updateRecommendedBanner")
                .transition(.opacity)
            }

            if coordinator.activeTarget.isAgentTarget {
                IsolatedAgentControlChromeView(
                    coordinator: coordinator,
                    canvasState: canvasState
                )
                .padding(.horizontal, ZDRSpacing.screenMargin)
                .padding(.top, ZDRSpacing.xxs)
                .padding(.bottom, ZDRSpacing.xs)
                .layoutPriority(1)
                .transition(.opacity)
            }

            ZStack {
                conversationScrollView
                    .id(coordinator.activeSessionID)
                    .opacity(isEmpty ? 0 : 1)
                    .allowsHitTesting(!isEmpty)
                    .accessibilityHidden(isEmpty)

                Group {
                    if isEmpty {
                        IsolatedEmptyCanvasView(
                            coordinator: coordinator,
                            canvasState: canvasState,
                            isComposerFocused: isComposerFocused,
                            onSendHaptic: { sendHapticTick += 1 },
                            onSelectionHaptic: { selectionHapticTick += 1 }
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.opacity)
                    }
                }
                .animation(ZDRMotion.snappy(reduceMotion: reduceMotion), value: isEmpty)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                StreamFloatingOverlayView(
                    coordinator: coordinator,
                    showScrollToBottomOrb: shouldShowScrollOrb,
                    onRestoreApproval: handleRestoreApprovalFromOverlay,
                    onScrollToBottom: handleScrollToBottomFromOverlay
                )
            }

            if hasPlanOrTodos {
                IsolatedPlanTasksStripView(
                    coordinator: coordinator,
                    canvasState: canvasState,
                    onFocusComposer: {
                        isComposerFocused.wrappedValue = true
                    }
                )
                .padding(.horizontal, ZDRSpacing.screenMargin)
                .padding(.top, ZDRSpacing.xxs)
                .padding(.bottom, ZDRSpacing.xs)
                .transition(.opacity)
            }
        }
        .animation(ZDRMotion.snappy(reduceMotion: reduceMotion), value: hasPlanOrTodos)
        .onAppear {
            baselineMessageIDs = Set(coordinator.messages.map(\.id))
            canvasState.updateHasMessages(!coordinator.messages.isEmpty)
            canvasState.updateHasSessionChanges(
                !coordinator.sessionDiffs.isEmpty || !coordinator.checkpoints.isEmpty
            )
        }
        .onChange(of: isEmpty, initial: true) { _, nowEmpty in
            canvasState.updateHasMessages(!nowEmpty)
        }
        .onChange(
            of: !coordinator.sessionDiffs.isEmpty || !coordinator.checkpoints.isEmpty,
            initial: true
        ) { _, hasChanges in
            canvasState.updateHasSessionChanges(hasChanges)
        }
        .onChange(of: coordinator.activeSessionID) { _, _ in
            scrollTracker.resetForSessionSwitch()
            syncOrbVisibility(scrollTracker.autoFollow.showScrollToBottomOrb, animated: false)
            cachedSearchableMessages = []
            baselineMessageIDs = Set(coordinator.messages.map(\.id))
        }
        .onChange(of: canvasState.pendingFindOpenToken) { _, _ in
            guard !coordinator.messages.isEmpty else { return }
            let query = canvasState.pendingFindQuery
            canvasState.pendingFindQuery = ""
            let snapshot = buildSearchableMessages()
            cachedSearchableMessages = snapshot
            withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                canvasState.findState.open(initialQuery: query, in: snapshot)
            }
            isFindFieldFocused = true
        }
        .onChange(of: coordinator.messages.count) { _, _ in
            recomputeFindMatchesIfPresented()
        }
        .onChange(of: coordinator.isGenerating) { _, nowGenerating in
            if !nowGenerating {
                recomputeFindMatchesIfPresented()
            }
        }
        .zdrSensoryFeedback(.impact(weight: .light, intensity: 0.65), trigger: sendHapticTick, enabled: hapticsEnabled)
        .zdrSensoryFeedback(.selection, trigger: selectionHapticTick, enabled: hapticsEnabled)
        .zdrSensoryFeedback(.impact(weight: .light, intensity: 0.45), trigger: firstTokenHapticTick, enabled: hapticsEnabled)
        .zdrSensoryFeedback(.impact(weight: .light, intensity: 0.5), trigger: streamCompletedHapticTick, enabled: hapticsEnabled)
    }

    private func evaluateStreamHapticMilestones(lastMessage: ChatMessage?, isGenerating: Bool) {
        switch scrollTracker.hapticTracker.evaluate(lastMessage: lastMessage, isGenerating: isGenerating) {
        case .none:
            break
        case .firstToken:
            firstTokenHapticTick += 1
        case .completed:
            streamCompletedHapticTick += 1
        }
    }

    private func notifyLiveFirstToken(messageID: String) {
        if scrollTracker.hapticTracker.activeStreamMessageID != messageID {
            scrollTracker.hapticTracker.activeStreamMessageID = messageID
            firstTokenHapticTick += 1
        }
    }

    private func syncOrbVisibility(_ visible: Bool, animated: Bool) {
        guard visible != showScrollToBottomOrb else { return }
        if animated {
            withAnimation(ZDRMotion.smooth(reduceMotion: reduceMotion)) {
                showScrollToBottomOrb = visible
            }
        } else {
            showScrollToBottomOrb = visible
        }
    }

    private func scrollToBottomAnchor(using scrollProxy: ScrollViewProxy, animated: Bool) {
        if animated {
            withAnimation(ZDRMotion.smooth(reduceMotion: false)) {
                scrollProxy.scrollTo("stream-bottom-anchor", anchor: .bottom)
            }
        } else {
            scrollProxy.scrollTo("stream-bottom-anchor", anchor: .bottom)
        }
    }

    private func recomputeFindMatchesIfPresented() {
        guard canvasState.findState.isPresented else { return }
        if coordinator.messages.isEmpty {
            isFindFieldFocused = false
            cachedSearchableMessages = []
            canvasState.findState.closeAndWipe()
        } else {
            let snapshot = buildSearchableMessages()
            cachedSearchableMessages = snapshot
            canvasState.findState.recomputeMatches(in: snapshot)
        }
    }

    private static func updateRecommendedBannerMessage(
        manifest: ZDRAppReleaseManifest,
        graceEndsAt: Date?
    ) -> String {
        if let graceEndsAt {
            let deadline = graceEndsAt.formatted(date: .abbreviated, time: .shortened)
            return "ZDR.sh \(manifest.latestVersion) is available. Update by \(deadline)."
        }
        return "ZDR.sh \(manifest.latestVersion) is available."
    }

    private func buildSearchableMessages() -> [ZDRSearchableMessage] {
        coordinator.messages.compactMap { msg in
            guard msg.role != .notice else { return nil }
            return ZDRSearchableMessage(
                id: msg.id,
                text: msg.text,
                reasoning: msg.reasoning,
                toolText: RootAgentView.toolSearchText(for: msg.toolCalls)
            )
        }
    }

    private var conversationScrollView: some View {
        let messages = coordinator.messages
        let lastMessage = messages.last
        let isStreamingLast = lastMessage?.isStreaming == true
        let hasStreamingAssistantRow = messages.contains(where: { $0.role == .assistant && $0.isStreaming })
        let hasLiveImageGenerating = lastMessage?.generatedImages.contains(where: \.isGenerating) == true
        let hasMessageLiveReasoningBox = lastMessage.map {
            $0.role == .assistant && $0.isStreaming && $0.text.isEmpty && !($0.reasoning?.isEmpty ?? true)
        } == true
        let isFindPresented = canvasState.findState.isPresented
        let activeFindMatchID = isFindPresented ? canvasState.findState.activeMatchMessageID : nil
        let activeFindQuery = isFindPresented ? canvasState.findState.query : ""
        let copiedMessageID = canvasState.copiedMessageID
        let allDeviceActionStates = canvasState.deviceActionStates
        let editingMessageID = coordinator.editingUserMessageID
        let isGeneratingNow = coordinator.isGenerating
        let selectedModelID = coordinator.selectedModelID
        let modelsByID = Dictionary(
            coordinator.models.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        // Single O(N) forward pass for `hasPrecedingUserPrompt` instead of O(N^2) per row (`P0.3`).
        var precedingPromptFlags: [Bool] = []
        precedingPromptFlags.reserveCapacity(messages.count)
        var seenUserPrompt = false
        for msg in messages {
            precedingPromptFlags.append(seenUserPrompt)
            if msg.role == .user && !msg.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                seenUserPrompt = true
            }
        }

        let rowActions = ConversationRowActionHandler(
            coordinator: coordinator,
            canvasState: canvasState,
            onSelectionHaptic: { selectionHapticTick += 1 },
            onSendHaptic: { sendHapticTick += 1 },
            onFocusComposer: { isComposerFocused.wrappedValue = true }
        )

        return ScrollViewReader { scrollProxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: ZDRSpacing.turnGap) {
                    ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                        let isActiveMatch = activeFindMatchID == message.id
                        let rowHighlightQuery: String? = (isFindPresented && isActiveMatch)
                            ? activeFindQuery
                            : nil
                        let animateEntrance = message.role == .user
                            && !baselineMessageIDs.contains(message.id)

                        if message.role == .assistant && message.isStreaming {
                            LiveStreamingMessageRow(
                                coordinator: coordinator,
                                message: message,
                                draft: coordinator.streamingDraft,
                                actions: rowActions,
                                isActiveFindMatch: isActiveMatch,
                                findHighlightQuery: rowHighlightQuery,
                                onFirstToken: { msgID in
                                    notifyLiveFirstToken(messageID: msgID)
                                }
                            )
                            .id(message.id)
                        } else {
                            let modelLabel = ZDRModelCatalog.displayName(
                                for: message.modelID ?? selectedModelID,
                                catalogByID: modelsByID
                            )
                            let rowPrefix = "\(message.id)::"
                            let rowActionStates: [String: ZDRDeviceActionCardState] = allDeviceActionStates.isEmpty
                                ? [:]
                                : allDeviceActionStates.filter { $0.key.hasPrefix(rowPrefix) }
                            ConversationMessageRowView(
                                message: message,
                                actions: rowActions,
                                isActiveFindMatch: isActiveMatch,
                                findHighlightQuery: rowHighlightQuery,
                                isBeingEdited: editingMessageID == message.id,
                                isCopied: copiedMessageID == message.id,
                                canRegenerate: !isGeneratingNow && precedingPromptFlags[index],
                                canEditUserMessage: !isGeneratingNow,
                                modelLabel: modelLabel,
                                deviceActionStates: rowActionStates,
                                animateEntrance: animateEntrance,
                                reduceMotion: reduceMotion
                            )
                            .equatable()
                            .id(message.id)
                        }
                    }

                    if isGeneratingNow && !hasStreamingAssistantRow && !hasLiveImageGenerating && !hasMessageLiveReasoningBox {
                        LiveThinkingContainerView(coordinator: coordinator)
                            .id("thinking-row")
                    }

                    Color.clear
                        .frame(height: 64)
                        .id("stream-bottom-anchor")
                }
                .scrollTargetLayout()
                .frame(maxWidth: ZDRSpacing.proseMaxWidth, alignment: .leading)
                .padding(.horizontal, ZDRSpacing.screenMargin)
                .padding(.top, ZDRSpacing.sm)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .zdrSoftScrollEdge()
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: activeFindMatchID) { _, matchID in
                guard let matchID else { return }
                scrollTracker.autoFollow.isAutoFollowing = false
                if reduceMotion {
                    scrollProxy.scrollTo(matchID, anchor: .center)
                } else {
                    withAnimation(ZDRMotion.smooth(reduceMotion: false)) {
                        scrollProxy.scrollTo(matchID, anchor: .center)
                    }
                }
            }
            .onChange(of: canvasState.scrollToBottomToken) { _, _ in
                scrollTracker.autoFollow.pinToBottom()
                scrollTracker.lastAutoFollowScrollAt = .now
                syncOrbVisibility(false, animated: true)
                scrollToBottomAnchor(using: scrollProxy, animated: !reduceMotion)
            }
            .onScrollPhaseChange { _, newPhase in
                scrollTracker.autoFollow.handleScrollPhaseChange(
                    to: newPhase,
                    distanceFromBottom: scrollTracker.latestMetrics.distanceFromBottom,
                    isScrollable: scrollTracker.latestMetrics.isScrollable
                )
                syncOrbVisibility(scrollTracker.autoFollow.showScrollToBottomOrb, animated: true)
            }
            .onScrollGeometryChange(for: StreamScrollMetrics.self) { geometry in
                StreamScrollMetrics(geometry: geometry)
            } action: { _, metrics in
                scrollTracker.latestMetrics = metrics
                let shouldFollow = scrollTracker.autoFollow.handleGeometryChange(
                    metrics: metrics,
                    isStreaming: isStreamingLast || coordinator.isGenerating
                )
                syncOrbVisibility(scrollTracker.autoFollow.showScrollToBottomOrb, animated: true)
                if shouldFollow && scrollTracker.shouldPerformThrottledAutoFollow() {
                    scrollProxy.scrollTo("stream-bottom-anchor", anchor: .bottom)
                }
            }
            .onChange(of: messages.count) { oldCount, newCount in
                guard newCount > oldCount else { return }
                let appendedUserOrStartedReply = messages.suffix(2).contains(where: { $0.role == .user })
                    || coordinator.isGenerating
                if appendedUserOrStartedReply {
                    scrollTracker.autoFollow.pinToBottom()
                    scrollTracker.lastAutoFollowScrollAt = .now
                    syncOrbVisibility(false, animated: true)
                    let sessionAtTrigger = coordinator.activeSessionID
                    let shouldAnimate = !reduceMotion
                    Task { @MainActor in
                        await Task.yield()
                        guard coordinator.activeSessionID == sessionAtTrigger else { return }
                        scrollToBottomAnchor(using: scrollProxy, animated: shouldAnimate)
                    }
                } else if scrollTracker.autoFollow.isAutoFollowing {
                    scrollTracker.lastAutoFollowScrollAt = .now
                    let sessionAtTrigger = coordinator.activeSessionID
                    let shouldAnimate = !reduceMotion
                    Task { @MainActor in
                        await Task.yield()
                        guard coordinator.activeSessionID == sessionAtTrigger else { return }
                        scrollToBottomAnchor(using: scrollProxy, animated: shouldAnimate)
                    }
                }
            }
            .onChange(of: coordinator.isGenerating) { _, nowGenerating in
                evaluateStreamHapticMilestones(
                    lastMessage: coordinator.messages.last,
                    isGenerating: nowGenerating
                )
            }
        }
    }
}

// MARK: - Shared Conversation Row Action Handler

/// Shared `@MainActor` action delegate used by both settled `ConversationMessageRowView`
/// and `LiveStreamingMessageRow` so row interaction paths stay DRY and unit-testable.
@MainActor
struct ConversationRowActionHandler {
    let coordinator: HarnessCoordinator
    let canvasState: RootCanvasUIState
    let onSelectionHaptic: () -> Void
    let onSendHaptic: () -> Void
    let onFocusComposer: () -> Void
    let photoSaver: @Sendable (Data) async -> ZDRPhotoSaveResult

    init(
        coordinator: HarnessCoordinator,
        canvasState: RootCanvasUIState,
        onSelectionHaptic: @escaping () -> Void = {},
        onSendHaptic: @escaping () -> Void = {},
        onFocusComposer: @escaping () -> Void = {},
        photoSaver: @escaping @Sendable (Data) async -> ZDRPhotoSaveResult = { await ZDRPhotoLibrarySaver.saveImageData($0) }
    ) {
        self.coordinator = coordinator
        self.canvasState = canvasState
        self.onSelectionHaptic = onSelectionHaptic
        self.onSendHaptic = onSendHaptic
        self.onFocusComposer = onFocusComposer
        self.photoSaver = photoSaver
    }

    func tapAttachedPhoto(at index: Int, in photos: [AttachedPhotoItem]) {
        if canvasState.presentAttachedPhoto(at: index, in: photos) {
            onSelectionHaptic()
        }
    }

    func copySensitiveText(_ text: String) {
        onSelectionHaptic()
        SafePasteboard.copySensitive(text)
    }

    func copyAssistantMessage(_ message: ChatMessage) {
        onSelectionHaptic()
        canvasState.copyMessageText(message)
    }

    func beginEditingMessage(id: String, reduceMotion: Bool) {
        onSelectionHaptic()
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            coordinator.beginEditingMessage(id: id)
        }
        onFocusComposer()
    }

    func regenerateAssistant(id: String) {
        onSendHaptic()
        canvasState.requestScrollToBottom()
        Task { await coordinator.regenerateAssistantMessage(id: id) }
    }

    func expandDiff(_ diff: FileDiffRecord) {
        canvasState.expandDiff(diff)
    }

    func openSafeURL(_ url: URL) {
        canvasState.presentExternalURL(url)
    }

    func tapGeneratedImage(_ item: GeneratedImageItem, messageID: String) {
        if canvasState.presentGeneratedImage(item, messageID: messageID) {
            onSelectionHaptic()
        }
    }

    @discardableResult
    func saveGeneratedImage(_ data: Data) async -> Bool {
        let result = await photoSaver(data)
        if let error = RootAgentView.bannerError(forPhotoSaveResult: result) {
            coordinator.bannerError = error
        }
        return result == .saved
    }

    func copyGeneratedImage(_ data: Data) {
        if ImageLightboxView.isPNGData(data) {
            if ImageLightboxView.copyPNGToPasteboard(uiImage: nil, fallbackData: data) {
                onSelectionHaptic()
            }
            return
        }
        let image = ZDRDecodedImageCache.shared.image(
            forKey: "copy-gen-\(ZDRDecodedImageCache.fastFingerprint(for: data))",
            data: data,
            bucket: .full
        ) ?? UIImage(data: data)
        if ImageLightboxView.copyPNGToPasteboard(uiImage: image, fallbackData: data) {
            onSelectionHaptic()
        }
    }

    func regenerateGeneratedImage(messageID: String, imageID: String) {
        onSendHaptic()
        canvasState.requestScrollToBottom()
        Task { await coordinator.regenerateImage(messageID: messageID, imageID: imageID) }
    }

    func triggerDeviceAction(_ proposal: ZDRDeviceActionProposal, messageID: String) {
        onSelectionHaptic()
        canvasState.performDeviceAction(proposal, messageID: messageID)
    }
}

// MARK: - Equatable Settled Message Row Leaf (`P0.1`, `P0.2`, `P0.3`)

/// Value-equatable conversation row leaf so settled historical rows NEVER re-evaluate
/// during 120 Hz token streaming, scroll-geometry updates, or unrelated Find keystrokes.
struct ConversationMessageRowView: View, Equatable {
    let message: ChatMessage
    let actions: ConversationRowActionHandler
    let isActiveFindMatch: Bool
    let findHighlightQuery: String?
    let isBeingEdited: Bool
    let isCopied: Bool
    let canRegenerate: Bool
    let canEditUserMessage: Bool
    let modelLabel: String
    let deviceActionStates: [String: ZDRDeviceActionCardState]
    let animateEntrance: Bool
    let reduceMotion: Bool

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL

    nonisolated static func == (lhs: ConversationMessageRowView, rhs: ConversationMessageRowView) -> Bool {
        lhs.message == rhs.message
            && lhs.isActiveFindMatch == rhs.isActiveFindMatch
            && lhs.findHighlightQuery == rhs.findHighlightQuery
            && lhs.isBeingEdited == rhs.isBeingEdited
            && lhs.isCopied == rhs.isCopied
            && lhs.canRegenerate == rhs.canRegenerate
            && lhs.canEditUserMessage == rhs.canEditUserMessage
            && lhs.modelLabel == rhs.modelLabel
            && lhs.deviceActionStates == rhs.deviceActionStates
            && lhs.animateEntrance == rhs.animateEntrance
            && lhs.reduceMotion == rhs.reduceMotion
    }

    internal func handleSaveGeneratedImage(_ item: GeneratedImageItem) async -> Bool {
        guard let data = item.pngData else { return false }
        return await actions.saveGeneratedImage(data)
    }

    internal func handleCopyGeneratedImage(_ item: GeneratedImageItem) {
        guard let data = item.pngData else { return }
        actions.copyGeneratedImage(data)
    }

    internal func handleOpenDeviceActionSettings() { handleOpenDeviceActionSettings(urlOpener: nil) }
    internal func handleOpenDeviceActionSettings(urlOpener: ((URL) -> Void)?) {
        if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
            ZDRURLOpening.open(settingsURL, using: openURL, override: urlOpener)
        }
    }

    @ViewBuilder
    internal var userMessageContextMenuContent: some View {
        Button { actions.copySensitiveText(message.text) } label: {
            Label("Copy message", systemImage: "doc.on.doc")
        }
        if canEditUserMessage {
            Button { actions.beginEditingMessage(id: message.id, reduceMotion: reduceMotion) } label: {
                Label("Edit and resend", systemImage: "pencil.line")
            }
        }
    }

    @ViewBuilder
    internal func assistantContextMenuContent(sharePayloadText: String) -> some View {
        Button { actions.copyAssistantMessage(message) } label: {
            Label("Copy response", systemImage: "doc.on.doc")
        }

        ShareLink(
            item: ZDRRedactedTextTransferable(rawText: sharePayloadText, coordinator: actions.coordinator),
            preview: SharePreview("Response")
        ) {
            Label("Share response", systemImage: "square.and.arrow.up")
        }

        if canRegenerate {
            Button { actions.regenerateAssistant(id: message.id) } label: {
                Label("Regenerate", systemImage: "arrow.clockwise")
            }
        }
    }

    var body: some View {
        let showUserHighlight = message.role == .user && (isActiveFindMatch || isBeingEdited)

        Group {
            switch message.role {
            case .user:
                ZDRUserMessageBubble(
                    text: message.text,
                    attachmentNames: message.attachments,
                    photoDataList: message.attachedPhotos.map(\.jpegData),
                    photoIDs: message.attachedPhotos.map(\.id),
                    isHighlighted: showUserHighlight,
                    onTapPhoto: { actions.tapAttachedPhoto(at: $0, in: message.attachedPhotos) }
                )
                .zdrMessageEntrance(isUserMessage: true, shouldAnimateEntrance: animateEntrance)
                .contextMenu {
                    userMessageContextMenuContent
                }

            case .assistant:
                VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
                    if isActiveFindMatch {
                        findMatchBadge
                    }

                    if let reasoning = message.reasoning, !reasoning.isEmpty {
                        ZDRReasoningDisclosure(
                            durationSeconds: message.reasoningDurationSeconds,
                            reasoningText: reasoning,
                            reasoningWordCount: message.reasoningWordCount,
                            isStreaming: false,
                            onCopy: SafePasteboard.copySensitiveDefault
                        )
                    }

                    if !message.toolCalls.isEmpty {
                        VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                            ForEach(message.toolCalls) { tool in
                                let expandForFind = isActiveFindMatch
                                    && (findHighlightQuery.map { RootAgentView.toolCallMatchesQuery(tool, query: $0) } ?? false)
                                CollapsibleToolRow(
                                    systemImage: tool.sfSymbolName,
                                    title: tool.title,
                                    status: RootAgentView.toolStatus(for: tool),
                                    commandPreview: tool.commandPreview,
                                    output: tool.output,
                                    diffFilePath: tool.diff?.path,
                                    unifiedDiff: tool.diff?.unifiedDiff,
                                    initiallyExpanded: tool.isExpanded || expandForFind,
                                    onCopy: SafePasteboard.copySensitiveDefault,
                                    onExpandDiff: tool.diff.map { diff in { actions.expandDiff(diff) } }
                                )
                                .id(expandForFind ? "\(tool.id)-find" : tool.id)
                            }
                        }
                    }

                    if !message.generatedImages.isEmpty {
                        VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
                            ForEach(message.generatedImages) { item in
                                ZDRGeneratedImageCard(
                                    imageID: item.id,
                                    prompt: item.prompt,
                                    styleLabel: item.style.displayName,
                                    pngData: item.pngData,
                                    isGenerating: item.isGenerating,
                                    errorMessage: item.errorMessage,
                                    createdAt: item.createdAt,
                                    onTapImage: { actions.tapGeneratedImage(item, messageID: message.id) },
                                    onSaveAsync: { await handleSaveGeneratedImage(item) },
                                    onCopy: { handleCopyGeneratedImage(item) },
                                    onRegenerate: canEditUserMessage ? { actions.regenerateGeneratedImage(messageID: message.id, imageID: item.id) } : nil
                                )
                            }
                        }
                    }

                    let parsedActions = ZDRDeviceActionParser.extract(
                        from: message.text,
                        isStreaming: false
                    )
                    let cleanedMarkdown = parsedActions.cleanedMarkdown
                    let sharePayloadText = cleanedMarkdown.isEmpty ? message.text : cleanedMarkdown

                    if !cleanedMarkdown.isEmpty {
                        EditorialMarkdownView(
                            markdown: cleanedMarkdown,
                            isStreaming: false,
                            onCopyCode: SafePasteboard.copySensitiveDefault,
                            onOpenSafeURL: actions.openSafeURL
                        )
                        .equatable()
                        .contextMenu {
                            assistantContextMenuContent(sharePayloadText: sharePayloadText)
                        }
                    }

                    if !parsedActions.actions.isEmpty {
                        VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                            ForEach(parsedActions.actions) { proposal in
                                let stateKey = RootCanvasUIState.deviceActionStateKey(
                                    messageID: message.id,
                                    proposalID: proposal.id
                                )
                                let cardState = deviceActionStates[stateKey] ?? .idle
                                ZDRDeviceActionCard(
                                    systemImage: ZDRDeviceActionPresentation.systemImage(for: proposal.kind),
                                    title: proposal.title,
                                    subtitle: ZDRDeviceActionPresentation.subtitle(for: proposal),
                                    notes: proposal.notes,
                                    actionTitle: ZDRDeviceActionPresentation.actionTitle(for: proposal.kind),
                                    state: cardState,
                                    onAction: { actions.triggerDeviceAction(proposal, messageID: message.id) },
                                    onOpenSettings: handleOpenDeviceActionSettings
                                )
                                .accessibilityIdentifier("message.deviceActionCard.\(proposal.id)")
                            }
                        }
                    }

                    if !cleanedMarkdown.isEmpty || !parsedActions.actions.isEmpty {
                        assistantActionRow(shareText: sharePayloadText)
                    }
                }
                .zdrMessageEntrance(isUserMessage: false, shouldAnimateEntrance: animateEntrance)

            case .notice:
                HStack(spacing: ZDRSpacing.xs) {
                    Image(systemName: "checkmark.circle")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .accessibilityHidden(true)
                    Text(message.text)
                        .font(ZDRTypography.metadata)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var findMatchBadge: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .font(.caption2.weight(.semibold))
                .accessibilityHidden(true)
            Text("Match")
                .font(ZDRTypography.micro.weight(.semibold))
        }
        .foregroundStyle(ZDRColor.brandAccentText)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(ZDRColor.brandAccent.opacity(0.14), in: Capsule())
        .zdrHairlineBorder(
            in: Capsule(),
            color: ZDRColor.brandAccent.opacity(0.35),
            strongColor: ZDRColor.brandAccent
        )
        .accessibilityIdentifier("message.findMatchBadge")
    }

    private func assistantActionRow(shareText: String) -> some View {
        let metadataView = HStack(spacing: 5) {
            Text(modelLabel)
                .font(ZDRTypography.micro)
                .foregroundStyle(ZDRColor.inkTertiary)
                .lineLimit(1)
                .truncationMode(.tail)

            if let duration = message.formattedResponseDuration {
                Text("·")
                    .font(ZDRTypography.micro)
                    .foregroundStyle(ZDRColor.inkTertiary)
                    .accessibilityHidden(true)

                Text(duration)
                    .font(ZDRTypography.micro.monospacedDigit())
                    .foregroundStyle(ZDRColor.inkTertiary)
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityIdentifier("message.durationLabel")
            }
        }

        let actionsView = HStack(spacing: 0) {
            Button { actions.copyAssistantMessage(message) } label: {
                Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                    .font(.subheadline)
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(isCopied ? ZDRColor.positive : ZDRColor.inkTertiary)
                    .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("message.copyButton")
            .accessibilityLabel(Text(isCopied ? "Copied" : "Copy response"))

            if canRegenerate {
                Button { actions.regenerateAssistant(id: message.id) } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.subheadline)
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("message.regenerateButton")
                .accessibilityLabel(Text("Regenerate response"))
            }

            ShareLink(
                item: ZDRRedactedTextTransferable(rawText: shareText, coordinator: actions.coordinator),
                preview: SharePreview("Response")
            ) {
                Image(systemName: "square.and.arrow.up")
                    .font(.subheadline)
                    .foregroundStyle(ZDRColor.inkTertiary)
                    .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("message.shareButton")
            .accessibilityLabel(Text("Share response"))
        }

        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: ZDRSpacing.xxs) {
                    metadataView
                        .padding(.top, ZDRSpacing.xxs)
                    actionsView
                }
            } else {
                HStack(spacing: ZDRSpacing.xs) {
                    metadataView
                        .layoutPriority(1)
                    Spacer(minLength: ZDRSpacing.xs)
                    actionsView
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Dedicated 120 Hz Live Streaming Message Leaf (`P0.3`)

/// Observes `StreamingDraftStore` in complete isolation so 120 Hz token deltas never
/// invalidate settled historical `ConversationMessageRowView` rows.
struct LiveStreamingMessageRow: View {
    let coordinator: HarnessCoordinator
    let message: ChatMessage
    let draft: StreamingDraftStore
    let actions: ConversationRowActionHandler
    let isActiveFindMatch: Bool
    let findHighlightQuery: String?
    let onFirstToken: (String) -> Void

    internal func handleSaveGeneratedImage(_ item: GeneratedImageItem) async -> Bool {
        guard let data = item.pngData else { return false }
        return await actions.saveGeneratedImage(data)
    }

    internal func handleCopyGeneratedImage(_ item: GeneratedImageItem) {
        guard let data = item.pngData else { return }
        actions.copyGeneratedImage(data)
    }

    var body: some View {
        let draftMatches = draft.messageID == message.id
        let liveText = (draftMatches && !draft.text.isEmpty) ? draft.text : message.text
        let parsedLive = ZDRDeviceActionParser.extract(from: liveText, isStreaming: true)
        let visibleMarkdown = parsedLive.cleanedMarkdown
        let liveReasoning = (draftMatches && !draft.reasoning.isEmpty) ? draft.reasoning : (message.reasoning ?? "")
        let liveWordCount = (draftMatches && !draft.reasoning.isEmpty)
            ? draft.reasoningWordCount
            : message.reasoningWordCount
        let liveDuration: Int? = message.reasoningDurationSeconds
            ?? ((draftMatches && draft.thinkingElapsedSeconds > 0) ? draft.thinkingElapsedSeconds : nil)
        let isVisiblyEmpty = visibleMarkdown.isEmpty
            && liveReasoning.isEmpty
            && message.toolCalls.isEmpty
            && message.generatedImages.isEmpty

        VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
            if isVisiblyEmpty {
                IsolatedThinkingRowView(coordinator: coordinator)
            }

            if !liveReasoning.isEmpty {
                ZDRReasoningDisclosure(
                    durationSeconds: liveDuration,
                    reasoningText: liveReasoning,
                    reasoningWordCount: liveWordCount,
                    isStreaming: liveText.isEmpty,
                    onCopy: SafePasteboard.copySensitiveDefault
                )
            }

            if !message.toolCalls.isEmpty {
                VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                    ForEach(message.toolCalls) { tool in
                        let expandForFind = isActiveFindMatch
                            && (findHighlightQuery.map { RootAgentView.toolCallMatchesQuery(tool, query: $0) } ?? false)
                        CollapsibleToolRow(
                            systemImage: tool.sfSymbolName,
                            title: tool.title,
                            status: RootAgentView.toolStatus(for: tool),
                            commandPreview: tool.commandPreview,
                            output: tool.output,
                            diffFilePath: tool.diff?.path,
                            unifiedDiff: tool.diff?.unifiedDiff,
                            initiallyExpanded: tool.isExpanded || expandForFind,
                            onCopy: SafePasteboard.copySensitiveDefault,
                            onExpandDiff: tool.diff.map { diff in { actions.expandDiff(diff) } }
                        )
                        .id(expandForFind ? "\(tool.id)-find" : tool.id)
                    }
                }
            }

            if !message.generatedImages.isEmpty {
                VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
                    ForEach(message.generatedImages) { item in
                        ZDRGeneratedImageCard(
                            imageID: item.id,
                            prompt: item.prompt,
                            styleLabel: item.style.displayName,
                            pngData: item.pngData,
                            isGenerating: item.isGenerating,
                            errorMessage: item.errorMessage,
                            createdAt: item.createdAt,
                            onTapImage: { actions.tapGeneratedImage(item, messageID: message.id) },
                            onSaveAsync: { await handleSaveGeneratedImage(item) },
                            onCopy: { handleCopyGeneratedImage(item) },
                            onRegenerate: nil
                        )
                    }
                }
            }

            if !visibleMarkdown.isEmpty {
                EditorialMarkdownView(
                    markdown: visibleMarkdown,
                    isStreaming: true,
                    streamID: "main-\(message.id)",
                    onCopyCode: SafePasteboard.copySensitiveDefault,
                    onOpenSafeURL: actions.openSafeURL
                )
                .equatable()
                .transaction { transaction in
                    transaction.animation = nil
                }
            }
        }
        .onChange(of: !liveText.isEmpty, initial: true) { _, hasText in
            if hasText {
                onFirstToken(message.id)
            }
        }
    }
}

/// Suppresses `IsolatedThinkingRowView` once live reasoning is visibly streaming in `streamingDraft`
/// without making `IsolatedConversationStreamView` observe `streamingDraft`.
private struct LiveThinkingContainerView: View {
    let coordinator: HarnessCoordinator

    var body: some View {
        let draft = coordinator.streamingDraft
        let hasDraftReasoningOnly = draft.isActive && draft.text.isEmpty && !draft.reasoning.isEmpty
        if !hasDraftReasoningOnly {
            IsolatedThinkingRowView(coordinator: coordinator)
        }
    }
}

// MARK: - Isolated Layer 1 Agent Control Bar & Plan/Tasks Strip

/// Isolated leaf mounting `ZDRAgentControlBar` for paired computers and Cloud Sandboxes.
struct IsolatedAgentControlChromeView: View {
    let coordinator: HarnessCoordinator
    let canvasState: RootCanvasUIState

    internal func handleSelectExecutionMode(_ mode: ZDRAgentExecutionMode) {
        Task {
            await coordinator.setExecutionMode(mode == .plan ? .plan : .build)
        }
    }

    internal func handleSelectPermissionMode(_ mode: ZDRAgentPermissionMode) {
        Task {
            await coordinator.setPermissionMode(mode == .readOnly ? .readOnly : .workspaceWrite)
        }
    }

    internal func handleTapChanges() {
        canvasState.showSessionChanges = true
    }

    internal func handlePrimarySandboxAction(id: String, sandboxState: ZDRCloudSandboxState) {
        guard let action = RootAgentView.primarySandboxLifecycleAction(for: sandboxState) else { return }
        Task { await coordinator.performCloudSandboxLifecycle(identifier: id, action: action) }
    }

    internal func handleStopSandbox(id: String) {
        Task { await coordinator.performCloudSandboxLifecycle(identifier: id, action: .stop) }
    }

    internal func handleManageSandbox(id: String) {
        coordinator.openCloudSandboxDetail(boxID: id)
    }

    var body: some View {
        switch coordinator.activeTarget {
        case .pairedHarness, .loopback:
            ZDRAgentControlBar(
                context: .pairedComputer(
                    workspacePath: coordinator.activeWorkspaceCwd ?? "~",
                    gitBranch: coordinator.activeGitBranch,
                    isGitDirty: coordinator.activeGitDirty
                ),
                executionMode: coordinator.executionMode == .plan ? .plan : .build,
                permissionMode: coordinator.permissionMode == .readOnly ? .readOnly : .workspaceWrite,
                changedFilesCount: coordinator.sessionDiffs.count,
                checkpointsCount: coordinator.checkpoints.count,
                onSelectExecutionMode: handleSelectExecutionMode,
                onSelectPermissionMode: handleSelectPermissionMode,
                onTapChanges: { handleTapChanges() }
            )
            .frame(maxWidth: ZDRSpacing.proseMaxWidth)
            .frame(maxWidth: .infinity)

        case .cloudSandbox(let id, let name):
            let sandboxState = RootAgentView.cloudSandboxState(for: coordinator.activeCloudSandbox)
            ZDRAgentControlBar(
                context: .cloudSandbox(name: name, state: sandboxState),
                executionMode: coordinator.executionMode == .plan ? .plan : .build,
                permissionMode: coordinator.permissionMode == .readOnly ? .readOnly : .workspaceWrite,
                changedFilesCount: coordinator.sessionDiffs.count,
                checkpointsCount: coordinator.checkpoints.count,
                onSelectExecutionMode: handleSelectExecutionMode,
                onSelectPermissionMode: handleSelectPermissionMode,
                onTapChanges: (coordinator.sessionDiffs.isEmpty && coordinator.checkpoints.isEmpty) ? nil : { handleTapChanges() },
                onPrimaryAction: { handlePrimarySandboxAction(id: id, sandboxState: sandboxState) },
                onSecondaryStopAction: { handleStopSandbox(id: id) },
                onManageSandbox: { handleManageSandbox(id: id) }
            )
            .frame(maxWidth: ZDRSpacing.proseMaxWidth)
            .frame(maxWidth: .infinity)

        case .zdrCloud:
            EmptyView()
        }
    }
}

/// Isolated leaf mounting `ZDRPlanTasksStrip` strictly inside Layer 1 so `IsolatedTopBarView`
/// and `IsolatedComposerBarView` never subscribe to live plan or task mutations.
struct IsolatedPlanTasksStripView: View {
    let coordinator: HarnessCoordinator
    let canvasState: RootCanvasUIState
    let onFocusComposer: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    internal func handleApprovePlan() {
        canvasState.isDraftingPlanFeedback = false
        Task { await coordinator.reviewActivePlan(decision: .approveAndBuild) }
    }

    internal func handleRequestPlanChanges() {
        coordinator.cancelEditingMessage()
        coordinator.isImageCreationMode = false
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            canvasState.isDraftingPlanFeedback = true
        }
        onFocusComposer()
    }

    var body: some View {
        let plan = coordinator.activePlan
        let awaitingApproval = plan != nil && plan?.approved == nil
        ZDRPlanTasksStrip(
            planTitle: plan?.title,
            planSummary: plan?.summary,
            steps: RootAgentView.planStepDisplayItems(from: plan),
            todos: RootAgentView.todoDisplayItems(from: coordinator.todos),
            awaitingApproval: awaitingApproval,
            isActive: coordinator.isGenerating,
            onApprove: awaitingApproval ? { handleApprovePlan() } : nil,
            onRequestChanges: awaitingApproval ? { handleRequestPlanChanges() } : nil
        )
        .frame(maxWidth: ZDRSpacing.proseMaxWidth)
        .frame(maxWidth: .infinity)
        .onChange(of: awaitingApproval) { _, stillAwaiting in
            if !stillAwaiting && canvasState.isDraftingPlanFeedback {
                canvasState.isDraftingPlanFeedback = false
            }
        }
    }
}

// MARK: - Isolated Thinking Row (Traps 1s Elapsed Timer Updates)

/// Leaf view trapping `coordinator.activeStatusVerb` and `coordinator.thinkingElapsedSeconds`
/// so the 1-second thinking timer NEVER invalidates `LazyVStack`, `IsolatedComposerBarView`,
/// `IsolatedTopBarView`, or `RootAgentView`.
private struct IsolatedThinkingRowView: View {
    let coordinator: HarnessCoordinator

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let verb = coordinator.activeStatusVerb
        if let verb, !verb.isEmpty {
            QuietThinkingRow(
                status: verb,
                elapsedSeconds: coordinator.thinkingElapsedSeconds
            )
            .transition(.opacity)
            .animation(ZDRMotion.snappy(reduceMotion: reduceMotion), value: verb)
        }
    }
}

// MARK: - Non-Layout-Shifting Stream Floating Overlay (Approval Pill + Scroll-to-Bottom Orb)

/// Floats above `IsolatedComposerBarView` inside `IsolatedConversationStreamView`'s
/// `.overlay(alignment: .bottom)` so showing/hiding the Scroll-to-Bottom orb or Minimized
/// Approval pill NEVER changes `.safeAreaBar(edge: .bottom)` height or flickers the composer.
struct StreamFloatingOverlayView: View {
    let coordinator: HarnessCoordinator
    let showScrollToBottomOrb: Bool
    let onRestoreApproval: () -> Void
    let onScrollToBottom: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var isScrollOrbPulseBright = false

    private var hasMinimizedApprovalCandidate: Bool {
        coordinator.pendingApproval != nil && coordinator.isApprovalMinimized
    }

    private func isMinimizedApprovalVisible(at now: Date) -> Bool {
        guard let pending = coordinator.pendingApproval, coordinator.isApprovalMinimized else {
            return false
        }
        return !pending.isExpired(at: now)
    }

    var body: some View {
        if hasMinimizedApprovalCandidate {
            let isPaused = scenePhase != .active
                || !isMinimizedApprovalVisible(at: Date())
                || ZDRMotion.isAnimationsDisabledForTesting
            TimelineView(.animation(minimumInterval: 1.0, paused: isPaused)) { context in
                overlayRow(showMinimizedApproval: isMinimizedApprovalVisible(at: context.date))
            }
        } else {
            overlayRow(showMinimizedApproval: false)
        }
    }

    @ViewBuilder
    private func overlayRow(showMinimizedApproval: Bool) -> some View {
        if showMinimizedApproval || showScrollToBottomOrb {
            GlassEffectContainer(spacing: ZDRSpacing.sm) {
                HStack(spacing: ZDRSpacing.xs) {
                    if showMinimizedApproval {
                        Button(action: onRestoreApproval) {
                            HStack(spacing: ZDRSpacing.xs) {
                                Image(systemName: "hand.raised.fill")
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(ZDRColor.warning)
                                Text("Approval waiting")
                                    .font(ZDRTypography.control)
                                    .foregroundStyle(ZDRColor.inkPrimary)
                                Text("Review")
                                    .font(ZDRTypography.metadata.weight(.semibold))
                                    .foregroundStyle(ZDRColor.warning)
                            }
                            .padding(.horizontal, ZDRSpacing.sm)
                            .frame(minHeight: ZDRSpacing.minTouchTarget)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .zdrGlassChrome(
                            in: Capsule(),
                            tint: ZDRColor.warningTint,
                            interactive: true,
                            borderColor: ZDRColor.warning.opacity(0.45)
                        )
                        .zdrGlassTransition(.materialize, reduceMotion: reduceMotion)
                        .accessibilityIdentifier("canvas.minimizedApprovalPill")
                        .accessibilityLabel(Text("Approval waiting. Review."))
                        .accessibilityHint(Text("Double tap to review pending approval."))
                    }

                    Spacer(minLength: ZDRSpacing.xs)

                    if showScrollToBottomOrb {
                        Button(action: onScrollToBottom) {
                            HStack(spacing: 6) {
                                if coordinator.isGenerating {
                                    Circle()
                                        .fill(ZDRColor.positive)
                                        .frame(width: 6, height: 6)
                                        .opacity(reduceMotion ? 0.9 : (isScrollOrbPulseBright ? 1.0 : 0.35))
                                        .accessibilityHidden(true)
                                }
                                Image(systemName: "arrow.down")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(ZDRColor.inkPrimary)
                            }
                            .padding(.horizontal, coordinator.isGenerating ? 14 : 0)
                            .frame(
                                minWidth: ZDRSpacing.minTouchTarget,
                                minHeight: ZDRSpacing.minTouchTarget
                            )
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .zdrGlassChrome(in: Capsule(), interactive: true)
                        .zdrGlassTransition(.materialize, reduceMotion: reduceMotion)
                        .animation(ZDRMotion.morph(reduceMotion: reduceMotion), value: coordinator.isGenerating)
                        .onChange(of: coordinator.isGenerating, initial: true) { _, nowGenerating in
                            if nowGenerating && !reduceMotion {
                                withAnimation(ZDRMotion.breathe) {
                                    isScrollOrbPulseBright = true
                                }
                            } else {
                                withAnimation(.linear(duration: 0.01)) {
                                    isScrollOrbPulseBright = false
                                }
                            }
                        }
                        .onDisappear {
                            isScrollOrbPulseBright = false
                        }
                        .accessibilityIdentifier("canvas.scrollToBottomOrb")
                        .accessibilityLabel(
                            Text(coordinator.isGenerating ? "Scroll to live response" : "Scroll to latest message")
                        )
                    }
                }
                .padding(.horizontal, ZDRSpacing.screenMargin)
            }
            .padding(.bottom, ZDRSpacing.xs)
            .transition(.opacity)
        }
    }
}

// MARK: - Isolated Curated Empty State (Typographic Hero + Thumb-Zone Starter Cards)

struct IsolatedEmptyCanvasView: View {
    let coordinator: HarnessCoordinator
    let canvasState: RootCanvasUIState
    let isComposerFocused: FocusState<Bool>.Binding
    let onSendHaptic: () -> Void
    let onSelectionHaptic: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    internal struct StarterCardItem: Identifiable {
        let id: String
        let systemImage: String
        let title: String
        let subtitle: String
        let prompt: String
        let activatesImageCreation: Bool

        init(
            id: String,
            systemImage: String,
            title: String,
            subtitle: String,
            prompt: String,
            activatesImageCreation: Bool = false
        ) {
            self.id = id
            self.systemImage = systemImage
            self.title = title
            self.subtitle = subtitle
            self.prompt = prompt
            self.activatesImageCreation = activatesImageCreation
        }
    }

    private var starterCards: [StarterCardItem] {
        switch coordinator.activeTarget {
        case .zdrCloud:
            return [
                StarterCardItem(
                    id: "cloud-picture",
                    systemImage: "wand.and.stars",
                    title: "Create a picture",
                    subtitle: "Generate artwork with ZDR.sh",
                    prompt: "",
                    activatesImageCreation: true
                ),
                StarterCardItem(
                    id: "cloud-review",
                    systemImage: "chevron.left.forwardslash.chevron.right",
                    title: "Review Swift code",
                    subtitle: "Audit concurrency and edge cases",
                    prompt: "Review a Swift snippet for concurrency issues and edge cases."
                ),
                StarterCardItem(
                    id: "cloud-plan",
                    systemImage: "list.bullet.indent",
                    title: "Plan a migration",
                    subtitle: "Map steps and rollback safety",
                    prompt: "Draft a step-by-step migration plan with safe rollback checkpoints."
                ),
                StarterCardItem(
                    id: "cloud-debug",
                    systemImage: "wrench.and.screwdriver",
                    title: "Debug an error",
                    subtitle: "Trace root cause from logs",
                    prompt: "Help me diagnose an error and identify the root cause."
                )
            ]
        case .cloudSandbox:
            return [
                StarterCardItem(
                    id: "sandbox-tests",
                    systemImage: "terminal",
                    title: "Run test suite",
                    subtitle: "Verify tests in cloud sandbox",
                    prompt: "Run the project test suite in this sandbox and summarize any failures."
                ),
                StarterCardItem(
                    id: "sandbox-inspect",
                    systemImage: "folder",
                    title: "Inspect workspace",
                    subtitle: "Review files and manifests",
                    prompt: "Inspect the workspace layout, build manifests, and dependencies."
                ),
                StarterCardItem(
                    id: "sandbox-script",
                    systemImage: "chevron.left.forwardslash.chevron.right",
                    title: "Prototype a script",
                    subtitle: "Write and run code safely",
                    prompt: "Write a small diagnostic script and run it in this sandbox."
                ),
                StarterCardItem(
                    id: "sandbox-web",
                    systemImage: "globe",
                    title: "Research docs",
                    subtitle: "Search web and verify APIs",
                    prompt: "Search current documentation and verify the latest API usage."
                )
            ]
        case .pairedHarness, .loopback:
            return [
                StarterCardItem(
                    id: "harness-git",
                    systemImage: "terminal",
                    title: "Check git status",
                    subtitle: "Inspect branch and dirty files",
                    prompt: "Summarize git status and uncommitted changes in this workspace."
                ),
                StarterCardItem(
                    id: "harness-tests",
                    systemImage: "wrench.and.screwdriver",
                    title: "Run project tests",
                    subtitle: "Run suite and report failures",
                    prompt: "Run the test suite and summarize any failures."
                ),
                StarterCardItem(
                    id: "harness-diff",
                    systemImage: "chevron.left.forwardslash.chevron.right",
                    title: "Review local diff",
                    subtitle: "Scan edits before committing",
                    prompt: "Review my uncommitted changes for bugs or regressions."
                ),
                StarterCardItem(
                    id: "harness-map",
                    systemImage: "list.bullet.indent",
                    title: "Map this codebase",
                    subtitle: "Outline modules and entry points",
                    prompt: "Outline the architecture and main entry points in this workspace."
                )
            ]
        }
    }

    private var emptyStatusSubtitle: String {
        switch coordinator.activeTarget {
        case .zdrCloud:
            return coordinator.isCloudSignedIn
                ? "Zero data retention active"
                : "Sign in with your passkey to chat"
        case .cloudSandbox(_, let name):
            let status = coordinator.activeCloudSandbox?.displayStatus ?? "Running"
            return "\(name) · \(status)"
        case .pairedHarness, .loopback:
            if let cwd = coordinator.activeWorkspaceCwd, !cwd.isEmpty {
                let compact = ZDRAgentControlBar.compactWorkspacePath(cwd)
                if let branch = coordinator.activeGitBranch, !branch.isEmpty {
                    return "\(compact) · \(branch)"
                }
                return compact
            }
            return coordinator.targetSubtitle
        }
    }

    private var emptyStatusSymbol: String {
        switch coordinator.activeTarget {
        case .zdrCloud:
            return "lock.shield.fill"
        case .cloudSandbox:
            return "cube.fill"
        case .pairedHarness, .loopback:
            return coordinator.isHarnessOffline ? "wifi.slash" : "lock.shield.fill"
        }
    }

    private var emptyStatusColor: Color {
        switch coordinator.activeTarget {
        case .zdrCloud:
            return coordinator.isCloudSignedIn ? ZDRColor.positive : ZDRColor.inkTertiary
        case .cloudSandbox:
            return RootAgentView.cloudSandboxState(for: coordinator.activeCloudSandbox).badgeTint
        case .pairedHarness, .loopback:
            return coordinator.isHarnessOffline ? ZDRColor.warning : ZDRColor.positive
        }
    }

    internal func handleOpenSignIn() {
        onSelectionHaptic()
        isComposerFocused.wrappedValue = false
        canvasState.showDeviceLogin = true
    }

    internal func handlePairLocalComputer() {
        onSelectionHaptic()
        isComposerFocused.wrappedValue = false
        coordinator.beginPairingSheet()
    }

    internal func handleDismissEmptyFocus() {
        isComposerFocused.wrappedValue = false
    }

    internal func handleSelectStarterCard(_ card: StarterCardItem) {
        if card.activatesImageCreation {
            onSelectionHaptic()
            withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                coordinator.isImageCreationMode = true
            }
            isComposerFocused.wrappedValue = true
        } else {
            onSendHaptic()
            isComposerFocused.wrappedValue = false
            Task { await coordinator.sendPrompt(card.prompt) }
        }
    }

    var body: some View {
        let isSignedOutOnCloud = !coordinator.activeTarget.isHarness && !coordinator.isCloudSignedIn
        let showStarterDock = !isSignedOutOnCloud && !canvasState.hasComposerDraft
        let isAccessibility = dynamicTypeSize.isAccessibilitySize

        GeometryReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: ZDRSpacing.lg) {
                    if !isAccessibility {
                        Spacer(minLength: ZDRSpacing.lg)
                    }

                    VStack(spacing: ZDRSpacing.xs) {
                        ZDRWordmark(size: .large)
                            .accessibilityIdentifier("canvas.wordmark")
                            .zdrLaunchReveal(
                                appeared: canvasState.hasLaunched,
                                delay: 0.0,
                                offsetY: 6,
                                blurRadius: 4,
                                scale: 0.96
                            )

                        HStack(spacing: 6) {
                            Image(systemName: emptyStatusSymbol)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(emptyStatusColor)
                                .accessibilityHidden(true)

                            Text(emptyStatusSubtitle)
                                .font(ZDRTypography.metadata)
                                .foregroundStyle(ZDRColor.inkSecondary)
                                .lineLimit(isAccessibility ? 2 : 1)
                                .truncationMode(.middle)
                                .multilineTextAlignment(.center)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("canvas.statusSubtitle")
                        .zdrLaunchReveal(
                            appeared: canvasState.hasLaunched,
                            delay: 0.06,
                            offsetY: 6,
                            blurRadius: 0,
                            scale: 0.99
                        )

                        if isSignedOutOnCloud {
                            VStack(spacing: ZDRSpacing.xs) {
                                Button(action: handleOpenSignIn) {
                                    Text("Sign in with ZDR.sh")
                                        .font(ZDRTypography.control)
                                        .padding(.horizontal, ZDRSpacing.lg)
                                        .frame(minHeight: ZDRSpacing.minTouchTarget)
                                }
                                .zdrPrimaryGlassButton()
                                .accessibilityIdentifier("canvas.signInButton")

                                Text("Passkey first. Password, Google or GitHub also work.")
                                    .font(ZDRTypography.metadata)
                                    .foregroundStyle(ZDRColor.inkSecondary)
                                    .multilineTextAlignment(.center)
                                    .accessibilityIdentifier("canvas.signInHint")

                                Button(action: handlePairLocalComputer) {
                                    HStack(spacing: 6) {
                                        Image(systemName: "qrcode.viewfinder")
                                            .font(.footnote.weight(.medium))
                                        Text("Pair a local computer")
                                            .font(ZDRTypography.metadata.weight(.medium))
                                    }
                                    .foregroundStyle(ZDRColor.inkSecondary)
                                    .padding(.horizontal, ZDRSpacing.md)
                                    .frame(minHeight: ZDRSpacing.minTouchTarget)
                                    .contentShape(Capsule())
                                }
                                .buttonStyle(ZDRPressScaleButtonStyle())
                                .accessibilityIdentifier("canvas.pairLocalButton")
                            }
                            .padding(.top, ZDRSpacing.sm)
                            .zdrLaunchReveal(
                                appeared: canvasState.hasLaunched,
                                delay: 0.12,
                                offsetY: 10,
                                blurRadius: 0,
                                scale: 0.985
                            )
                        }
                    }
                    .padding(.horizontal, ZDRSpacing.screenMargin)
                    .padding(.top, isAccessibility ? ZDRSpacing.md : 0)

                    if showStarterDock {
                        if !isAccessibility {
                            Spacer(minLength: ZDRSpacing.lg)
                        }

                        starterCardsGrid
                            .padding(.horizontal, ZDRSpacing.screenMargin)
                            .padding(.bottom, ZDRSpacing.sm)
                            .transition(.opacity)
                    } else if !isAccessibility {
                        Spacer(minLength: ZDRSpacing.xl)
                    }
                }
                .frame(maxWidth: ZDRSpacing.proseMaxWidth)
                .frame(
                    maxWidth: .infinity,
                    minHeight: proxy.size.height,
                    alignment: isAccessibility ? .top : .bottom
                )
                .contentShape(Rectangle())
                .onTapGesture(perform: handleDismissEmptyFocus)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .animation(ZDRMotion.snappy(reduceMotion: reduceMotion), value: showStarterDock)
        }
    }

    private var starterCardsGrid: some View {
        let cardShape = RoundedRectangle(cornerRadius: ZDRRadius.card, style: .continuous)
        let columns: [GridItem] = dynamicTypeSize.isAccessibilitySize
            ? [GridItem(.flexible(), spacing: ZDRSpacing.xs)]
            : [
                GridItem(.flexible(), spacing: ZDRSpacing.xs),
                GridItem(.flexible(), spacing: ZDRSpacing.xs)
            ]

        return LazyVGrid(columns: columns, alignment: .leading, spacing: ZDRSpacing.xs) {
            ForEach(Array(starterCards.enumerated()), id: \.element.id) { index, card in
                Button { handleSelectStarterCard(card) } label: {
                    VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                        Image(systemName: card.systemImage)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(card.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(ZDRColor.inkPrimary)
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)

                            Text(card.subtitle)
                                .font(.caption)
                                .foregroundStyle(ZDRColor.inkSecondary)
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, minHeight: 104, maxHeight: .infinity, alignment: .topLeading)
                    .background(ZDRColor.surface, in: cardShape)
                    .zdrHairlineBorder(in: cardShape)
                    .contentShape(cardShape)
                }
                .buttonStyle(ZDRPressScaleButtonStyle())
                .accessibilityIdentifier("canvas.starter.\(card.id)")
                .zdrLaunchReveal(
                    appeared: canvasState.hasLaunched,
                    delay: 0.12 + Double(index) * 0.04,
                    offsetY: 10,
                    blurRadius: 0,
                    scale: 0.97
                )
            }
        }
    }
}

// MARK: - Smooth Native Stream Scroll Geometry & Auto-Follow State Machine

struct StreamScrollMetrics: Equatable, Sendable {
    static let zero = StreamScrollMetrics(
        contentHeight: 0,
        contentOffsetY: 0,
        containerHeight: 0,
        topInset: 0,
        bottomInset: 0
    )

    let contentHeight: CGFloat
    let distanceFromBottom: CGFloat
    let visibleViewportHeight: CGFloat
    let isScrollable: Bool

    nonisolated init(
        contentHeight: CGFloat,
        contentOffsetY: CGFloat,
        containerHeight: CGFloat,
        topInset: CGFloat,
        bottomInset: CGFloat
    ) {
        let visibleViewportHeight = max(0, containerHeight - topInset - bottomInset)
        let scrollable = contentHeight > visibleViewportHeight + 1.0
        let maxOffsetY = max(-topInset, contentHeight + bottomInset - containerHeight)
        let rawDistance = max(0, maxOffsetY - contentOffsetY)
        self.contentHeight = (contentHeight * 2).rounded() / 2
        self.distanceFromBottom = (rawDistance * 2).rounded() / 2
        self.visibleViewportHeight = (visibleViewportHeight * 2).rounded() / 2
        self.isScrollable = scrollable
    }

    init(geometry: ScrollGeometry) {
        self.init(
            contentHeight: geometry.contentSize.height,
            contentOffsetY: geometry.contentOffset.y,
            containerHeight: geometry.containerSize.height,
            topInset: geometry.contentInsets.top,
            bottomInset: geometry.contentInsets.bottom
        )
    }
}

struct StreamAutoFollowState: Equatable, Sendable {
    var isAutoFollowing: Bool
    var showScrollToBottomOrb: Bool
    var isUserScrolling = false
    var isAnimatingScroll = false
    var lastContentHeight: CGFloat = 0
    var lastVisibleViewportHeight: CGFloat = 0

    static let detachDistanceThreshold: CGFloat = 96
    static let reattachDistanceThreshold: CGFloat = 48
    static let followLagThreshold: CGFloat = 6

    nonisolated init(isAutoFollowing: Bool = true) {
        self.isAutoFollowing = isAutoFollowing
        self.showScrollToBottomOrb = !isAutoFollowing
    }

    mutating func handleScrollPhaseChange(
        to newPhase: ScrollPhase,
        distanceFromBottom: CGFloat,
        isScrollable: Bool
    ) {
        switch newPhase {
        case .tracking:
            isUserScrolling = true
            isAnimatingScroll = false
        case .interacting, .decelerating:
            isUserScrolling = true
            isAnimatingScroll = false
            updateAttachmentForUserScroll(
                distanceFromBottom: distanceFromBottom,
                isScrollable: isScrollable
            )
        case .animating:
            isUserScrolling = false
            isAnimatingScroll = true
        case .idle:
            let wasUserScrolling = isUserScrolling
            isUserScrolling = false
            isAnimatingScroll = false
            if wasUserScrolling {
                updateAttachmentForUserScroll(
                    distanceFromBottom: distanceFromBottom,
                    isScrollable: isScrollable
                )
            }
        }
    }

    /// Returns `true` ONLY when auto-following is engaged, the user is not touching/scrolling,
    /// and the visible viewport lags behind bottom by more than `followLagThreshold`.
    @discardableResult
    nonisolated mutating func handleGeometryChange(
        metrics: StreamScrollMetrics,
        isStreaming: Bool
    ) -> Bool {
        let previousHeight = lastContentHeight
        let contentGrew = previousHeight > 0 && metrics.contentHeight > previousHeight + 0.5
        let contentShrank = previousHeight > 0 && metrics.contentHeight + 0.5 < previousHeight
        lastContentHeight = metrics.contentHeight

        let previousViewportHeight = lastVisibleViewportHeight
        let viewportShrank = previousViewportHeight > 0 && metrics.visibleViewportHeight + 0.5 < previousViewportHeight
        lastVisibleViewportHeight = metrics.visibleViewportHeight

        if isUserScrolling {
            updateAttachmentForUserScroll(
                distanceFromBottom: metrics.distanceFromBottom,
                isScrollable: metrics.isScrollable
            )
            return false
        }

        if !metrics.isScrollable {
            if isAutoFollowing || contentShrank {
                isAutoFollowing = true
                showScrollToBottomOrb = false
            }
            return false
        }

        if !isAutoFollowing {
            showScrollToBottomOrb = metrics.distanceFromBottom > Self.reattachDistanceThreshold
            return false
        }

        // Auto-following is active and user has NOT dragged upward:
        // never flash the Scroll-to-Bottom orb during rapid token streaming growth.
        showScrollToBottomOrb = false

        guard metrics.distanceFromBottom > Self.followLagThreshold else {
            return false
        }
        return contentGrew || viewportShrank || (!isAnimatingScroll && isStreaming)
    }

    nonisolated mutating func pinToBottom() {
        isAutoFollowing = true
        showScrollToBottomOrb = false
        isUserScrolling = false
        isAnimatingScroll = false
    }

    nonisolated mutating func resetForSessionSwitch() {
        pinToBottom()
        lastContentHeight = 0
        lastVisibleViewportHeight = 0
    }

    private nonisolated mutating func updateAttachmentForUserScroll(
        distanceFromBottom: CGFloat,
        isScrollable: Bool
    ) {
        guard isScrollable else {
            isAutoFollowing = true
            showScrollToBottomOrb = false
            return
        }
        if isAutoFollowing {
            if distanceFromBottom > Self.detachDistanceThreshold {
                isAutoFollowing = false
                showScrollToBottomOrb = true
            }
        } else if distanceFromBottom <= Self.reattachDistanceThreshold {
            isAutoFollowing = true
            showScrollToBottomOrb = false
        } else {
            showScrollToBottomOrb = true
        }
    }
}

// MARK: - Streaming Milestone Haptics (First Token + Completion)

struct StreamHapticMilestoneTracker: Equatable, Sendable {
    var activeStreamMessageID: String?

    enum Event: Equatable, Sendable {
        case none
        case firstToken
        case completed
    }

    nonisolated mutating func evaluate(
        lastMessage: ChatMessage?,
        isGenerating: Bool
    ) -> Event {
        if let msg = lastMessage,
           msg.role == .assistant,
           msg.isStreaming,
           !msg.text.isEmpty {
            if activeStreamMessageID != msg.id {
                activeStreamMessageID = msg.id
                return .firstToken
            }
            return .none
        }
        if !isGenerating, activeStreamMessageID != nil {
            activeStreamMessageID = nil
            return .completed
        }
        return .none
    }

    nonisolated mutating func reset() {
        activeStreamMessageID = nil
    }
}

// MARK: - Observable Canvas UI State & Slide-Over Sidebar Drag State

@MainActor
@Observable
final class RootCanvasUIState {
    var sidebarDrag = RootSidebarGestureState()
    var showDeviceLogin = false
    var showSessionChanges = false
    var isDraftingPlanFeedback = false
    var expandedDiff: ExpandedDiffPayload?
    var lightboxImage: LightboxImagePayload?
    var pendingExternalURL: ValidatedExternalURL?
    var copiedMessageID: String?
    var hasMessages: Bool
    var hasComposerDraft: Bool
    var hasSessionChanges: Bool
    var hasLaunched: Bool
    var scrollToBottomToken: UInt64 = 0
    var findState = ZDRConversationFindState()
    var pendingFindOpenToken: UInt64 = 0
    var pendingFindQuery: String = ""
    var pendingFileImporterToken: UInt64 = 0
    var attachmentNotice: String?
    var deviceActionStates: [String: ZDRDeviceActionCardState] = [:]
    var pendingDeviceLoginAfterSheetDismiss = false
    var pendingNextActiveSheet: ActiveCoordinatorSheet?
    private let deviceActionExecutor: any ZDRDeviceActionPerforming
    private let onDeviceActionFailed: (@MainActor (ZDRDeviceActionKind, String) -> Void)?
    private var copyFeedbackResetTask: Task<Void, Never>?

    init(
        expandedDiff: ExpandedDiffPayload? = nil,
        lightboxImage: LightboxImagePayload? = nil,
        pendingExternalURL: ValidatedExternalURL? = nil,
        hasMessages: Bool = false,
        hasComposerDraft: Bool = false,
        hasSessionChanges: Bool = false,
        hasLaunched: Bool = true,
        deviceActionExecutor: any ZDRDeviceActionPerforming = EventKitDeviceActionExecutor.shared,
        onDeviceActionFailed: (@MainActor (ZDRDeviceActionKind, String) -> Void)? = nil
    ) {
        self.expandedDiff = expandedDiff
        self.lightboxImage = lightboxImage
        self.pendingExternalURL = pendingExternalURL
        self.hasMessages = hasMessages
        self.hasComposerDraft = hasComposerDraft
        self.hasSessionChanges = hasSessionChanges
        self.hasLaunched = hasLaunched
        self.deviceActionExecutor = deviceActionExecutor
        self.onDeviceActionFailed = onDeviceActionFailed
    }

    func markLaunched() {
        if !hasLaunched {
            hasLaunched = true
        }
    }

    func updateHasMessages(_ value: Bool) {
        if hasMessages != value {
            hasMessages = value
        }
    }

    func updateHasComposerDraft(_ value: Bool) {
        if hasComposerDraft != value {
            hasComposerDraft = value
        }
    }

    func updateHasSessionChanges(_ value: Bool) {
        if hasSessionChanges != value {
            hasSessionChanges = value
        }
    }

    func requestScrollToBottom() {
        scrollToBottomToken &+= 1
    }

    func requestFindInConversation(initialQuery: String = "") {
        pendingFindQuery = initialQuery
        pendingFindOpenToken &+= 1
    }

    func requestOpenFileImporter() {
        pendingFileImporterToken &+= 1
    }

    nonisolated static func deviceActionStateKey(messageID: String, proposalID: String) -> String {
        "\(messageID)::\(proposalID)"
    }

    func deviceActionState(messageID: String, proposalID: String) -> ZDRDeviceActionCardState {
        deviceActionStates[Self.deviceActionStateKey(messageID: messageID, proposalID: proposalID)] ?? .idle
    }

    func performDeviceAction(_ proposal: ZDRDeviceActionProposal, messageID: String) {
        if proposal.kind == .attachFile {
            requestOpenFileImporter()
            return
        }
        let key = Self.deviceActionStateKey(messageID: messageID, proposalID: proposal.id)
        let existing = deviceActionStates[key] ?? .idle
        if case .working = existing { return }
        if case .completed = existing { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.executeDeviceAction(proposal, messageID: messageID)
        }
    }

    func executeDeviceAction(_ proposal: ZDRDeviceActionProposal, messageID: String) async {
        if proposal.kind == .attachFile {
            requestOpenFileImporter()
            return
        }
        let key = Self.deviceActionStateKey(messageID: messageID, proposalID: proposal.id)
        let existing = deviceActionStates[key] ?? .idle
        if case .working = existing { return }
        if case .completed = existing { return }
        deviceActionStates[key] = .working
        let outcome = await deviceActionExecutor.execute(proposal)
        deviceActionStates[key] = outcome
        if case let .failed(message, canOpenSettings) = outcome, !canOpenSettings {
            onDeviceActionFailed?(proposal.kind, message)
        }
    }

    func queueDeviceLoginAfterSheetDismiss(on coordinator: HarnessCoordinator) {
        if Self.modalSheet(from: coordinator.activeSheet) != nil {
            pendingNextActiveSheet = nil
            pendingDeviceLoginAfterSheetDismiss = true
            coordinator.activeSheet = nil
        } else {
            showDeviceLogin = true
        }
    }

    func queueActiveSheetTransition(
        to nextSheet: ActiveCoordinatorSheet,
        on coordinator: HarnessCoordinator
    ) {
        switch nextSheet {
        case .pairing:
            coordinator.pairingState = .scanning
        case .createCloudSandbox, .cloudSandboxDetail:
            coordinator.cloudSandboxOperationError = nil
        default:
            break
        }
        if Self.modalSheet(from: coordinator.activeSheet) != nil {
            pendingDeviceLoginAfterSheetDismiss = false
            pendingNextActiveSheet = nextSheet
            coordinator.activeSheet = nil
        } else {
            coordinator.activeSheet = nextSheet
        }
    }

    func flushPendingSheetTransitionAfterDismiss(on coordinator: HarnessCoordinator) {
        if pendingDeviceLoginAfterSheetDismiss {
            pendingDeviceLoginAfterSheetDismiss = false
            showDeviceLogin = true
        } else if let nextSheet = pendingNextActiveSheet {
            pendingNextActiveSheet = nil
            coordinator.activeSheet = nextSheet
        }
    }

    static func modalSheet(from activeSheet: ActiveCoordinatorSheet?) -> ActiveCoordinatorSheet? {
        guard let sheet = activeSheet else { return nil }
        switch sheet {
        case .sessionDrawer:
            return nil
        case .harnessSwitcher,
             .approval,
             .pairing,
             .settings,
             .cloudSandboxDetail,
             .createCloudSandbox,
             .accountHub:
            return sheet
        }
    }

    static func applyModalSheet(_ newValue: ActiveCoordinatorSheet?, to coordinator: HarnessCoordinator) {
        if newValue == nil {
            if coordinator.activeSheet != .sessionDrawer {
                coordinator.activeSheet = nil
            }
        } else {
            coordinator.activeSheet = newValue
        }
    }

    func openSidebar(on coordinator: HarnessCoordinator) {
        sidebarDrag.reset()
        coordinator.activeSheet = .sessionDrawer
    }

    func closeSidebar(on coordinator: HarnessCoordinator, after action: () -> Void = {}) {
        sidebarDrag.reset()
        action()
        if coordinator.activeSheet == .sessionDrawer {
            coordinator.activeSheet = nil
        }
    }

    func openSettingsFromSidebar(on coordinator: HarnessCoordinator) {
        sidebarDrag.reset()
        coordinator.activeSheet = .settings
    }

    @discardableResult
    func finishEdgeOpenDrag(
        on coordinator: HarnessCoordinator,
        translationX: CGFloat,
        predictedX: CGFloat,
        width: CGFloat
    ) -> Bool {
        if sidebarDrag.endEdgeOpenDrag(translationX: translationX, predictedX: predictedX, width: width) {
            openSidebar(on: coordinator)
            return true
        }
        sidebarDrag.reset()
        return false
    }

    @discardableResult
    func finishCloseDrag(
        on coordinator: HarnessCoordinator,
        translationX: CGFloat,
        predictedX: CGFloat,
        width: CGFloat
    ) -> Bool {
        if sidebarDrag.endCloseDrag(translationX: translationX, predictedX: predictedX, width: width) {
            closeSidebar(on: coordinator)
            return true
        }
        sidebarDrag.reset()
        return false
    }

    func expandDiff(_ diff: FileDiffRecord) {
        expandedDiff = ExpandedDiffPayload(
            filePath: diff.path,
            unifiedDiff: diff.unifiedDiff,
            addedLines: diff.addedLines,
            removedLines: diff.removedLines
        )
    }

    @discardableResult
    func presentAttachedPhoto(at index: Int, in photos: [AttachedPhotoItem]) -> Bool {
        guard index >= 0, index < photos.count else { return false }
        lightboxImage = LightboxImagePayload.forAttachedPhoto(photos[index])
        return true
    }

    @discardableResult
    func presentGeneratedImage(_ item: GeneratedImageItem, messageID: String) -> Bool {
        guard let payload = LightboxImagePayload.forGeneratedImage(item, messageID: messageID) else {
            return false
        }
        lightboxImage = payload
        return true
    }

    func presentExternalURL(_ url: URL) {
        if let validated = SafeURLValidator.validateExternalLink(url.absoluteString) {
            pendingExternalURL = validated
        }
    }

    func copyMessageText(_ message: ChatMessage, resetDelay: Duration = .seconds(1.5)) {
        let parsed = ZDRDeviceActionParser.extract(from: message.text, isStreaming: false)
        let copyText = parsed.cleanedMarkdown.isEmpty ? message.text : parsed.cleanedMarkdown
        SafePasteboard.copySensitive(copyText)
        copiedMessageID = message.id
        copyFeedbackResetTask?.cancel()
        copyFeedbackResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: resetDelay)
            guard !Task.isCancelled, let self else { return }
            if self.copiedMessageID == message.id {
                self.copiedMessageID = nil
            }
        }
    }

    func cancelCopyReset() {
        copyFeedbackResetTask?.cancel()
        copyFeedbackResetTask = nil
    }

    func resetTransientOverlays() {
        cancelCopyReset()
        copiedMessageID = nil
        showSessionChanges = false
        isDraftingPlanFeedback = false
        expandedDiff = nil
        lightboxImage = nil
        pendingExternalURL = nil
        pendingFindQuery = ""
        attachmentNotice = nil
        deviceActionStates.removeAll()
        findState.closeAndWipe()
    }
}

struct RootSidebarGestureState: Equatable, Sendable {
    var dragTranslation: CGFloat = 0
    var isDragging = false

    func progress(for width: CGFloat, isOpen: Bool) -> CGFloat {
        RootAgentView.sidebarProgress(for: width, isOpen: isOpen, dragTranslation: dragTranslation)
    }

    mutating func reset() {
        dragTranslation = 0
        isDragging = false
    }

    /// Returns `true` when an edge drag begins for the first time (so the view can dismiss keyboard focus).
    mutating func updateEdgeOpenDrag(
        isSidebarOpen: Bool,
        hasActiveSheet: Bool,
        startX: CGFloat,
        translation: CGSize,
        width: CGFloat
    ) -> Bool {
        guard !isSidebarOpen,
              !hasActiveSheet,
              RootAgentView.isLeadingEdgeOpenDrag(startX: startX, translation: translation) else {
            return false
        }
        let startedNow = !isDragging
        isDragging = true
        dragTranslation = min(width, translation.width)
        return startedNow
    }

    mutating func endEdgeOpenDrag(translationX: CGFloat, predictedX: CGFloat, width: CGFloat) -> Bool {
        guard isDragging else { return false }
        return RootAgentView.shouldOpenSidebar(translationX: translationX, predictedX: predictedX, width: width)
    }

    mutating func updateCloseDrag(isSidebarOpen: Bool, translationX: CGFloat, width: CGFloat) {
        guard isSidebarOpen else { return }
        isDragging = true
        dragTranslation = max(-width, translationX)
    }

    mutating func endCloseDrag(translationX: CGFloat, predictedX: CGFloat, width: CGFloat) -> Bool {
        guard isDragging else { return false }
        return RootAgentView.shouldCloseSidebar(translationX: translationX, predictedX: predictedX, width: width)
    }
}

// MARK: - Full-Screen Unified Diff Viewer Sheet

struct ExpandedDiffPayload: Identifiable {
    let id = UUID()
    let filePath: String
    let unifiedDiff: String
    let addedLines: Int
    let removedLines: Int
}

struct FullScreenDiffSheet: View {
    let payload: ExpandedDiffPayload
    @Environment(\.dismiss) private var dismiss

    internal func handleClose() {
        dismiss()
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                UnifiedDiffWell(
                    filePath: payload.filePath,
                    unifiedDiff: payload.unifiedDiff,
                    addedLines: payload.addedLines,
                    removedLines: payload.removedLines,
                    maxHeight: nil,
                    onCopy: SafePasteboard.copySensitiveDefault
                )
                .padding(ZDRSpacing.screenMargin)
            }
            .background(ZDRColor.canvas)
            .zdrSoftScrollEdge()
            .navigationTitle(payload.filePath)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: handleClose) {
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
