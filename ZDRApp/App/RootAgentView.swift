import SwiftUI
import UniformTypeIdentifiers
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

/// Screen 1: Main Agent Canvas.
/// Strict 2-layer Liquid Glass separation: floating top bar and bottom composer use
/// Liquid Glass; the conversation stream, prose, user bubbles, tools, and diffs stay
/// completely opaque on `ZDRColor.canvas` for razor-sharp legibility.
struct RootAgentView: View {
    @Bindable var coordinator: HarnessCoordinator

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled
    @Environment(\.openURL) private var openURL

    @Namespace private var composerNamespace
    @FocusState private var isComposerFocused: Bool

    @State private var isNearBottom = true
    @State private var isImportingFile = false
    @State private var showDeviceLogin = false
    @State private var lastAutoScrollAt = Date.distantPast
    @State private var expandedDiff: ExpandedDiffPayload?
    @State private var pendingExternalURL: ValidatedExternalURL?
    @State private var copiedMessageID: String?
    @State private var copyFeedbackResetTask: Task<Void, Never>?

    @State private var sendHapticTick = 0
    @State private var stopHapticTick = 0
    @State private var selectionHapticTick = 0

    var body: some View {
        ScrollViewReader { scrollProxy in
            ZStack {
                ZDRColor.canvas
                    .ignoresSafeArea()

                if coordinator.messages.isEmpty {
                    emptyCanvasView
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            isComposerFocused = false
                        }
                } else {
                    conversationScrollView(proxy: scrollProxy)
                }
            }
            .safeAreaBar(edge: .top, spacing: 0) {
                topFloatingBar
            }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                bottomFloatingChrome(proxy: scrollProxy)
            }
        }
        .sheet(item: $coordinator.activeSheet) { sheet in
            switch sheet {
            case .harnessSwitcher:
                TargetsSheetView(coordinator: coordinator)
            case .approval:
                ApprovalSheetView(coordinator: coordinator)
            case .pairing:
                PairingSheetView(coordinator: coordinator)
            case .sessionDrawer:
                SessionDrawerSheetView(coordinator: coordinator)
            case .settings:
                SettingsSheetView(coordinator: coordinator)
            }
        }
        .sheet(item: $expandedDiff) { payload in
            FullScreenDiffSheet(payload: payload)
        }
        .sheet(isPresented: $showDeviceLogin) {
            DeviceLoginSheetView(coordinator: coordinator)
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
        .onDisappear {
            copyFeedbackResetTask?.cancel()
        }
    }

    // MARK: - Layer 2: Floating Glass Top Bar

    private var topFloatingBar: some View {
        GlassEffectContainer(spacing: ZDRSpacing.sm) {
            HStack(spacing: ZDRSpacing.xs) {
                Button {
                    selectionHapticTick += 1
                    isComposerFocused = false
                    coordinator.activeSheet = .sessionDrawer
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

                Text(coordinator.targetDisplayName)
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
        .animation(ZDRMotion.morph(reduceMotion: reduceMotion), value: coordinator.targetDisplayName)
        .animation(ZDRMotion.morph(reduceMotion: reduceMotion), value: coordinator.activeGitBranch)
        .accessibilityIdentifier("topBar.targetPill")
        .accessibilityLabel(Text("Target: \(coordinator.targetDisplayName)"))
        .accessibilityHint(Text("Double tap to switch between ZDR Cloud and paired devices."))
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

    // MARK: - Empty State (Calm Typographic Focus)

    private var emptyCanvasView: some View {
        ScrollView {
            VStack(spacing: ZDRSpacing.lg) {
                Spacer(minLength: ZDRSpacing.xxl)

                VStack(spacing: ZDRSpacing.xs) {
                    ZDRWordmark(size: .regular)
                        .accessibilityIdentifier("canvas.wordmark")

                    HStack(spacing: 6) {
                        if coordinator.activeTarget.isHarness {
                            Image(systemName: coordinator.isHarnessOffline ? "wifi.slash" : "lock.shield.fill")
                                .font(.caption)
                                .foregroundStyle(coordinator.isHarnessOffline ? ZDRColor.warning : ZDRColor.positive)
                                .accessibilityHidden(true)
                        }
                        Text(coordinator.targetSubtitle)
                            .font(ZDRTypography.metadata)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, ZDRSpacing.lg)
                }

                if !coordinator.activeTarget.isHarness && !coordinator.isCloudSignedIn {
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
                    .padding(.top, ZDRSpacing.xs)
                    .accessibilityIdentifier("canvas.signInButton")
                } else if coordinator.composerDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    VStack(spacing: ZDRSpacing.xs) {
                        ForEach(coordinator.starterPrompts.prefix(3), id: \.self) { prompt in
                            Button {
                                sendHapticTick += 1
                                isComposerFocused = false
                                Task { await coordinator.sendPrompt(prompt) }
                            } label: {
                                Text(prompt)
                                    .font(ZDRTypography.control)
                                    .foregroundStyle(ZDRColor.inkPrimary)
                                    .padding(.horizontal, ZDRSpacing.md)
                                    .frame(minHeight: ZDRSpacing.minTouchTarget)
                                    .background(ZDRColor.surface, in: Capsule())
                                    .zdrHairlineBorder(in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, ZDRSpacing.xs)
                    .transition(.opacity)
                }

                Spacer(minLength: ZDRSpacing.xxl)
            }
            .frame(maxWidth: ZDRSpacing.proseMaxWidth)
            .padding(.horizontal, ZDRSpacing.screenMargin)
            .frame(maxWidth: .infinity, minHeight: 420)
        }
        .zdrSoftScrollEdge()
        .scrollDismissesKeyboard(.interactively)
        .animation(ZDRMotion.snappy(reduceMotion: reduceMotion), value: coordinator.composerDraft.isEmpty)
    }

    // MARK: - Layer 1: Conversation Stream (Zero Glass)

    private func conversationScrollView(proxy: ScrollViewProxy) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: ZDRSpacing.turnGap) {
                ForEach(coordinator.messages) { message in
                    messageRow(message)
                        .id(message.id)
                }

                if coordinator.isGenerating,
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
        .onChange(of: coordinator.messages.count) { _, _ in
            guard isNearBottom else { return }
            withAnimation(ZDRMotion.smooth(reduceMotion: reduceMotion)) {
                proxy.scrollTo("stream-bottom-anchor", anchor: .bottom)
            }
        }
        .onChange(of: coordinator.messages.last?.text.count ?? 0) { _, _ in
            guard isNearBottom else { return }
            let now = Date()
            guard now.timeIntervalSince(lastAutoScrollAt) >= 0.12 else { return }
            lastAutoScrollAt = now
            proxy.scrollTo("stream-bottom-anchor", anchor: .bottom)
        }
    }

    @ViewBuilder
    private func messageRow(_ message: ChatMessage) -> some View {
        switch message.role {
        case .user:
            ZDRUserMessageBubble(
                text: message.text,
                attachmentNames: message.attachments
            )

        case .assistant:
            VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
                if let reasoning = message.reasoning, !reasoning.isEmpty {
                    ZDRReasoningDisclosure(
                        durationSeconds: message.reasoningDurationSeconds,
                        reasoningText: reasoning,
                        isStreaming: message.isStreaming && message.text.isEmpty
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

                if !message.text.isEmpty {
                    EditorialMarkdownView(
                        markdown: message.text,
                        onCopyCode: { code in
                            SafePasteboard.copySensitive(code)
                        },
                        onOpenSafeURL: { url in
                            if let validated = SafeURLValidator.validateExternalLink(url.absoluteString) {
                                pendingExternalURL = validated
                            }
                        }
                    )
                }

                if !message.isStreaming && !message.text.isEmpty {
                    assistantActionRow(for: message)
                }
            }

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
        let isLastAssistant = coordinator.messages.last(where: { $0.role == .assistant })?.id == message.id
        return HStack(spacing: ZDRSpacing.xs) {
            Button {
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
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                    Text(isCopied ? "Copied" : "Copy")
                        .font(ZDRTypography.micro)
                }
                .foregroundStyle(isCopied ? ZDRColor.positive : ZDRColor.inkTertiary)
                .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(isCopied ? "Copied response" : "Copy response"))

            if isLastAssistant,
               let lastPrompt = coordinator.messages.last(where: { $0.role == .user })?.text,
               !coordinator.isGenerating {
                Button {
                    sendHapticTick += 1
                    Task { await coordinator.sendPrompt(lastPrompt) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                        Text("Retry")
                            .font(ZDRTypography.micro)
                    }
                    .foregroundStyle(ZDRColor.inkTertiary)
                    .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Retry prompt"))
            }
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
                                withAnimation(ZDRMotion.smooth(reduceMotion: reduceMotion)) {
                                    proxy.scrollTo("stream-bottom-anchor", anchor: .bottom)
                                }
                            } label: {
                                Image(systemName: "arrow.down")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(ZDRColor.inkPrimary)
                                    .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .zdrGlassChrome(in: Circle(), interactive: true)
                            .zdrGlassTransition(.materialize, reduceMotion: reduceMotion)
                            .accessibilityLabel(Text("Scroll to latest message"))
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
                    coordinator.bannerError = nil
                    if let lastPrompt = coordinator.messages.last(where: { $0.role == .user })?.text {
                        Task { await coordinator.sendPrompt(lastPrompt) }
                    }
                }
            )
            .accessibilityIdentifier("canvas.zdrErrorBanner")

        case .insufficientBalance:
            ZDRSectionNotice(
                systemImage: "creditcard",
                message: banner.message,
                tone: .warning,
                actionTitle: banner.actionURL != nil ? "Top up" : nil,
                onAction: {
                    if let url = banner.actionURL,
                       let validated = SafeURLValidator.validateExternalLink(url.absoluteString) {
                        pendingExternalURL = validated
                    }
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

    private var composerBar: some View {
        let isPlanMode = coordinator.activeTarget.isHarness && coordinator.executionMode == .plan
        let hasDraft = !coordinator.composerDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let canSend = hasDraft && !coordinator.isHarnessOffline
        let inputShape = RoundedRectangle(cornerRadius: ZDRRadius.composer, style: .continuous)

        return GlassEffectContainer(spacing: 10) {
            HStack(alignment: .bottom, spacing: 10) {
                Menu {
                    Button {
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

                    if !coordinator.pendingAttachments.isEmpty {
                        Button(role: .destructive) {
                            coordinator.clearAttachments()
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
                        coordinator.composerPlaceholder,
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
            .accessibilityLabel(Text("Send message"))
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
