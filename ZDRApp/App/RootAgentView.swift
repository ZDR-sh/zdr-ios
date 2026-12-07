import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

/// Screen 1: Main Agent Canvas.
/// Strict 2-layer Liquid Glass separation: floating top bar and bottom composer use
/// Liquid Glass; the conversation stream, prose, user bubbles, tools, diffs, and starter
/// cards stay completely opaque on `ZDRColor.canvas` for razor-sharp legibility.
/// Hosts the interactive full-height Slide-Over Sessions Sidebar from the leading edge.
struct RootAgentView: View {
    @Bindable var coordinator: HarnessCoordinator

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled
    @Environment(\.openURL) private var openURL

    @Namespace private var composerNamespace
    @FocusState private var isComposerFocused: Bool

    @State private var isNearBottom = true
    @State private var isImportingFile = false
    @State private var isPickingPhotos = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showDeviceLogin = false
    @State private var lastAutoScrollAt = Date.distantPast
    @State private var expandedDiff: ExpandedDiffPayload?
    @State private var lightboxImage: LightboxImagePayload?
    @State private var pendingExternalURL: ValidatedExternalURL?
    @State private var copiedMessageID: String?
    @State private var copyFeedbackResetTask: Task<Void, Never>?
    @State private var baselineMessageIDs: Set<String> = []
    @State private var isScrollOrbPulseBright = false

    // Interactive slide-over sidebar state
    @State private var sidebarDragTranslation: CGFloat = 0
    @State private var isDraggingSidebar = false

    @State private var sendHapticTick = 0
    @State private var stopHapticTick = 0
    @State private var selectionHapticTick = 0
    @State private var sidebarDetentHapticTick = 0

    private var isSidebarOpen: Bool {
        coordinator.activeSheet == .sessionDrawer
    }

    /// Routes all non-sidebar sheets through native `.sheet(item:)` while letting
    /// `.sessionDrawer` drive the integrated interactive Slide-Over Sidebar.
    private var modalSheetBinding: Binding<ActiveCoordinatorSheet?> {
        Binding(
            get: {
                guard let sheet = coordinator.activeSheet, sheet != .sessionDrawer else {
                    return nil
                }
                return sheet
            },
            set: { newValue in
                if newValue == nil {
                    if coordinator.activeSheet != .sessionDrawer {
                        coordinator.activeSheet = nil
                    }
                } else {
                    coordinator.activeSheet = newValue
                }
            }
        )
    }

    private func sidebarProgress(for width: CGFloat) -> CGFloat {
        guard width > 0 else { return isSidebarOpen ? 1 : 0 }
        if isSidebarOpen {
            return max(0, min(1, 1 + sidebarDragTranslation / width))
        } else {
            return max(0, min(1, sidebarDragTranslation / width))
        }
    }

