import SwiftUI
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

/// Screen 3: High-Trust Approval Sheet.
/// Presents sanitized, untruncated command details and provenance, blocks accidental
/// swipe dismissal while pending, and enforces server-aligned hold-to-confirm timing
/// (900 ms High / 1400 ms Critical) plus Face ID for destructive remote commands.
struct ApprovalSheetView: View {
    @Bindable var coordinator: HarnessCoordinator

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    private var isCloudSandbox: Bool {
        if case .cloudSandbox = coordinator.activeTarget {
            return true
        }
        return false
    }

    @State private var copiedCommand = false
    @State private var copyResetTask: Task<Void, Never>?
    @State private var holdResetToken = 0
    @State private var hasTimedOutLocally = false
    @State private var warningHapticTick = 0
    @State private var denyHapticTick = 0
    @State private var allowHapticTick = 0

    private var isPendingInteraction: Bool {
        if hasTimedOutLocally {
            return false
        }
        if let challenge = coordinator.pendingApproval,
           remainingSeconds(for: challenge, at: Date()) <= 0 {
            return false
        }
        switch coordinator.approvalState {
        case .pending, .authenticating, .submitting:
            return true
        case .approved, .denied, .expired:
            return false
        }
    }

    private var approvalDetents: Set<PresentationDetent> {
        if dynamicTypeSize.isAccessibilitySize {
            return [.large]
        }
        let isHighRisk = (coordinator.pendingApproval?.riskTier ?? .low) >= .high
        return isHighRisk ? [.fraction(0.80), .large] : [.fraction(0.70), .large]
    }