    private func openSidebar() {
        isComposerFocused = false
        sidebarDetentHapticTick += 1
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            sidebarDragTranslation = 0
            isDraggingSidebar = false
            coordinator.activeSheet = .sessionDrawer
        }
    }

    private func closeSidebar() {
        sidebarDetentHapticTick += 1
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            sidebarDragTranslation = 0
            isDraggingSidebar = false
            if coordinator.activeSheet == .sessionDrawer {
                coordinator.activeSheet = nil
            }
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let sidebarWidth = min(geometry.size.width * 0.85, 348)
            let progress = sidebarProgress(for: sidebarWidth)

            ZStack(alignment: .leading) {
                mainCanvasContent
                    .offset(x: reduceMotion ? 0 : progress * min(sidebarWidth * 0.22, 68))
                    .allowsHitTesting(!isSidebarOpen)
                    .accessibilityHidden(isSidebarOpen)
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 14, coordinateSpace: .global)
                            .onChanged { value in
                                guard !isSidebarOpen,
                                      coordinator.activeSheet == nil,
                                      value.startLocation.x <= 24,
                                      value.translation.width > 0,
                                      abs(value.translation.width) > abs(value.translation.height) * 1.4 else {
                                    return
                                }
                                if !isDraggingSidebar {
                                    isDraggingSidebar = true
                                    isComposerFocused = false
                                }
                                sidebarDragTranslation = min(sidebarWidth, value.translation.width)
                            }
                            .onEnded { value in
                                guard isDraggingSidebar else { return }
                                let shouldOpen = value.translation.width > sidebarWidth * 0.28
                                    || value.predictedEndTranslation.width > sidebarWidth * 0.45
                                if shouldOpen {
                                    openSidebar()
                                } else {
                                    withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                                        sidebarDragTranslation = 0
                                        isDraggingSidebar = false
                                    }
                                }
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
                        onClose: { closeSidebar() },
                        onSelectSession: { session in
                            sidebarDetentHapticTick += 1
                            withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                                sidebarDragTranslation = 0
                                isDraggingSidebar = false
                                coordinator.openSession(session)
                                if coordinator.activeSheet == .sessionDrawer {
                                    coordinator.activeSheet = nil
                                }
                            }
                        },
                        onNewSession: {
                            sidebarDetentHapticTick += 1
                            withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                                sidebarDragTranslation = 0
                                isDraggingSidebar = false
                                coordinator.startNewSession()
                                if coordinator.activeSheet == .sessionDrawer {
                                    coordinator.activeSheet = nil
                                }
                            }
                        },
                        onOpenSettings: {
                            withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                                sidebarDragTranslation = 0
                                isDraggingSidebar = false
                                coordinator.activeSheet = .settings
                            }
                        },
                        onOpenSignIn: {
                            closeSidebar()
                            showDeviceLogin = true
                        },
                        onCloseDragChanged: { translationX in
                            guard isSidebarOpen else { return }
                            isDraggingSidebar = true
                            sidebarDragTranslation = max(-sidebarWidth, translationX)
                        },
                        onCloseDragEnded: { translationX, predictedX in
                            guard isDraggingSidebar else { return }
                            let shouldClose = translationX < -sidebarWidth * 0.28
                                || predictedX < -sidebarWidth * 0.45
                            if shouldClose {
                                closeSidebar()
                            } else {
                                withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                                    sidebarDragTranslation = 0
                                    isDraggingSidebar = false
                                }
                            }
                        }
                    )
                    .frame(width: sidebarWidth)
                    .offset(x: -sidebarWidth * (1 - progress))
                    .shadow(color: Color.black.opacity(0.22 * Double(progress)), radius: 20, x: 4, y: 0)
                }
            }
            .animation(
                isDraggingSidebar ? nil : ZDRMotion.snappy(reduceMotion: reduceMotion),
                value: isSidebarOpen
            )
        }
        .sheet(item: modalSheetBinding) { sheet in
            switch sheet {
            case .harnessSwitcher:
                TargetsSheetView(coordinator: coordinator)
            case .approval:
                ApprovalSheetView(coordinator: coordinator)
            case .pairing:
                PairingSheetView(coordinator: coordinator)
            case .sessionDrawer:
                EmptyView()
            case .settings:
                SettingsSheetView(coordinator: coordinator)
            }
        }
        .background {
            Color.clear
                .sheet(item: $expandedDiff) { payload in
                    FullScreenDiffSheet(payload: payload)
                }
        }
        .background {
            Color.clear
                .sheet(isPresented: $showDeviceLogin) {
                    DeviceLoginSheetView(coordinator: coordinator)
                }
        }
        .fullScreenCover(item: $lightboxImage) { payload in
            ImageLightboxView(
                payload: payload,
                onRegenerate: (payload.messageID != nil && payload.imageItemID != nil) ? {
                    guard let messageID = payload.messageID, let imageID = payload.imageItemID else { return }
                    sendHapticTick += 1
                    isNearBottom = true
                    Task { await coordinator.regenerateImage(messageID: messageID, imageID: imageID) }
                } : nil
            )
        }
        .onAppear {
            baselineMessageIDs = Set(coordinator.messages.map(\.id))
        }
        .onChange(of: coordinator.activeSessionID) { _, _ in
            isNearBottom = true
            lastAutoScrollAt = .distantPast
            copiedMessageID = nil
            isComposerFocused = false
            baselineMessageIDs = Set(coordinator.messages.map(\.id))
        }
        .alert(
            "Open external link?",
            isPresented: Binding(
                get: { pendingExternalURL != nil },
                set: { if !$0 { pendingExternalURL = nil } }
            ),
            presenting: pendingExternalURL
        ) { validated in
            Button("Open in Safari") {
                openURL(validated.url)
                pendingExternalURL = nil
            }
            Button("Cancel", role: .cancel) {
                pendingExternalURL = nil
            }
        } message: { validated in
            if validated.isPunycodeHost {
                Text("Destination host: \(validated.displayHost). This address contains internationalized characters. Confirm you trust this domain before opening.")
            } else {
                Text("Destination host: \(validated.displayHost)")
            }
        }
        .sensoryFeedback(trigger: sendHapticTick) {
            hapticsEnabled ? .impact(weight: .light, intensity: 0.65) : nil
        }
        .sensoryFeedback(trigger: stopHapticTick) {
            hapticsEnabled ? .impact(weight: .medium, intensity: 0.8) : nil
        }
        .sensoryFeedback(trigger: selectionHapticTick) {
            hapticsEnabled ? .selection : nil
        }
        .sensoryFeedback(trigger: sidebarDetentHapticTick) {
            hapticsEnabled ? .impact(weight: .light, intensity: 0.55) : nil
        }
        .onDisappear {
            copyFeedbackResetTask?.cancel()
        }
    }

    private func sidebarCloseDragGesture(sidebarWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 16, coordinateSpace: .global)
            .onChanged { value in
                guard isSidebarOpen,
                      value.translation.width < 0,
                      abs(value.translation.width) > abs(value.translation.height) * 1.35 else {
                    return
                }
                isDraggingSidebar = true
                sidebarDragTranslation = max(-sidebarWidth, value.translation.width)
            }
            .onEnded { value in
                guard isDraggingSidebar else { return }
                let shouldClose = value.translation.width < -sidebarWidth * 0.28
                    || value.predictedEndTranslation.width < -sidebarWidth * 0.45
                if shouldClose {
                    closeSidebar()
                } else {
                    withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                        sidebarDragTranslation = 0
                        isDraggingSidebar = false
                    }
                }
            }
    }

    private var mainCanvasContent: some View {
        ScrollViewReader { scrollProxy in
            ZStack {
                ZDRColor.canvas
                    .ignoresSafeArea()
                    .onTapGesture {
                        isComposerFocused = false
                    }

                if coordinator.messages.isEmpty {
                    emptyCanvasView
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    conversationScrollView(proxy: scrollProxy)
                        .id(coordinator.activeSessionID)
                }
            }
            .safeAreaBar(edge: .top, spacing: 0) {
                topFloatingBar
            }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                bottomFloatingChrome(proxy: scrollProxy)
            }
        }
    }

    // MARK: - Layer 2: Floating Glass Top Bar

    private var topFloatingBar: some View {
        GlassEffectContainer(spacing: ZDRSpacing.sm) {
            HStack(spacing: ZDRSpacing.xs) {
                Button {
                    openSidebar()
                } label: {
                    Image(systemName: "line.3.horizontal")
                        .font(.body.weight(.medium))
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
                    coordinator.startNewSession()
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.body.weight(.medium))
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .zdrGlassChrome(in: Circle(), interactive: true)
                .opacity(canStartNewSession ? 1.0 : 0.42)
                .disabled(!canStartNewSession)
                .accessibilityIdentifier("topBar.newChatButton")
                .accessibilityLabel(Text("New conversation"))
            }
            .padding(.horizontal, ZDRSpacing.screenMargin)
            .padding(.vertical, ZDRSpacing.xs)
        }
    }

    private var canStartNewSession: Bool {
        !coordinator.messages.isEmpty || coordinator.isGenerating || !coordinator.composerDraft.isEmpty
    }

    private var topPillPrimaryTitle: String {
        switch coordinator.activeTarget {
        case .zdrCloud:
            return coordinator.activeModelDisplayName
        case .pairedHarness, .loopback:
            return coordinator.targetDisplayName
        }
    }

    private var targetSelectorPill: some View {
        Button {
            selectionHapticTick += 1
            isComposerFocused = false
            coordinator.activeSheet = .harnessSwitcher
        } label: {
            HStack(spacing: 6) {
                Image(systemName: targetStatusSymbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(targetStatusColor)
                    .accessibilityHidden(true)

                Text(topPillPrimaryTitle)
                    .font(ZDRTypography.control)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .layoutPriority(1)

                if !dynamicTypeSize.isAccessibilitySize,
                   coordinator.activeTarget.isHarness,
                   let branch = coordinator.activeGitBranch,
                   !branch.isEmpty {
                    Text("·")
                        .font(ZDRTypography.metadata)
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .accessibilityHidden(true)

                    Text(branch)
                        .font(ZDRTypography.metadata.monospaced())
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(ZDRColor.inkTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, ZDRSpacing.sm)
            .frame(minHeight: ZDRSpacing.minTouchTarget)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .zdrGlassChrome(in: Capsule(), interactive: true)
        .animation(ZDRMotion.morph(reduceMotion: reduceMotion), value: topPillPrimaryTitle)
        .animation(ZDRMotion.morph(reduceMotion: reduceMotion), value: coordinator.activeGitBranch)
        .accessibilityIdentifier("topBar.targetPill")
        .accessibilityLabel(Text("Target: \(topPillPrimaryTitle)"))
        .accessibilityHint(Text("Double tap to switch ZDR Cloud models or paired computers."))
    }

    private var targetStatusSymbol: String {
        switch coordinator.activeTarget {
        case .zdrCloud:
            return "cloud"
        case .pairedHarness, .loopback:
            return coordinator.isHarnessOffline ? "wifi.slash" : "lock.shield.fill"
        }
    }

    private var targetStatusColor: Color {
        switch coordinator.activeTarget {
        case .zdrCloud:
            return ZDRColor.inkSecondary
        case .pairedHarness, .loopback:
            return coordinator.isHarnessOffline ? ZDRColor.warning : ZDRColor.positive
        }
    }

    // MARK: - Curated Empty State (Typographic Hero + Thumb-Zone Starter Cards)

    private struct StarterCardItem: Identifiable {
        let id: String
        let systemImage: String
        let title: String
        let subtitle: String
        let prompt: String
    }

    private var starterCards: [StarterCardItem] {
        switch coordinator.activeTarget {
        case .zdrCloud:
            return [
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
                ),
                StarterCardItem(
                    id: "cloud-shell",
                    systemImage: "terminal",
                    title: "Write a shell script",
                    subtitle: "Safe POSIX build automation",
                    prompt: "Write a safe, portable shell script for automating a build task."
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

    private var emptyHeroCapsuleLabel: String {
        switch coordinator.activeTarget {
        case .zdrCloud:
            return "Zero retention · \(coordinator.activeModelDisplayName)"
        case .pairedHarness, .loopback:
            return coordinator.targetSubtitle
        }
    }

    private var emptyHeroCapsuleSymbol: String {
        switch coordinator.activeTarget {
        case .zdrCloud:
            return "lock.shield.fill"
        case .pairedHarness, .loopback:
            return coordinator.isHarnessOffline ? "wifi.slash" : "lock.shield.fill"
        }
    }

    private var emptyHeroCapsuleColor: Color {
        switch coordinator.activeTarget {
        case .zdrCloud:
            return ZDRColor.positive
        case .pairedHarness, .loopback:
            return coordinator.isHarnessOffline ? ZDRColor.warning : ZDRColor.positive
        }
    }

    private var emptyCanvasView: some View {
        let isSignedOutOnCloud = !coordinator.activeTarget.isHarness && !coordinator.isCloudSignedIn
        let showStarterDock = !isSignedOutOnCloud
            && coordinator.composerDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return VStack(spacing: 0) {
            Spacer(minLength: ZDRSpacing.lg)

            // Centered slightly above geometric midpoint
            VStack(spacing: ZDRSpacing.sm) {
                ZDRWordmark(size: .large)
                    .accessibilityIdentifier("canvas.wordmark")

                Button {
                    selectionHapticTick += 1
                    isComposerFocused = false
                    coordinator.activeSheet = .harnessSwitcher
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: emptyHeroCapsuleSymbol)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(emptyHeroCapsuleColor)
                            .accessibilityHidden(true)

                        Text(emptyHeroCapsuleLabel)
                            .font(ZDRTypography.metadata)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(ZDRColor.inkTertiary)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .frame(minHeight: 34)
                    .background(ZDRColor.surface, in: Capsule())
                    .zdrHairlineBorder(in: Capsule())
                    .frame(minHeight: ZDRSpacing.minTouchTarget)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("canvas.modelCapsule")
                .accessibilityHint(Text("Double tap to switch model or paired computer."))

                if isSignedOutOnCloud {
                    VStack(spacing: ZDRSpacing.xs) {
                        Button {
                            selectionHapticTick += 1
                            isComposerFocused = false
                            showDeviceLogin = true
                        } label: {
                            Text("Sign in to zdr.sh")
                                .font(ZDRTypography.control)
                                .padding(.horizontal, ZDRSpacing.lg)
                                .frame(minHeight: ZDRSpacing.minTouchTarget)
                        }
                        .zdrPrimaryGlassButton()
                        .accessibilityIdentifier("canvas.signInButton")

                        Button {
                            selectionHapticTick += 1
                            isComposerFocused = false
                            coordinator.beginPairingSheet()
                        } label: {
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
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("canvas.pairLocalButton")
                    }
                    .padding(.top, ZDRSpacing.sm)
                }
            }
            .padding(.horizontal, ZDRSpacing.screenMargin)

            Spacer(minLength: ZDRSpacing.xl)
            Spacer(minLength: ZDRSpacing.sm)

            // Docked curated starter cards in thumb zone right above composer
            if showStarterDock {
                starterCardsDock
                    .padding(.bottom, ZDRSpacing.sm)
                    .transition(.opacity)
            }
        }
        .background {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    isComposerFocused = false
                }
        }
        .animation(ZDRMotion.snappy(reduceMotion: reduceMotion), value: showStarterDock)
    }

    private var starterCardsDock: some View {
        let cardWidth: CGFloat = dynamicTypeSize.isAccessibilitySize ? 268 : 220
        let cardShape = RoundedRectangle(cornerRadius: ZDRRadius.card, style: .continuous)

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: ZDRSpacing.xs) {
                ForEach(starterCards) { card in
                    Button {
                        sendHapticTick += 1
                        isComposerFocused = false
                        isNearBottom = true
                        Task { await coordinator.sendPrompt(card.prompt) }
                    } label: {
                        VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                            Image(systemName: card.systemImage)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(ZDRColor.inkSecondary)
                                .accessibilityHidden(true)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(card.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(ZDRColor.inkPrimary)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)

                                Text(card.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(ZDRColor.inkSecondary)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(14)
                        .frame(width: cardWidth, alignment: .leading)
                        .frame(minHeight: 102, alignment: .topLeading)
                        .background(ZDRColor.surface, in: cardShape)
                        .zdrHairlineBorder(in: cardShape)
                        .contentShape(cardShape)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("canvas.starter.\(card.id)")
                }
            }
            .padding(.horizontal, ZDRSpacing.screenMargin)
        }
    }

    // MARK: - Layer 1: Conversation Stream (Zero Glass)

    private func conversationScrollView(proxy: ScrollViewProxy) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: ZDRSpacing.turnGap) {
                ForEach(coordinator.messages) { message in
                    messageRow(message)
                        .id(message.id)
                }

                let hasLiveImageGenerating = coordinator.messages.last?.generatedImages.contains(where: \.isGenerating) == true
                let hasLiveReasoningBox = coordinator.messages.last.map {
                    $0.role == .assistant && $0.isStreaming && $0.text.isEmpty && !($0.reasoning?.isEmpty ?? true)
                } == true

                if coordinator.isGenerating,
                   !hasLiveImageGenerating,
                   !hasLiveReasoningBox,
                   let verb = coordinator.activeStatusVerb,
                   !verb.isEmpty {
                    QuietThinkingRow(
                        status: verb,
                        elapsedSeconds: coordinator.thinkingElapsedSeconds
                    )
                    .padding(.top, -ZDRSpacing.sm)
                    .id("thinking-row")
                }

                Color.clear
                    .frame(height: ZDRSpacing.md)
                    .id("stream-bottom-anchor")
            }
            .frame(maxWidth: ZDRSpacing.proseMaxWidth, alignment: .leading)
            .padding(.horizontal, ZDRSpacing.screenMargin)
            .padding(.top, ZDRSpacing.sm)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.bottom)
        .zdrSoftScrollEdge()
        .scrollDismissesKeyboard(.interactively)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            let distanceFromBottom = geometry.contentSize.height - geometry.visibleRect.maxY
            return distanceFromBottom <= 240
        } action: { _, nearBottom in
            if isNearBottom != nearBottom {
                withAnimation(ZDRMotion.smooth(reduceMotion: reduceMotion)) {
                    isNearBottom = nearBottom
                }
            }
        }
        .onChange(of: coordinator.messages.count) { oldCount, newCount in
            if newCount > oldCount && coordinator.messages.last?.role == .user {
                isNearBottom = true
            }
            guard isNearBottom else { return }
            withAnimation(ZDRMotion.smooth(reduceMotion: reduceMotion)) {
                proxy.scrollTo("stream-bottom-anchor", anchor: .bottom)
            }
        }
        .onChange(of: coordinator.messages.last?.text.count ?? 0) { _, _ in
            guard isNearBottom else { return }
            let now = Date()
            guard now.timeIntervalSince(lastAutoScrollAt) >= 0.10 else { return }
            lastAutoScrollAt = now
            proxy.scrollTo("stream-bottom-anchor", anchor: .bottom)
        }
        .onChange(of: coordinator.messages.last?.reasoning?.count ?? 0) { _, _ in
            guard isNearBottom else { return }
            let now = Date()
            guard now.timeIntervalSince(lastAutoScrollAt) >= 0.14 else { return }
            lastAutoScrollAt = now
            proxy.scrollTo("stream-bottom-anchor", anchor: .bottom)
        }
    }

    private func shouldAnimateEntrance(for message: ChatMessage) -> Bool {
        guard !baselineMessageIDs.contains(message.id) else { return false }
        return Date().timeIntervalSince(message.timestamp) < 2.0
    }

    @ViewBuilder
    private func messageRow(_ message: ChatMessage) -> some View {
        let animateEntrance = shouldAnimateEntrance(for: message)
        switch message.role {
        case .user:
            ZDRUserMessageBubble(
                text: message.text,
                attachmentNames: message.attachments,
                photoDataList: message.attachedPhotos.map(\.jpegData),
                onTapPhoto: { index in
                    guard index >= 0, index < message.attachedPhotos.count else { return }
                    let photo = message.attachedPhotos[index]
                    selectionHapticTick += 1
                    lightboxImage = LightboxImagePayload(
                        id: photo.id,
                        prompt: photo.filename,
                        styleLabel: "Photo",
                        imageData: photo.jpegData,
                        messageID: nil,
                        imageItemID: nil
                    )
                }
            )
            .zdrMessageEntrance(isUserMessage: true, shouldAnimateEntrance: animateEntrance)
            .contextMenu {
                Button {
                    selectionHapticTick += 1
                    SafePasteboard.copySensitive(message.text)
                } label: {
                    Label("Copy message", systemImage: "doc.on.doc")
                }

                Button {
                    selectionHapticTick += 1
                    coordinator.composerDraft = message.text
                    isComposerFocused = true
                } label: {
                    Label("Edit and resend", systemImage: "pencil.line")
                }
            }

        case .assistant:
            VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
                if let reasoning = message.reasoning, !reasoning.isEmpty {
                    ZDRReasoningDisclosure(
                        durationSeconds: message.reasoningDurationSeconds,
                        reasoningText: reasoning,
                        isStreaming: message.isStreaming && message.text.isEmpty,
                        onCopy: { value in
                            SafePasteboard.copySensitive(value)
                        }
                    )
                }

                if !message.toolCalls.isEmpty {
                    VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                        ForEach(message.toolCalls) { tool in
                            CollapsibleToolRow(
                                systemImage: tool.sfSymbolName,
                                title: tool.title,
                                status: toolStatus(for: tool),
                                output: tool.output,
                                diffFilePath: tool.diff?.path,
                                unifiedDiff: tool.diff?.unifiedDiff,
                                initiallyExpanded: tool.isExpanded,
                                onCopy: { value in
                                    SafePasteboard.copySensitive(value)
                                },
                                onExpandDiff: tool.diff.map { diff in
                                    {
                                        expandedDiff = ExpandedDiffPayload(
                                            filePath: diff.path,
                                            unifiedDiff: diff.unifiedDiff,
                                            addedLines: diff.addedLines,
                                            removedLines: diff.removedLines
                                        )
                                    }
                                }
                            )
                        }
                    }
                }

                if !message.generatedImages.isEmpty {
                    VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
                        ForEach(message.generatedImages) { item in
                            ZDRGeneratedImageCard(
                                prompt: item.prompt,
                                styleLabel: item.style.displayName,
                                pngData: item.pngData,
                                isGenerating: item.isGenerating,
                                errorMessage: item.errorMessage,
                                createdAt: item.createdAt,
                                onTapImage: {
                                    guard let data = item.pngData else { return }
                                    selectionHapticTick += 1
                                    lightboxImage = LightboxImagePayload(
                                        id: item.id,
                                        prompt: item.prompt,
                                        styleLabel: item.style.displayName,
                                        imageData: data,
                                        messageID: message.id,
                                        imageItemID: item.id
                                    )
                                },
                                onSave: {
                                    guard let data = item.pngData else { return }
                                    Task {
                                        let result = await ZDRPhotoLibrarySaver.saveImageData(data)
                                        if result == .permissionDenied {
                                            coordinator.bannerError = CanvasBannerError(
                                                kind: .general,
                                                message: "Allow photo library access in Settings to save pictures.",
                                                retryable: true
                                            )
                                        } else if result == .failed {
                                            coordinator.bannerError = CanvasBannerError(
                                                kind: .general,
                                                message: "Could not save picture to Photos.",
                                                retryable: true
                                            )
                                        }
                                    }
                                },
                                onRegenerate: !coordinator.isGenerating ? {
                                    sendHapticTick += 1
                                    isNearBottom = true
                                    Task {
                                        await coordinator.regenerateImage(messageID: message.id, imageID: item.id)
                                    }
                                } : nil
                            )
                        }
                    }
                }

                if !message.text.isEmpty {
                    EditorialMarkdownView(
                        markdown: message.text,
                        isStreaming: message.isStreaming,
                        onCopyCode: { code in
                            SafePasteboard.copySensitive(code)
                        },
                        onOpenSafeURL: { url in
                            if let validated = SafeURLValidator.validateExternalLink(url.absoluteString) {
                                pendingExternalURL = validated
                            }
                        }
                    )
                    .contextMenu {
                        Button {
                            copyMessageText(message)
                        } label: {
                            Label("Copy response", systemImage: "doc.on.doc")
                        }

                        if !coordinator.isGenerating,
                           hasPrecedingUserPrompt(for: message.id) {
                            Button {
                                sendHapticTick += 1
                                Task { await coordinator.regenerateAssistantMessage(id: message.id) }
                            } label: {
                                Label("Regenerate", systemImage: "arrow.clockwise")
                            }
                        }
                    }
                }

                if !message.isStreaming && !message.text.isEmpty {
                    assistantActionRow(for: message)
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

    private func hasPrecedingUserPrompt(for assistantMessageID: String) -> Bool {
        guard let idx = coordinator.messages.firstIndex(where: { $0.id == assistantMessageID }) else {
            return false
        }
        for i in stride(from: idx - 1, through: 0, by: -1) {
            let msg = coordinator.messages[i]
            if msg.role == .user && !msg.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return true
            }
        }
        return false
    }

    private func copyMessageText(_ message: ChatMessage) {
        selectionHapticTick += 1
        SafePasteboard.copySensitive(message.text)
        copiedMessageID = message.id
        copyFeedbackResetTask?.cancel()
        copyFeedbackResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            if copiedMessageID == message.id {
                copiedMessageID = nil
            }
        }
    }

    private func toolStatus(for tool: ToolCallItem) -> ZDRToolRowStatus {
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

    private func assistantActionRow(for message: ChatMessage) -> some View {
        let isCopied = copiedMessageID == message.id
        let modelLabel = ZDRModelCatalog.displayName(
            for: message.modelID ?? coordinator.selectedModelID,
            catalog: coordinator.models
        )
        let canRegenerate = !coordinator.isGenerating && hasPrecedingUserPrompt(for: message.id)

        return HStack(spacing: ZDRSpacing.xs) {
            Text(modelLabel)
                .font(ZDRTypography.micro)
                .foregroundStyle(ZDRColor.inkTertiary)
                .lineLimit(1)

            Text("·")
                .font(ZDRTypography.micro)
                .foregroundStyle(ZDRColor.inkTertiary)
                .accessibilityHidden(true)

            Button {
                copyMessageText(message)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                        .contentTransition(.symbolEffect(.replace))
                    Text(isCopied ? "Copied" : "Copy")
                        .font(ZDRTypography.micro)
                }
                .foregroundStyle(isCopied ? ZDRColor.positive : ZDRColor.inkTertiary)
                .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(isCopied ? "Copied response" : "Copy response"))

            if canRegenerate {
                Button {
                    sendHapticTick += 1
                    Task { await coordinator.regenerateAssistantMessage(id: message.id) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                        Text("Regenerate")
                            .font(ZDRTypography.micro)
                    }
                    .foregroundStyle(ZDRColor.inkTertiary)
                    .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Regenerate response"))
            }

            Spacer(minLength: 0)
        }
        .padding(.top, -ZDRSpacing.xxs)
    }

    // MARK: - Layer 2: Bottom Floating Chrome & Morphing Composer

    private func bottomFloatingChrome(proxy: ScrollViewProxy) -> some View {
        VStack(spacing: ZDRSpacing.xs) {
            // Minimized Pending Approval Pill + Scroll-to-Bottom Orb
            if (coordinator.pendingApproval != nil && coordinator.isApprovalMinimized)
                || (!isNearBottom && !coordinator.messages.isEmpty) {
                GlassEffectContainer(spacing: ZDRSpacing.sm) {
                    HStack(spacing: ZDRSpacing.xs) {
                        if coordinator.pendingApproval != nil && coordinator.isApprovalMinimized {
                            Button {
                                selectionHapticTick += 1
                                coordinator.restoreMinimizedApproval()
                            } label: {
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
                        }

                        Spacer(minLength: ZDRSpacing.xs)

                        if !isNearBottom && !coordinator.messages.isEmpty {
                            Button {
                                selectionHapticTick += 1
                                isNearBottom = true
                                withAnimation(ZDRMotion.smooth(reduceMotion: reduceMotion)) {
                                    proxy.scrollTo("stream-bottom-anchor", anchor: .bottom)
                                }
                            } label: {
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
                            .onAppear {
                                guard !reduceMotion else { return }
                                withAnimation(ZDRMotion.breathe) {
                                    isScrollOrbPulseBright = true
                                }
                            }
                            .accessibilityLabel(
                                Text(coordinator.isGenerating ? "Scroll to live response" : "Scroll to latest message")
                            )
                        }
                    }
                    .padding(.horizontal, ZDRSpacing.screenMargin)
                }
            }

            if let banner = coordinator.bannerError {
                bannerNoticeView(banner)
                    .padding(.horizontal, ZDRSpacing.screenMargin)
                    .transition(.opacity)
            }

            if coordinator.isImageCreationMode {
                GlassEffectContainer(spacing: ZDRSpacing.xs) {
                    HStack(spacing: 0) {
                        imageCreationModePill
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, ZDRSpacing.screenMargin)
                }
                .transition(.opacity)
            }

            if !coordinator.pendingPhotos.isEmpty {
                pendingPhotosStrip
                    .transition(.opacity)
            }

            if !coordinator.pendingAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: ZDRSpacing.xs) {
                        ForEach(coordinator.pendingAttachments, id: \.self) { filename in
                            HStack(spacing: 6) {
                                Image(systemName: "paperclip")
                                    .font(.caption2)
                                Text(filename)
                                    .font(ZDRTypography.micro.monospaced())
                                    .lineLimit(1)
                                Button {
                                    coordinator.removeAttachment(filename)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption2.weight(.semibold))
                                        .frame(width: 22, height: 22)
                                        .contentShape(Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(Text("Remove \(filename)"))
                            }
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .padding(.leading, ZDRSpacing.xs)
                            .padding(.trailing, 4)
                            .padding(.vertical, 4)
                            .background(ZDRColor.surface, in: Capsule())
                            .zdrHairlineBorder(in: Capsule())
                        }
                    }
                    .padding(.horizontal, ZDRSpacing.screenMargin)
                }
            }

            composerBar
        }
        .padding(.bottom, ZDRSpacing.xs)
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
                onAction: {
                    coordinator.bannerError = nil
                    showDeviceLogin = true
                }
            )
            .accessibilityIdentifier("canvas.unauthorizedBanner")

        case .offline:
            ZDRSectionNotice(
                systemImage: "wifi.slash",
                message: banner.message,
                tone: .warning,
                actionTitle: "Retry",
                onAction: {
                    Task { await coordinator.retryConnection() }
                },
                secondaryActionTitle: "Switch",
                onSecondaryAction: {
                    coordinator.activeSheet = .harnessSwitcher
                }
            )
            .accessibilityIdentifier("canvas.offlineBanner")

        case .zdrBlocked:
            ZDRSectionNotice(
                systemImage: "shield.slash",
                message: banner.message,
                tone: .danger,
                actionTitle: "Try again",
                onAction: {
                    sendHapticTick += 1
                    Task { await coordinator.retryLastTurn() }
                }
            )
            .accessibilityIdentifier("canvas.zdrErrorBanner")

        case .insufficientBalance:
            ZDRSectionNotice(
                systemImage: "info.circle",
                message: banner.message,
                tone: .warning,
                actionTitle: "Dismiss",
                onAction: {
                    coordinator.bannerError = nil
                }
            )

        case .rateLimited, .general:
            ZDRSectionNotice(
                systemImage: "exclamationmark.triangle",
                message: banner.message,
                tone: banner.kind == .rateLimited ? .warning : .danger,
                actionTitle: banner.retryable ? "Dismiss" : nil,
                onAction: {
                    coordinator.bannerError = nil
                }
            )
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
                ForEach(ZDRImageStyle.allCases) { style in
                    Button {
                        selectionHapticTick += 1
                        coordinator.selectedImageStyle = style
                    } label: {
                        if coordinator.selectedImageStyle == style {
                            Label(style.displayName, systemImage: "checkmark")
                        } else {
                            Label(style.displayName, systemImage: style.sfSymbolName)
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(coordinator.selectedImageStyle.displayName)
                        .font(ZDRTypography.metadata.weight(.medium))
                        .foregroundStyle(ZDRColor.inkSecondary)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(ZDRColor.inkTertiary)
                }
                .frame(minHeight: 34)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("Image style: \(coordinator.selectedImageStyle.displayName)"))

            Button {
                selectionHapticTick += 1
                withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                    coordinator.isImageCreationMode = false
                }
            } label: {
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

    private var pendingPhotosStrip: some View {
        let thumbShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: ZDRSpacing.xs) {
                ForEach(coordinator.pendingPhotos) { photo in
                    if let uiImage = UIImage(data: photo.jpegData) {
                        ZStack(alignment: .topTrailing) {
                            Image(uiImage: uiImage)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 48, height: 48)
                                .clipShape(thumbShape)
                                .zdrHairlineBorder(in: thumbShape)

                            Button {
                                selectionHapticTick += 1
                                withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                                    coordinator.removePhoto(id: photo.id)
                                }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 16, weight: .semibold))
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(ZDRColor.primaryActionInk, ZDRColor.primaryActionFill)
                                    .frame(width: 24, height: 24)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .offset(x: 6, y: -6)
                            .accessibilityLabel(Text("Remove \(photo.filename)"))
                        }
                        .padding(.top, 6)
                        .padding(.trailing, 6)
                    }
                }
            }
            .padding(.horizontal, ZDRSpacing.screenMargin)
        }
    }

    private var resolvedComposerPlaceholder: String {
        if dynamicTypeSize.isAccessibilitySize {
            return coordinator.isImageCreationMode ? "Describe picture" : "Message"
        }
        return coordinator.composerPlaceholder
    }

    private var composerBar: some View {
        let isPlanMode = coordinator.activeTarget.isHarness && coordinator.executionMode == .plan
        let hasDraft = !coordinator.composerDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasPendingPhotos = !coordinator.isImageCreationMode && !coordinator.pendingPhotos.isEmpty
        let canSend = (hasDraft || hasPendingPhotos) && (coordinator.isImageCreationMode || !coordinator.isHarnessOffline)
        let inputShape = RoundedRectangle(cornerRadius: ZDRRadius.composer, style: .continuous)

        return GlassEffectContainer(spacing: 10) {
            HStack(alignment: .bottom, spacing: 10) {
                Menu {
                    Button {
                        selectionHapticTick += 1
                        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                            coordinator.isImageCreationMode.toggle()
                        }
                        if coordinator.isImageCreationMode {
                            isComposerFocused = true
                        }
                    } label: {
                        Label(
                            coordinator.isImageCreationMode ? "Exit image mode" : "Create image",
                            systemImage: "wand.and.stars"
                        )
                    }

                    Button {
                        selectionHapticTick += 1
                        isComposerFocused = false
                        isPickingPhotos = true
                    } label: {
                        Label("Attach photo", systemImage: "photo")
                    }

                    Button {
                        isComposerFocused = false
                        isImportingFile = true
                    } label: {
                        Label("Attach file", systemImage: "paperclip")
                    }

                    if coordinator.activeTarget.isHarness {
                        Button {
                            selectionHapticTick += 1
                            let nextMode: ExecutionMode = coordinator.executionMode == .plan ? .build : .plan
                            Task { await coordinator.setExecutionMode(nextMode) }
                        } label: {
                            Label(
                                coordinator.executionMode == .plan ? "Switch to Build mode" : "Switch to Plan mode",
                                systemImage: coordinator.executionMode == .plan ? "hammer" : "list.bullet.clipboard"
                            )
                        }
                    }

                    if !coordinator.activeTarget.isHarness {
                        let efforts = coordinator.activeModelSupportedReasoningEfforts
                        if !efforts.isEmpty {
                            Menu {
                                ForEach(efforts, id: \.self) { effort in
                                    Button {
                                        selectionHapticTick += 1
                                        Task { await coordinator.setReasoningEffort(effort) }
                                    } label: {
                                        if coordinator.effectiveCloudReasoningEffort(for: coordinator.selectedModelID) == effort {
                                            Label(effortLabel(effort), systemImage: "checkmark")
                                        } else {
                                            Text(effortLabel(effort))
                                        }
                                    }
                                }
                            } label: {
                                Label("Reasoning", systemImage: "brain")
                            }
                        }
                    }

                    if !coordinator.pendingAttachments.isEmpty || !coordinator.pendingPhotos.isEmpty {
                        Button(role: .destructive) {
                            coordinator.clearAttachments()
                            coordinator.clearPhotos()
                        } label: {
                            Label("Clear attachments", systemImage: "trash")
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.body.weight(.medium))
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                        .contentShape(Circle())
                }
                .zdrGlassChrome(in: Circle(), interactive: true)
                .accessibilityIdentifier("composer.attachMenu")
                .accessibilityLabel(Text("Add context or switch mode"))

                HStack(alignment: .bottom, spacing: ZDRSpacing.xs) {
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
                    .focused($isComposerFocused)
                    .padding(.vertical, 10)
                    .accessibilityIdentifier("composer.textField")

                    if isPlanMode {
                        Text("Plan")
                            .font(ZDRTypography.micro.weight(.medium))
                            .foregroundStyle(ZDRColor.brandAccentText)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(ZDRColor.brandAccent.opacity(0.14), in: Capsule())
                            .padding(.bottom, 10)
                            .accessibilityLabel(Text("Plan mode active"))
                    }
                }
                .padding(.horizontal, ZDRSpacing.md)
                .frame(minHeight: ZDRSpacing.minTouchTarget)
                .zdrGlassChrome(
                    in: inputShape,
                    interactive: false,
                    borderColor: isPlanMode ? ZDRColor.brandAccent.opacity(0.75) : nil
                )

                composerActionButton(canSend: canSend)
            }
            .padding(.horizontal, ZDRSpacing.screenMargin)
        }
        .photosPicker(
            isPresented: $isPickingPhotos,
            selection: $selectedPhotoItems,
            maxSelectionCount: 4,
            matching: .images
        )
        .onChange(of: selectedPhotoItems) { _, items in
            guard !items.isEmpty else { return }
            let picked = items
            selectedPhotoItems = []
            Task { @MainActor in
                for (offset, item) in picked.enumerated() {
                    guard let rawData = try? await item.loadTransferable(type: Data.self) else {
                        continue
                    }
                    let jpegData: Data
                    if let uiImage = UIImage(data: rawData),
                       let encoded = uiImage.jpegData(compressionQuality: 0.82) {
                        jpegData = encoded
                    } else {
                        jpegData = rawData
                    }
                    let filename = "photo-\(offset + 1).jpg"
                    coordinator.addPhoto(filename: filename, jpegData: jpegData)
                }
            }
        }
        .fileImporter(
            isPresented: $isImportingFile,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                for url in urls {
                    let name = url.lastPathComponent
                    guard !name.isEmpty else { continue }
                    let textContent = Self.readBoundedUTF8Text(from: url, maxBytes: 48 * 1024)
                    coordinator.addAttachment(name: name, textContent: textContent)
                }
            }
        }
    }

    @ViewBuilder
    private func composerActionButton(canSend: Bool) -> some View {
        if coordinator.isGenerating {
            Button {
                stopHapticTick += 1
                coordinator.cancelActiveGeneration()
            } label: {
                Image(systemName: "stop.fill")
                    .font(.footnote.weight(.semibold))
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
        } else if canSend {
            Button {
                sendHapticTick += 1
                isComposerFocused = false
                isNearBottom = true
                Task { await coordinator.sendDraft() }
            } label: {
                Image(systemName: "arrow.up")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(ZDRColor.primaryActionInk)
                    .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                    .background(ZDRColor.primaryActionFill, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glassEffectID("composerAction", in: composerNamespace)
            .contentTransition(.symbolEffect(.replace))
            .accessibilityIdentifier("composer.actionButton")
            .accessibilityLabel(Text(coordinator.isImageCreationMode ? "Create image" : "Send message"))
        } else {
            Image(systemName: "arrow.up")
                .font(.body.weight(.medium))
                .foregroundStyle(ZDRColor.inkTertiary)
                .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                .zdrGlassChrome(in: Circle(), interactive: false)
                .glassEffectID("composerAction", in: composerNamespace)
                .accessibilityIdentifier("composer.actionButton")
                .accessibilityLabel(Text("Send message disabled"))
        }
    }

    private func effortLabel(_ effort: ReasoningEffort) -> String {
        switch effort {
        case .off: return "Off"
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        case .max: return "Max"
        }
    }

    private static func readBoundedUTF8Text(from url: URL, maxBytes: Int) -> String? {
        let didStart = url.startAccessingSecurityScopedResource()
        defer {
            if didStart {
                url.stopAccessingSecurityScopedResource()
            }
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes),
              !data.isEmpty,
              !data.contains(0),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return text
    }
}

// MARK: - Full-Screen Unified Diff Viewer Sheet

private struct ExpandedDiffPayload: Identifiable {
    let id = UUID()
    let filePath: String
    let unifiedDiff: String
    let addedLines: Int
    let removedLines: Int
}

private struct FullScreenDiffSheet: View {
    let payload: ExpandedDiffPayload
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                UnifiedDiffWell(
                    filePath: payload.filePath,
                    unifiedDiff: payload.unifiedDiff,
                    addedLines: payload.addedLines,
                    removedLines: payload.removedLines,
                    maxHeight: nil,
                    onCopy: { SafePasteboard.copySensitive($0) }
                )
                .padding(ZDRSpacing.screenMargin)
            }
            .background(ZDRColor.canvas)
            .zdrSoftScrollEdge()
            .navigationTitle(payload.filePath)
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