    var body: some View {
        NavigationStack {
            Group {
                if let challenge = coordinator.pendingApproval {
                    approvalBody(challenge)
                } else {
                    ContentUnavailableView(
                        "No pending approval",
                        systemImage: "checkmark.shield",
                        description: Text("There are no actions waiting for review.")
                    )
                    .background(ZDRColor.rail)
                }
            }
            .navigationTitle("Approve action")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if isPendingInteraction {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(action: coordinator.minimizeApproval) {
                            Image(systemName: "chevron.down")
                        }
                        .accessibilityLabel(Text("Minimize"))
                        .accessibilityIdentifier("approval.minimizeButton")
                    }
                } else {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(action: coordinator.clearApprovalState) {
                            Image(systemName: "xmark")
                        }
                        .accessibilityLabel(Text("Close"))
                    }
                }
            }
        }
        .presentationDetents(approvalDetents)
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(isPendingInteraction)
        .onAppear {
            if let risk = coordinator.pendingApproval?.riskTier, risk >= .high {
                warningHapticTick += 1
            }
        }
        .onChange(of: coordinator.approvalState) { oldState, newState in
            switch newState {
            case .pending:
                if oldState == .authenticating || oldState == .submitting {
                    holdResetToken += 1
                    if let errorMessage = coordinator.approvalErrorMessage, !errorMessage.isEmpty {
                        denyHapticTick += 1
                    }
                }
            case .approved:
                allowHapticTick += 1
            case .denied:
                denyHapticTick += 1
            case .authenticating, .submitting, .expired:
                break
            }
        }
        .zdrSensoryFeedback(.warning, trigger: warningHapticTick, enabled: hapticsEnabled)
        .zdrSensoryFeedback(.error, trigger: denyHapticTick, enabled: hapticsEnabled)
        .zdrSensoryFeedback(.success, trigger: allowHapticTick, enabled: hapticsEnabled)
        .onDisappear {
            copyResetTask?.cancel()
        }
    }

    private func approvalBody(_ challenge: ApprovalChallenge) -> some View {
        let sanitizedHeadline = coordinator.sanitizedApprovalHeadline
            ?? ApprovalSanitizer.sanitizeForDisplay(challenge.consequenceHeadline)
        let sanitizedCommand = coordinator.sanitizedApprovalCommand
            ?? ApprovalSanitizer.sanitizeForDisplay(challenge.commandPreview)
        let sanitizedCwd = coordinator.sanitizedApprovalCwd
            ?? ApprovalSanitizer.sanitizeForDisplay(challenge.cwd)
        let hasHiddenChars = sanitizedHeadline.detectedHiddenCharacters
            || sanitizedCommand.detectedHiddenCharacters
            || sanitizedCwd.detectedHiddenCharacters
        let isExpiredNow = hasTimedOutLocally
            || remainingSeconds(for: challenge, at: Date()) <= 0
            || coordinator.approvalState == .expired

        return ScrollView {
            VStack(alignment: .leading, spacing: ZDRSpacing.md) {
                provenanceStrip(cwd: sanitizedCwd.displayText)

                Text(sanitizedHeadline.displayText)
                    .font(ZDRTypography.sheetTitle)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                if challenge.riskTier >= .high {
                    ZDRSectionNotice(
                        systemImage: "exclamationmark.triangle.fill",
                        message: challenge.riskTier == .critical
                            ? "Critical risk. Review carefully before approving."
                            : "High risk. Cannot be undone.",
                        tone: .danger
                    )
                    .accessibilityIdentifier("approval.riskBanner")
                }

                if hasHiddenChars {
                    ZDRSectionNotice(
                        systemImage: "eye.trianglebadge.exclamationmark",
                        message: "Hidden characters were revealed in this request. Inspect carefully before approving.",
                        tone: .danger
                    )
                }

                commandWell(sanitizedCommand.displayText, toolName: challenge.toolName)

                metadataTable(
                    challenge: challenge,
                    cwd: sanitizedCwd.displayText
                )

                if let errorMessage = coordinator.approvalErrorMessage, !errorMessage.isEmpty {
                    ZDRSectionNotice(
                        systemImage: "exclamationmark.circle.fill",
                        message: errorMessage,
                        tone: .danger
                    )
                }
            }
            .padding(.horizontal, ZDRSpacing.screenMargin)
            .padding(.top, ZDRSpacing.sm)
            .padding(.bottom, ZDRSpacing.lg)
        }
        .background(ZDRColor.rail)
        .zdrSoftScrollEdge()
        .safeAreaBar(edge: .bottom, spacing: 0) {
            bottomActionBar(challenge: challenge, isExpiredNow: isExpiredNow)
        }
        .task(id: challenge.challengeID) {
            let initialRemaining = remainingSeconds(for: challenge, at: Date())
            if initialRemaining <= 0 {
                hasTimedOutLocally = true
                return
            }
            hasTimedOutLocally = false
            try? await Task.sleep(for: .seconds(initialRemaining))
            guard !Task.isCancelled else { return }
            if remainingSeconds(for: challenge, at: Date()) <= 0 {
                hasTimedOutLocally = true
            }
        }
    }

    private func provenanceStrip(cwd: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                Image(systemName: "lock.shield.fill")
                    .font(.caption)
                    .foregroundStyle(ZDRColor.positive)
                    .accessibilityHidden(true)

                Text(coordinator.targetDisplayName)
                    .font(ZDRTypography.metadata.weight(.medium))
                    .foregroundStyle(ZDRColor.inkPrimary)

                Text("·")
                    .foregroundStyle(ZDRColor.inkTertiary)
                    .accessibilityHidden(true)

                Text(abbreviateHome(cwd))
                    .font(ZDRTypography.metadata.monospaced())
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let branch = coordinator.activeGitBranch, !branch.isEmpty {
                    Text("·")
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .accessibilityHidden(true)

                    Text(branch)
                        .font(ZDRTypography.metadata.monospaced())
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .lineLimit(1)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "lock.shield.fill")
                        .font(.caption)
                        .foregroundStyle(ZDRColor.positive)
                        .accessibilityHidden(true)
                    Text(coordinator.targetDisplayName)
                        .font(ZDRTypography.metadata.weight(.medium))
                        .foregroundStyle(ZDRColor.inkPrimary)
                }
                Text(abbreviateHome(cwd))
                    .font(ZDRTypography.metadata.monospaced())
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func commandWell(_ command: String, toolName: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: ZDRRadius.card, style: .continuous)
        let isShell = Self.isShellTool(toolName)
        let displayedCommand = Self.formattedCommandText(command, toolName: toolName)
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(isShell ? "Command" : "Details")
                    .font(ZDRTypography.micro)
                    .foregroundStyle(ZDRColor.inkTertiary)
                Spacer()
                Button {
                    handleCopyCommand(command)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copiedCommand ? "checkmark" : "doc.on.doc")
                            .font(.caption)
                        Text(copiedCommand ? "Copied" : "Copy")
                            .font(ZDRTypography.micro)
                    }
                    .foregroundStyle(copiedCommand ? ZDRColor.positive : ZDRColor.inkSecondary)
                    .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(copiedCommand ? "Copied command" : "Copy command"))
            }
            .padding(.leading, ZDRSpacing.sm)
            .padding(.trailing, ZDRSpacing.xxs)

            Divider()
                .overlay(ZDRColor.hairline)

            ScrollView(.horizontal, showsIndicators: true) {
                Text(displayedCommand)
                    .font(ZDRTypography.codeBlock)
                    .lineSpacing(3)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .fixedSize(horizontal: true, vertical: false)
                    .textSelection(.enabled)
                    .padding(ZDRSpacing.sm)
            }
        }
        .background(ZDRColor.codeWell, in: shape)
        .zdrHairlineBorder(in: shape)
        .accessibilityIdentifier("approval.commandWell")
    }

    internal func handleCopyCommand(_ command: String) {
        SafePasteboard.copySensitive(command)
        copiedCommand = true
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            copiedCommand = false
        }
    }

    private func metadataTable(
        challenge: ApprovalChallenge,
        cwd: String
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: ZDRRadius.card, style: .continuous)
        return VStack(spacing: 0) {
            metadataRow(label: "Tool", value: challenge.toolName, monospaced: true)
            Divider().overlay(ZDRColor.hairline).padding(.leading, ZDRSpacing.sm)
            metadataRow(label: "Directory", value: abbreviateHome(cwd), monospaced: true)
            Divider().overlay(ZDRColor.hairline).padding(.leading, ZDRSpacing.sm)
            metadataRow(label: "Sandbox", value: challenge.sandboxKind.displayName, monospaced: false)
            Divider().overlay(ZDRColor.hairline).padding(.leading, ZDRSpacing.sm)
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Expires")
                        .font(ZDRTypography.micro)
                        .foregroundStyle(ZDRColor.inkSecondary)

                    ApprovalExpiryCountdownLeaf(
                        challenge: challenge,
                        isPaused: !isPendingInteraction,
                        formatRemaining: formatRemaining
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, ZDRSpacing.sm)
                .padding(.vertical, ZDRSpacing.sm)
            } else {
                HStack(spacing: ZDRSpacing.sm) {
                    Text("Expires")
                        .font(ZDRTypography.metadata)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .frame(width: 84, alignment: .leading)

                    ApprovalExpiryCountdownLeaf(
                        challenge: challenge,
                        isPaused: !isPendingInteraction,
                        formatRemaining: formatRemaining
                    )
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(.horizontal, ZDRSpacing.sm)
                .padding(.vertical, ZDRSpacing.sm)
            }
        }
        .background(ZDRColor.surface, in: shape)
        .zdrHairlineBorder(in: shape)
    }

    private func metadataRow(
        label: String,
        value: String,
        monospaced: Bool,
        valueColor: Color = ZDRColor.inkPrimary,
        tabular: Bool = false
    ) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: ZDRSpacing.sm) {
                Text(label)
                    .font(ZDRTypography.metadata)
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .frame(width: 84, alignment: .leading)

                Text(value)
                    .font(
                        monospaced
                            ? ZDRTypography.metadata.monospaced()
                            : (tabular ? ZDRTypography.metadata.monospacedDigit() : ZDRTypography.metadata)
                    )
                    .foregroundStyle(valueColor)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(ZDRTypography.micro)
                    .foregroundStyle(ZDRColor.inkSecondary)
                Text(value)
                    .font(
                        monospaced
                            ? ZDRTypography.metadata.monospaced()
                            : (tabular ? ZDRTypography.metadata.monospacedDigit() : ZDRTypography.metadata)
                    )
                    .foregroundStyle(valueColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, ZDRSpacing.sm)
        .padding(.vertical, ZDRSpacing.sm)
    }

    @ViewBuilder
    private func bottomActionBar(challenge: ApprovalChallenge, isExpiredNow: Bool) -> some View {
        Group {
            if isExpiredNow {
                settledStrip(
                    systemImage: "clock",
                    label: "Approval timed out",
                    color: ZDRColor.inkSecondary
                )
            } else {
                switch coordinator.approvalState {
                case .approved(let label):
                    settledStrip(
                        systemImage: "checkmark.circle.fill",
                        label: label,
                        color: ZDRColor.positive
                    )

                case .denied:
                    settledStrip(
                        systemImage: "xmark.circle.fill",
                        label: "Denied",
                        color: ZDRColor.dangerText
                    )

                case .expired:
                    settledStrip(
                        systemImage: "clock",
                        label: "Approval timed out",
                        color: ZDRColor.inkSecondary
                    )

                case .pending, .authenticating, .submitting:
                    pendingActionControls(challenge)
                }
            }
        }
        .padding(.horizontal, ZDRSpacing.screenMargin)
        .padding(.vertical, ZDRSpacing.sm)
        .background(dynamicTypeSize.isAccessibilitySize ? ZDRColor.rail.opacity(0.96) : Color.clear)
        .overlay(alignment: .top) {
            if dynamicTypeSize.isAccessibilitySize {
                ZDRHairlineDivider()
            }
        }
        .animation(ZDRMotion.morph(reduceMotion: reduceMotion), value: coordinator.approvalState)
    }

    internal func handleDenyApproval() {
        Task { await coordinator.resolvePendingApproval(decision: .deny) }
    }

    internal func handleAllowOnceApproval() {
        Task { await coordinator.resolvePendingApproval(decision: .allowOnce) }
    }

    @ViewBuilder
    internal func sessionRuleMenuContent(for challenge: ApprovalChallenge) -> some View {
        let safePrefix = suggestedCommandPrefixGrant(for: challenge)
        if allowsToolOnlyRuleGrant(for: challenge) {
            Button { grantSessionRule(.toolOnly(toolName: challenge.toolName)) } label: {
                Label("Allow \(challenge.toolName) for this session", systemImage: "checkmark.circle")
            }
        }
        if let safePrefix {
            Button { grantSessionRule(.commandPrefix(prefix: safePrefix)) } label: {
                Label("Allow \"\(safePrefix)\" for this session", systemImage: "terminal")
            }
        }
    }

    @ViewBuilder
    private func pendingActionControls(_ challenge: ApprovalChallenge) -> some View {
        let isBusy = coordinator.approvalState == .authenticating || coordinator.approvalState == .submitting
        let holdMs = Int(max(challenge.minHoldMs, challenge.riskTier.requiredHoldMs))

        GlassEffectContainer(spacing: ZDRSpacing.sm) {
            if challenge.riskTier >= .high || holdMs > 0 {
                let denyButton = Button(action: handleDenyApproval) {
                    Text("Deny")
                        .font(ZDRTypography.control)
                        .frame(
                            minWidth: dynamicTypeSize.isAccessibilitySize ? nil : 88,
                            maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil,
                            minHeight: 52
                        )
                }
                .zdrSecondaryGlassButton()
                .disabled(isBusy)
                .accessibilityIdentifier("approval.denyButton")

                let holdButton = HoldToConfirmCapsule(
                    title: (challenge.riskTier == .critical || coordinator.requireBiometricsForHighRisk)
                        ? "Verify and hold"
                        : "Hold to allow",
                    holdingTitle: "Keep holding",
                    completedTitle: "Allowed",
                    holdDurationMs: max(holdMs, 900),
                    clockHeadroomMs: 60,
                    isDestructive: true,
                    isDisabled: isBusy,
                    systemImage: (challenge.riskTier == .critical || coordinator.requireBiometricsForHighRisk) ? "faceid" : nil,
                    resetTrigger: holdResetToken,
                    onComplete: handleAllowOnceApproval
                )
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("approval.holdToAllowButton")

                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: ZDRSpacing.xs) {
                        holdButton
                        denyButton
                    }
                } else {
                    HStack(spacing: ZDRSpacing.sm) {
                        denyButton
                        holdButton
                    }
                }
            } else {
                let denyButton = Button(action: handleDenyApproval) {
                    Text("Deny")
                        .font(ZDRTypography.control)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .zdrSecondaryGlassButton()
                .disabled(isBusy)
                .accessibilityIdentifier("approval.denyButton")

                let allowOnceButton = Button(action: handleAllowOnceApproval) {
                    Text(isBusy ? "Submitting" : "Allow once")
                        .font(ZDRTypography.control)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .zdrPrimaryGlassButton()
                .disabled(isBusy)
                .accessibilityIdentifier("approval.allowOnceButton")

                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: ZDRSpacing.xs) {
                        allowOnceButton
                        denyButton
                        if allowsSessionRuleGrant(for: challenge) {
                            sessionRuleMenu(for: challenge, isBusy: isBusy, expandedLabel: true)
                        }
                    }
                } else {
                    HStack(spacing: ZDRSpacing.sm) {
                        denyButton
                        allowOnceButton
                        if allowsSessionRuleGrant(for: challenge) {
                            sessionRuleMenu(for: challenge, isBusy: isBusy, expandedLabel: false)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func sessionRuleMenu(
        for challenge: ApprovalChallenge,
        isBusy: Bool,
        expandedLabel: Bool
    ) -> some View {
        Menu {
            sessionRuleMenuContent(for: challenge)
        } label: {
            if expandedLabel {
                Label("More approval options", systemImage: "ellipsis.circle")
                    .font(ZDRTypography.control)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .contentShape(Capsule())
            } else {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.medium))
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .frame(width: 50, height: 50)
                    .contentShape(Circle())
            }
        }
        .modifier(SessionRuleMenuChromeModifier(expandedLabel: expandedLabel))
        .disabled(isBusy)
        .accessibilityLabel(Text("More approval options"))
    }

    nonisolated static func isShellTool(_ toolName: String) -> Bool {
        let normalized = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let shellTools: Set<String> = ["bash", "shell", "exec", "microvm_exec", "run_command"]
        return shellTools.contains(normalized)
    }

    nonisolated static func formattedCommandText(_ command: String, toolName: String) -> String {
        isShellTool(toolName) ? "$ \(command)" : command
    }

    func allowsToolOnlyRuleGrant(for challenge: ApprovalChallenge) -> Bool {
        guard challenge.allowsSessionRuleGrant(isCloudSandbox: isCloudSandbox),
              challenge.riskTier < .high else { return false }
        return !ApprovalRuleGrant.isForbiddenToolOnlyName(challenge.toolName)
    }

    func suggestedCommandPrefixGrant(for challenge: ApprovalChallenge) -> String? {
        guard challenge.allowsSessionRuleGrant(isCloudSandbox: isCloudSandbox),
              challenge.riskTier < .high,
              Self.isShellTool(challenge.toolName) else {
            return nil
        }
        return ApprovalRuleGrant.suggestedSafeCommandPrefix(for: challenge.commandPreview)
    }

    func allowsSessionRuleGrant(for challenge: ApprovalChallenge) -> Bool {
        guard challenge.allowsSessionRuleGrant(isCloudSandbox: isCloudSandbox) else { return false }
        return allowsToolOnlyRuleGrant(for: challenge) || suggestedCommandPrefixGrant(for: challenge) != nil
    }

    func grantSessionRule(_ grant: ApprovalRuleGrant) {
        Task {
            await coordinator.resolvePendingApproval(decision: .allowWithRule, ruleGrant: grant)
        }
    }

    private func settledStrip(systemImage: String, label: String, color: Color) -> some View {
        HStack(spacing: ZDRSpacing.xs) {
            Image(systemName: systemImage)
                .font(.body.weight(.medium))
            Text(label)
                .font(ZDRTypography.control)
        }
        .foregroundStyle(color)
        .frame(maxWidth: .infinity, minHeight: 50)
        .zdrGlassChrome(in: Capsule(), interactive: false)
    }

    func remainingSeconds(for challenge: ApprovalChallenge, at date: Date) -> Int {
        challenge.remainingSeconds(at: date)
    }

    func formatRemaining(_ seconds: Int) -> String {
        if seconds <= 0 { return "Expired" }
        let m = seconds / 60
        let s = seconds % 60
        return String(format: "%02d:%02d remaining", m, s)
    }

    func abbreviateHome(_ path: String) -> String {
        if path.hasPrefix("/Users/") {
            let comps = path.split(separator: "/", omittingEmptySubsequences: true)
            if comps.count >= 2 {
                let tail = comps.dropFirst(2).joined(separator: "/")
                return tail.isEmpty ? "~" : "~/\(tail)"
            }
        }
        return path
    }
}

private struct SessionRuleMenuChromeModifier: ViewModifier {
    let expandedLabel: Bool

    func body(content: Content) -> some View {
        if expandedLabel {
            content.zdrGlassChrome(in: Capsule(), interactive: true)
        } else {
            content.zdrGlassChrome(in: Circle(), interactive: true)
        }
    }
}

/// Isolated 1 Hz countdown leaf (`P1.5`) so ticking expiry seconds never re-renders
/// `ApprovalSheetView`'s `ScrollView`, `GlassEffectContainer`, or `HoldToConfirmCapsule`.
private struct ApprovalExpiryCountdownLeaf: View {
    let challenge: ApprovalChallenge
    let isPaused: Bool
    let formatRemaining: (Int) -> String

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0, paused: isPaused || scenePhase != .active || ZDRMotion.isAnimationsDisabledForTesting)) { context in
            let remaining = challenge.remainingSeconds(at: context.date)
            Text(formatRemaining(remaining))
                .font(ZDRTypography.metadata.monospacedDigit())
                .foregroundStyle(remaining <= 60 ? ZDRColor.warning : ZDRColor.inkPrimary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
        }
    }
}
