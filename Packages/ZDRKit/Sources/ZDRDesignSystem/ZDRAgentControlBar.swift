import SwiftUI

// MARK: - Agent Control Value Types

/// Execution mode displayed and toggled inside `ZDRAgentControlBar`.
public enum ZDRAgentExecutionMode: String, Equatable, Hashable, Sendable, CaseIterable {
    case build
    case plan

    public var displayName: String {
        switch self {
        case .build: "Build"
        case .plan: "Plan"
        }
    }

    public var systemImage: String {
        switch self {
        case .build: "hammer"
        case .plan: "list.bullet.clipboard"
        }
    }
}

/// Permission mode displayed and toggled inside `ZDRAgentControlBar`.
public enum ZDRAgentPermissionMode: String, Equatable, Hashable, Sendable, CaseIterable {
    case readOnly
    case workspaceWrite

    public var displayName: String {
        switch self {
        case .readOnly: "Read only"
        case .workspaceWrite: "Workspace write"
        }
    }

    public var systemImage: String {
        switch self {
        case .readOnly: "lock"
        case .workspaceWrite: "pencil.line"
        }
    }
}

/// Lifecycle state for a hosted Cloud Sandbox shown in `ZDRAgentControlBar`.
public enum ZDRCloudSandboxState: Equatable, Hashable, Sendable {
    case creating
    case starting
    case running
    case suspending
    case suspended
    case resuming
    case stopping
    case stopped
    case snapshotting
    case forking
    case resizing
    case deleting
    case failed(String?)

    /// Maps a backend sandbox state string onto a typed `ZDRCloudSandboxState`.
    public init(rawState: String, errorMessage: String? = nil) {
        switch rawState.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "creating", "provisioning":
            self = .creating
        case "starting":
            self = .starting
        case "running":
            self = .running
        case "suspending":
            self = .suspending
        case "suspended":
            self = .suspended
        case "resuming":
            self = .resuming
        case "stopping":
            self = .stopping
        case "stopped", "deleted":
            self = .stopped
        case "snapshotting":
            self = .snapshotting
        case "forking":
            self = .forking
        case "resizing":
            self = .resizing
        case "deleting":
            self = .deleting
        case "failed", "error":
            self = .failed(errorMessage)
        default:
            self = .stopped
        }
    }

    public var statusLabel: String {
        switch self {
        case .creating: "Creating"
        case .starting: "Starting"
        case .running: "Running"
        case .suspending: "Suspending"
        case .suspended: "Suspended"
        case .resuming: "Resuming"
        case .stopping: "Stopping"
        case .stopped: "Stopped"
        case .snapshotting: "Snapshotting"
        case .forking: "Forking"
        case .resizing: "Resizing"
        case .deleting: "Deleting"
        case .failed: "Failed"
        }
    }

    public var displayLabel: String {
        statusLabel
    }

    public var statusSymbol: String {
        switch self {
        case .running: "checkmark.circle.fill"
        case .suspended: "pause.circle.fill"
        case .stopped: "stop.circle"
        case .failed: "exclamationmark.triangle.fill"
        case .creating, .starting, .suspending, .resuming, .stopping,
             .snapshotting, .forking, .resizing, .deleting:
            "circle.dotted"
        }
    }

    public var isTransitioning: Bool {
        switch self {
        case .creating, .starting, .suspending, .resuming, .stopping,
             .snapshotting, .forking, .resizing, .deleting:
            true
        case .running, .suspended, .stopped, .failed:
            false
        }
    }

    public var lifecycleActionLabel: String? {
        switch self {
        case .running: "Suspend"
        case .suspended: "Resume"
        case .stopped, .failed: "Start"
        case .creating, .starting, .suspending, .resuming, .stopping,
             .snapshotting, .forking, .resizing, .deleting:
            nil
        }
    }

    public var lifecycleActionSymbol: String? {
        switch self {
        case .running: "pause.fill"
        case .suspended, .stopped: "play.fill"
        case .failed: "arrow.clockwise"
        case .creating, .starting, .suspending, .resuming, .stopping,
             .snapshotting, .forking, .resizing, .deleting:
            nil
        }
    }

    public var badgeTone: ZDRStatusTone {
        switch self {
        case .running: .positive
        case .suspended: .warning
        case .failed: .danger
        case .stopped, .creating, .starting, .suspending, .resuming, .stopping,
             .snapshotting, .forking, .resizing, .deleting:
            .neutral
        }
    }

    public var badgeTint: Color {
        badgeTone.foreground
    }

    internal var tone: ZDRStatusTone {
        badgeTone
    }
}

/// Active environment context rendered on the leading side of `ZDRAgentControlBar`.
public enum ZDRAgentControlContext: Equatable, Hashable, Sendable {
    case pairedComputer(workspacePath: String, gitBranch: String?, isGitDirty: Bool)
    case cloudSandbox(name: String, state: ZDRCloudSandboxState)
}

// MARK: - Layer-1 Opaque Agent Control Bar

/// Compact, adaptive Layer-1 opaque hairline bar (`ZDRColor.surface` on `ZDRColor.canvas`)
/// surfacing remote workspace context or Cloud Sandbox management and lifecycle controls,
/// 1-tap `Build / Plan` and `Read only / Workspace write` menus, and session changes.
/// Zero glass, zero gradients.
public struct ZDRAgentControlBar: View {
    public let context: ZDRAgentControlContext
    public let executionMode: ZDRAgentExecutionMode
    public let permissionMode: ZDRAgentPermissionMode
    public let changedFilesCount: Int
    public let checkpointsCount: Int
    public let onSelectExecutionMode: ((ZDRAgentExecutionMode) -> Void)?
    public let onSelectPermissionMode: ((ZDRAgentPermissionMode) -> Void)?
    public let onTapChanges: (() -> Void)?
    public let onToggleSandboxLifecycle: (() -> Void)?
    public let onPrimaryAction: (() -> Void)?
    public let onSecondaryStopAction: (() -> Void)?
    public let onManageSandbox: (() -> Void)?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled
    @State private var selectionTick = 0

    public init(
        context: ZDRAgentControlContext,
        executionMode: ZDRAgentExecutionMode = .build,
        permissionMode: ZDRAgentPermissionMode = .workspaceWrite,
        changedFilesCount: Int = 0,
        checkpointsCount: Int = 0,
        onSelectExecutionMode: ((ZDRAgentExecutionMode) -> Void)? = nil,
        onSelectPermissionMode: ((ZDRAgentPermissionMode) -> Void)? = nil,
        onTapChanges: (() -> Void)? = nil,
        onToggleSandboxLifecycle: (() -> Void)? = nil,
        onPrimaryAction: (() -> Void)? = nil,
        onSecondaryStopAction: (() -> Void)? = nil,
        onManageSandbox: (() -> Void)? = nil
    ) {
        self.context = context
        self.executionMode = executionMode
        self.permissionMode = permissionMode
        self.changedFilesCount = max(0, changedFilesCount)
        self.checkpointsCount = max(0, checkpointsCount)
        self.onSelectExecutionMode = onSelectExecutionMode
        self.onSelectPermissionMode = onSelectPermissionMode
        self.onTapChanges = onTapChanges
        self.onToggleSandboxLifecycle = onToggleSandboxLifecycle
        self.onPrimaryAction = onPrimaryAction
        self.onSecondaryStopAction = onSecondaryStopAction
        self.onManageSandbox = onManageSandbox
    }

    public nonisolated static func effectivePermissionMode(
        executionMode: ZDRAgentExecutionMode,
        permissionMode: ZDRAgentPermissionMode
    ) -> ZDRAgentPermissionMode {
        executionMode == .plan ? .readOnly : permissionMode
    }

    public nonisolated static func compactWorkspacePath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "~" }
        if trimmed.hasPrefix("~/") || trimmed == "~" {
            return trimmed
        }
        for homePrefix in ["/Users/", "/home/"] where trimmed.hasPrefix(homePrefix) {
            let afterPrefix = trimmed.dropFirst(homePrefix.count)
            if let slashIdx = afterPrefix.firstIndex(of: "/") {
                let remainder = afterPrefix[slashIdx...]
                return remainder == "/" ? "~" : "~\(remainder)"
            }
            return "~"
        }
        return trimmed
    }

    public nonisolated static func changesButtonTitle(
        changedFilesCount: Int,
        checkpointsCount: Int
    ) -> String? {
        if changedFilesCount > 0 {
            return "Changes (\(changedFilesCount))"
        }
        if checkpointsCount > 0 {
            return "Checkpoints (\(checkpointsCount))"
        }
        return nil
    }

    private var displayedPermissionMode: ZDRAgentPermissionMode {
        Self.effectivePermissionMode(executionMode: executionMode, permissionMode: permissionMode)
    }

    private var changesLabel: String? {
        Self.changesButtonTitle(
            changedFilesCount: changedFilesCount,
            checkpointsCount: checkpointsCount
        )
    }

    private var effectivePrimarySandboxAction: (() -> Void)? {
        onPrimaryAction ?? onToggleSandboxLifecycle
    }

    private var usesStackedLayout: Bool {
        hasTrailingControls
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: ZDRRadius.tool, style: .continuous)

        Group {
            if usesStackedLayout {
                VStack(alignment: .leading, spacing: 0) {
                    contextCluster
                        .padding(.horizontal, ZDRSpacing.sm)
                        .padding(.vertical, 6)

                    ZDRHairlineDivider()

                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: ZDRSpacing.xxs) {
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: ZDRSpacing.xs) {
                                    if let onSelectExecutionMode {
                                        executionModeMenu(onSelect: onSelectExecutionMode)
                                    }
                                    if let onSelectPermissionMode {
                                        permissionModeMenu(onSelect: onSelectPermissionMode)
                                    }
                                }
                                .fixedSize(horizontal: true, vertical: false)

                                VStack(alignment: .leading, spacing: ZDRSpacing.xxs) {
                                    if let onSelectExecutionMode {
                                        executionModeMenu(onSelect: onSelectExecutionMode)
                                    }
                                    if let onSelectPermissionMode {
                                        permissionModeMenu(onSelect: onSelectPermissionMode)
                                    }
                                }
                            }
                            .padding(.horizontal, ZDRSpacing.sm)
                            .padding(.vertical, 2)

                            if let changesLabel, let onTapChanges {
                                changesButton(title: changesLabel, action: onTapChanges)
                                    .padding(.horizontal, ZDRSpacing.sm)
                                    .padding(.bottom, 4)
                            }
                        }
                    } else {
                        HStack(spacing: ZDRSpacing.xs) {
                            if let onSelectExecutionMode {
                                executionModeMenu(onSelect: onSelectExecutionMode)
                            }
                            if let onSelectPermissionMode {
                                permissionModeMenu(onSelect: onSelectPermissionMode)
                            }
                            Spacer(minLength: 4)
                            if let changesLabel, let onTapChanges {
                                changesButton(title: changesLabel, action: onTapChanges)
                            }
                        }
                        .padding(.horizontal, ZDRSpacing.sm)
                    }
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    contextCluster
                        .padding(.horizontal, ZDRSpacing.sm)
                }
                .scrollEdgeEffectStyle(.soft, for: .horizontal)
                .frame(minHeight: ZDRSpacing.minTouchTarget)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(ZDRColor.surface, in: shape)
        .clipShape(shape)
        .zdrHairlineBorder(in: shape)
        .zdrSensoryFeedback(.selection, trigger: selectionTick, enabled: hapticsEnabled)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent.controlBar")
    }

    private var hasTrailingControls: Bool {
        onSelectExecutionMode != nil
            || onSelectPermissionMode != nil
            || (changesLabel != nil && onTapChanges != nil)
    }

    @ViewBuilder
    private var contextCluster: some View {
        switch context {
        case let .pairedComputer(workspacePath, gitBranch, isGitDirty):
            pairedComputerCluster(
                workspacePath: workspacePath,
                gitBranch: gitBranch,
                isGitDirty: isGitDirty
            )

        case let .cloudSandbox(name, state):
            cloudSandboxCluster(name: name, state: state)
        }
    }

    private func pairedComputerCluster(
        workspacePath: String,
        gitBranch: String?,
        isGitDirty: Bool
    ) -> some View {
        let compactPath = Self.compactWorkspacePath(workspacePath)
        let cleanBranch = gitBranch?.trimmingCharacters(in: .whitespacesAndNewlines)

        let pathView = HStack(spacing: ZDRSpacing.xxs) {
            Image(systemName: "folder")
                .font(.caption.weight(.medium))
                .foregroundStyle(ZDRColor.inkTertiary)
                .accessibilityHidden(true)
            Text(compactPath)
                .font(ZDRTypography.micro.monospaced())
                .foregroundStyle(ZDRColor.inkPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }

        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 3) {
                    pathView
                    if let cleanBranch, !cleanBranch.isEmpty {
                        branchLabel(cleanBranch, isGitDirty: isGitDirty)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: ZDRSpacing.xs) {
                    pathView
                    if usesStackedLayout {
                        Spacer(minLength: ZDRSpacing.xs)
                    }
                    if let cleanBranch, !cleanBranch.isEmpty {
                        branchLabel(cleanBranch, isGitDirty: isGitDirty)
                    }
                }
                .frame(maxWidth: usesStackedLayout ? .infinity : nil, alignment: .leading)
            }
        }
        .frame(minHeight: usesStackedLayout ? 24 : ZDRSpacing.minTouchTarget)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(pairedComputerAccessibilityLabel(
            path: compactPath,
            branch: cleanBranch,
            isDirty: isGitDirty
        )))
    }

    private func branchLabel(_ branch: String, isGitDirty: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.triangle.branch")
                .font(.caption2.weight(.medium))
                .foregroundStyle(ZDRColor.inkTertiary)
                .accessibilityHidden(true)
            Text(branch)
                .font(ZDRTypography.micro.monospaced())
                .foregroundStyle(ZDRColor.inkSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if isGitDirty {
                Circle()
                    .fill(ZDRColor.warning)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
            }
        }
    }

    private func pairedComputerAccessibilityLabel(
        path: String,
        branch: String?,
        isDirty: Bool
    ) -> String {
        var parts = ["Workspace \(path)"]
        if let branch, !branch.isEmpty {
            parts.append("branch \(branch)")
            if isDirty {
                parts.append("uncommitted changes")
            }
        }
        return parts.joined(separator: ", ")
    }

    private func cloudSandboxCluster(name: String, state: ZDRCloudSandboxState) -> some View {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)

        return Group {
            if usesStackedLayout && dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                    sandboxIdentityControl(name: trimmedName, state: state)
                    if let primaryAction = effectivePrimarySandboxAction {
                        sandboxLifecycleControl(
                            state: state,
                            primaryAction: primaryAction,
                            secondaryStopAction: onSecondaryStopAction
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: ZDRSpacing.xs) {
                    sandboxIdentityControl(name: trimmedName, state: state)

                    if usesStackedLayout {
                        Spacer(minLength: ZDRSpacing.xs)
                    }

                    if let primaryAction = effectivePrimarySandboxAction {
                        sandboxLifecycleControl(
                            state: state,
                            primaryAction: primaryAction,
                            secondaryStopAction: onSecondaryStopAction
                        )
                    }
                }
                .frame(maxWidth: usesStackedLayout ? .infinity : nil, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private func sandboxIdentityControl(name: String, state: ZDRCloudSandboxState) -> some View {
        let identityRow = HStack(spacing: ZDRSpacing.xs) {
            HStack(spacing: 4) {
                if state.isTransitioning {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(state.tone.foreground)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: state.statusSymbol)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(state.tone.foreground)
                        .accessibilityHidden(true)
                }
                Text(state.statusLabel)
                    .font(ZDRTypography.micro.weight(.medium))
                    .foregroundStyle(state.tone.foreground)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, ZDRSpacing.xs)
            .padding(.vertical, 4)
            .background(state.tone.background, in: Capsule())
            .zdrHairlineBorder(in: Capsule(), color: state.tone.border, strongColor: state.tone.foreground)

            if !name.isEmpty {
                Text(name)
                    .font(ZDRTypography.micro.monospaced())
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else if onManageSandbox != nil {
                Text("Manage")
                    .font(ZDRTypography.micro.weight(.medium))
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .lineLimit(1)
            }

            if onManageSandbox != nil {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(ZDRColor.inkTertiary)
                    .accessibilityHidden(true)
            }
        }

        if onManageSandbox != nil {
            let labelText = name.isEmpty
                ? "Manage cloud sandbox, \(state.statusLabel)"
                : "Manage cloud sandbox \(name), \(state.statusLabel)"
            Button(action: performManageSandbox) {
                identityRow
                    .frame(minHeight: ZDRSpacing.minTouchTarget, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ZDRPressScaleButtonStyle())
            .accessibilityIdentifier("agent.sandboxManageButton")
            .accessibilityLabel(Text(labelText))
            .accessibilityHint(Text("Double tap to inspect and manage cloud sandbox."))
        } else {
            identityRow
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text(
                    name.isEmpty
                        ? "Cloud sandbox \(state.statusLabel)"
                        : "Cloud sandbox \(name), \(state.statusLabel)"
                ))
        }
    }

    @ViewBuilder
    private func sandboxLifecycleControl(
        state: ZDRCloudSandboxState,
        primaryAction: @escaping () -> Void,
        secondaryStopAction: (() -> Void)?
    ) -> some View {
        if state.isTransitioning {
            Button {} label: {
                chipChrome(
                    systemImage: nil,
                    label: state.statusLabel,
                    foreground: ZDRColor.inkSecondary,
                    background: ZDRColor.surfaceElevated,
                    borderColor: ZDRColor.hairline,
                    showMenuIndicator: false,
                    showProgress: true
                )
            }
            .buttonStyle(.plain)
            .disabled(true)
            .accessibilityIdentifier("agent.sandboxLifecycleButton")
            .accessibilityLabel(Text(state.statusLabel))
        } else if state == .running, let secondaryStopAction {
            Menu {
                Button(action: { triggerAction(primaryAction) }) {
                    Label("Suspend", systemImage: "pause.fill")
                }

                Button(role: .destructive, action: { triggerAction(secondaryStopAction) }) {
                    Label("Stop", systemImage: "stop.fill")
                }
            } label: {
                chipChrome(
                    systemImage: state.lifecycleActionSymbol,
                    label: state.lifecycleActionLabel ?? "Suspend",
                    foreground: ZDRColor.inkPrimary,
                    background: ZDRColor.surfaceElevated,
                    borderColor: ZDRColor.hairlineStrong,
                    showMenuIndicator: true
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("agent.sandboxLifecycleButton")
            .accessibilityLabel(Text("Cloud sandbox lifecycle actions"))
        } else {
            let label = state.lifecycleActionLabel ?? state.statusLabel
            let symbol = state.lifecycleActionSymbol
            let isSubtleAction = state == .running
            Button(action: { triggerAction(primaryAction) }) {
                chipChrome(
                    systemImage: symbol,
                    label: label,
                    foreground: isSubtleAction ? ZDRColor.inkPrimary : ZDRColor.primaryActionInk,
                    background: isSubtleAction ? ZDRColor.surfaceElevated : ZDRColor.primaryActionFill,
                    borderColor: isSubtleAction ? ZDRColor.hairlineStrong : ZDRColor.primaryActionFill,
                    showMenuIndicator: false
                )
            }
            .buttonStyle(ZDRPressScaleButtonStyle())
            .accessibilityIdentifier("agent.sandboxLifecycleButton")
            .accessibilityLabel(Text("\(label) cloud sandbox"))
        }
    }

    internal struct ExecutionModeMenuOption: Identifiable, Equatable, Sendable {
        var id: ZDRAgentExecutionMode { mode }
        let mode: ZDRAgentExecutionMode
        let title: String
        let systemImage: String
    }

    internal struct PermissionModeMenuOption: Identifiable, Equatable, Sendable {
        var id: ZDRAgentPermissionMode { mode }
        let mode: ZDRAgentPermissionMode
        let title: String
        let systemImage: String
        let isEnabled: Bool
    }

    internal nonisolated static func executionModeMenuOptions(
        current: ZDRAgentExecutionMode
    ) -> [ExecutionModeMenuOption] {
        ZDRAgentExecutionMode.allCases.map { mode in
            ExecutionModeMenuOption(
                mode: mode,
                title: mode.displayName,
                systemImage: mode == current ? "checkmark" : mode.systemImage
            )
        }
    }

    internal nonisolated static func permissionModeMenuOptions(
        executionMode: ZDRAgentExecutionMode,
        permissionMode: ZDRAgentPermissionMode
    ) -> [PermissionModeMenuOption] {
        let effective = effectivePermissionMode(
            executionMode: executionMode,
            permissionMode: permissionMode
        )
        let lockedByPlan = executionMode == .plan
        return ZDRAgentPermissionMode.allCases.map { mode in
            let isLockedWrite = lockedByPlan && mode == .workspaceWrite
            return PermissionModeMenuOption(
                mode: mode,
                title: isLockedWrite ? "Workspace write (available in Build mode)" : mode.displayName,
                systemImage: mode == effective ? "checkmark" : mode.systemImage,
                isEnabled: !isLockedWrite
            )
        }
    }

    @ViewBuilder
    internal func executionModeMenuContent(
        onSelect: @escaping (ZDRAgentExecutionMode) -> Void
    ) -> some View {
        let options = Self.executionModeMenuOptions(current: executionMode)
        ForEach(options) { option in
            Button(action: { selectExecutionMode(option.mode, via: onSelect) }) {
                Label(option.title, systemImage: option.systemImage)
            }
        }
    }

    private func executionModeMenu(
        onSelect: @escaping (ZDRAgentExecutionMode) -> Void
    ) -> some View {
        let isPlan = executionMode == .plan
        return Menu {
            executionModeMenuContent(onSelect: onSelect)
        } label: {
            chipChrome(
                systemImage: executionMode.systemImage,
                label: executionMode.displayName,
                foreground: isPlan ? ZDRColor.brandAccentText : ZDRColor.inkPrimary,
                background: ZDRColor.surfaceElevated,
                borderColor: isPlan ? ZDRColor.brandAccent.opacity(0.50) : ZDRColor.hairline,
                showMenuIndicator: true
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("agent.modeMenu")
        .accessibilityLabel(Text("Execution mode, \(executionMode.displayName)"))
    }

    @ViewBuilder
    internal func permissionModeMenuContent(
        onSelect: @escaping (ZDRAgentPermissionMode) -> Void
    ) -> some View {
        let options = Self.permissionModeMenuOptions(
            executionMode: executionMode,
            permissionMode: permissionMode
        )
        ForEach(options) { option in
            Button(action: { selectPermissionMode(option.mode, via: onSelect) }) {
                Label(option.title, systemImage: option.systemImage)
            }
            .disabled(!option.isEnabled)
        }
    }

    private func permissionModeMenu(
        onSelect: @escaping (ZDRAgentPermissionMode) -> Void
    ) -> some View {
        let effective = displayedPermissionMode

        return Menu {
            permissionModeMenuContent(onSelect: onSelect)
        } label: {
            chipChrome(
                systemImage: effective.systemImage,
                label: effective.displayName,
                foreground: ZDRColor.inkPrimary,
                background: ZDRColor.surfaceElevated,
                borderColor: ZDRColor.hairline,
                showMenuIndicator: true
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("agent.permissionMenu")
        .accessibilityLabel(Text("Permission mode, \(effective.displayName)"))
    }

    private func changesButton(title: String, action: @escaping () -> Void) -> some View {
        Button(action: { triggerAction(action) }) {
            chipChrome(
                systemImage: "doc.text.magnifyingglass",
                label: title,
                foreground: ZDRColor.inkPrimary,
                background: ZDRColor.surfaceElevated,
                borderColor: ZDRColor.hairlineStrong,
                showMenuIndicator: false
            )
        }
        .buttonStyle(ZDRPressScaleButtonStyle())
        .accessibilityIdentifier("agent.changesButton")
        .accessibilityLabel(Text(title))
    }

    internal func triggerAction(_ action: () -> Void) {
        selectionTick += 1
        action()
    }

    internal func performManageSandbox() {
        guard let onManageSandbox else { return }
        triggerAction(onManageSandbox)
    }

    internal func selectExecutionMode(
        _ mode: ZDRAgentExecutionMode,
        via onSelect: (ZDRAgentExecutionMode) -> Void
    ) {
        selectionTick += 1
        onSelect(mode)
    }

    internal func selectPermissionMode(
        _ mode: ZDRAgentPermissionMode,
        via onSelect: (ZDRAgentPermissionMode) -> Void
    ) {
        selectionTick += 1
        onSelect(mode)
    }

    private func chipChrome(
        systemImage: String?,
        label: String,
        foreground: Color,
        background: Color,
        borderColor: Color,
        showMenuIndicator: Bool,
        showProgress: Bool = false
    ) -> some View {
        HStack(spacing: 4) {
            if showProgress {
                ProgressView()
                    .controlSize(.mini)
                    .tint(foreground)
                    .accessibilityHidden(true)
            } else if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.medium))
                    .accessibilityHidden(true)
            }

            Text(label)
                .font(ZDRTypography.micro.weight(.medium).monospacedDigit())
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            if showMenuIndicator {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(ZDRColor.inkTertiary)
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, ZDRSpacing.xs + 2)
        .frame(minHeight: 36)
        .background(background, in: Capsule())
        .zdrHairlineBorder(in: Capsule(), color: borderColor, strongColor: ZDRColor.hairlineStrong)
        .frame(minHeight: ZDRSpacing.minTouchTarget)
        .contentShape(Rectangle())
    }
}

// MARK: - Remote Workspace File Mention (@file) Engine & Bar

/// Descriptor for a remote workspace file or folder suggested when typing `@file` in the composer.
public struct ZDRWorkspaceFileItem: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let isDirectory: Bool
    public let sizeBytes: UInt64?

    public init(
        path: String,
        isDirectory: Bool = false,
        sizeBytes: UInt64? = nil
    ) {
        self.path = path
        self.isDirectory = isDirectory
        self.sizeBytes = sizeBytes
    }

    internal nonisolated static func trimLeadingAndTrailingSlashes(_ raw: String) -> Substring {
        let utf8 = raw.utf8
        var start = utf8.startIndex
        var end = utf8.endIndex
        while start < end && utf8[start] == 0x2F {
            start = utf8.index(after: start)
        }
        while end > start {
            let prev = utf8.index(before: end)
            if utf8[prev] == 0x2F {
                end = prev
            } else {
                break
            }
        }
        return raw[start..<end]
    }

    internal var fileNameSlice: Substring {
        let trimmed = Self.trimLeadingAndTrailingSlashes(path)
        guard !trimmed.isEmpty else { return path[...] }
        if let lastSlash = trimmed.utf8.lastIndex(of: 0x2F) {
            return trimmed[trimmed.utf8.index(after: lastSlash)...]
        }
        return trimmed
    }

    public var fileName: String {
        String(fileNameSlice)
    }

    public var directoryPath: String? {
        let trimmed = Self.trimLeadingAndTrailingSlashes(path)
        guard let lastSlash = trimmed.utf8.lastIndex(of: 0x2F) else { return nil }
        return String(trimmed[..<lastSlash])
    }

    public var fileExtension: String {
        guard !isDirectory else { return "" }
        let name = fileName
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else {
            return ""
        }
        let ext = String(name[name.index(after: dot)...])
        return ext.lowercased()
    }

    public var systemImage: String {
        if isDirectory {
            return "folder"
        }
        switch fileExtension {
        case "swift":
            return "swift"
        case "rs", "ts", "tsx", "js", "jsx", "mjs", "cjs", "py", "go", "c", "cc", "cpp", "h", "hpp", "m", "mm", "java", "kt", "rb", "sh", "zsh", "bash":
            return "chevron.left.forwardslash.chevron.right"
        case "md", "markdown", "txt", "rst":
            return "doc.text"
        case "json", "yaml", "yml", "toml", "plist", "xml":
            return "curlybraces"
        case "png", "jpg", "jpeg", "gif", "webp", "svg", "heic", "pdf":
            return "photo"
        case "lock", "sum":
            return "lock.doc"
        default:
            return "doc"
        }
    }
}

/// Pure, deterministic `@file` draft query extractor, ranker, and replacement helper.
public enum ZDRWorkspaceFileMatcher: Sendable {
    /// Extracts the active `@query` token at the end of `draft`, or returns `nil`
    /// when the cursor is not currently inside a leading or whitespace-delimited `@` mention.
    public static func activeQuery(in draft: String) -> String? {
        guard let tokenStart = activeMentionTokenStart(in: draft) else {
            return nil
        }
        let afterAt = draft.index(after: tokenStart)
        let query = String(draft[afterAt..<draft.endIndex])
        guard !query.contains("@") else { return nil }
        return query
    }

    /// Filters and ranks workspace files prioritizing filename prefix matches over
    /// path prefix, filename substring, and path substring matches.
    public static func filter(
        query: String,
        files: [ZDRWorkspaceFileItem],
        limit: Int = 6
    ) -> [ZDRWorkspaceFileItem] {
        guard limit > 0, !files.isEmpty else { return [] }
        let normalizedQuery = normalizedPathSlice(query).lowercased()

        if normalizedQuery.isEmpty {
            return Array(files.prefix(limit))
        }

        var fileNamePrefixMatches: [ZDRWorkspaceFileItem] = []
        var pathPrefixMatches: [ZDRWorkspaceFileItem] = []
        var fileNameSubstringMatches: [ZDRWorkspaceFileItem] = []
        var pathSubstringMatches: [ZDRWorkspaceFileItem] = []
        fileNamePrefixMatches.reserveCapacity(min(limit, files.count))

        let isASCIIQuery = normalizedQuery.utf8.allSatisfy { $0 < 0x80 }
        let asciiNeedle = isASCIIQuery ? Array(normalizedQuery.utf8) : []

        for file in files {
            let nameSlice = file.fileNameSlice
            let nameMatchesPrefix: Bool
            if isASCIIQuery {
                nameMatchesPrefix = matchesASCIIPrefix(nameSlice, lowercasedASCIIQuery: asciiNeedle)
            } else {
                nameMatchesPrefix = nameSlice.lowercased().hasPrefix(normalizedQuery)
            }

            if nameMatchesPrefix {
                fileNamePrefixMatches.append(file)
                if fileNamePrefixMatches.count >= limit {
                    return fileNamePrefixMatches
                }
                continue
            }

            let prefixTotal = fileNamePrefixMatches.count + pathPrefixMatches.count
            guard prefixTotal < limit else {
                continue
            }
            let needNameSubstring = prefixTotal + fileNameSubstringMatches.count < limit
            let needPathSubstring = needNameSubstring
                && (prefixTotal + fileNameSubstringMatches.count + pathSubstringMatches.count < limit)

            let pathSlice = normalizedPathSlice(file.path)
            if isASCIIQuery {
                if matchesASCIIPrefix(pathSlice, lowercasedASCIIQuery: asciiNeedle) {
                    pathPrefixMatches.append(file)
                } else if needNameSubstring && containsASCIISubstring(nameSlice, lowercasedASCIIQuery: asciiNeedle) {
                    fileNameSubstringMatches.append(file)
                } else if needPathSubstring && containsASCIISubstring(pathSlice, lowercasedASCIIQuery: asciiNeedle) {
                    pathSubstringMatches.append(file)
                }
            } else {
                let lowerPath = pathSlice.lowercased()
                if lowerPath.hasPrefix(normalizedQuery) {
                    pathPrefixMatches.append(file)
                } else if needNameSubstring && nameSlice.lowercased().contains(normalizedQuery) {
                    fileNameSubstringMatches.append(file)
                } else if needPathSubstring && lowerPath.contains(normalizedQuery) {
                    pathSubstringMatches.append(file)
                }
            }
        }

        var ordered: [ZDRWorkspaceFileItem] = []
        ordered.reserveCapacity(limit)
        for bucket in [fileNamePrefixMatches, pathPrefixMatches, fileNameSubstringMatches, pathSubstringMatches] {
            let remaining = limit - ordered.count
            guard remaining > 0 else { break }
            ordered.append(contentsOf: bucket.prefix(remaining))
        }
        return ordered
    }

    /// Cleanly replaces the trailing `@query` token in `draft` with `@<path> `.
    public static func applyingSelection(_ path: String, to draft: String) -> String {
        let cleanPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanPath.isEmpty else { return draft }

        if let tokenStart = activeMentionTokenStart(in: draft) {
            let prefix = draft[..<tokenStart]
            return "\(prefix)@\(cleanPath) "
        }

        if draft.isEmpty {
            return "@\(cleanPath) "
        }
        if let last = draft.last, last.isWhitespace || last.isNewline {
            return "\(draft)@\(cleanPath) "
        }
        return "\(draft) @\(cleanPath) "
    }

    private static func activeMentionTokenStart(in draft: String) -> String.Index? {
        guard !draft.isEmpty else { return nil }
        if let last = draft.last, last.isWhitespace || last.isNewline {
            return nil
        }

        var idx = draft.endIndex
        while idx > draft.startIndex {
            let prev = draft.index(before: idx)
            let ch = draft[prev]
            if ch.isWhitespace || ch.isNewline {
                break
            }
            idx = prev
        }

        guard idx < draft.endIndex, draft[idx] == "@" else {
            return nil
        }
        return idx
    }

    private static func normalizedPathSlice(_ raw: String) -> Substring {
        var slice = raw[...]
        while let first = slice.first, first.isWhitespace || first.isNewline {
            slice = slice.dropFirst()
        }
        while let last = slice.last, last.isWhitespace || last.isNewline {
            slice = slice.dropLast()
        }
        if slice.hasPrefix("./") {
            return slice.dropFirst(2)
        }
        if slice.hasPrefix("/") {
            return slice.dropFirst()
        }
        return slice
    }

    private static func asciiLowercased(_ byte: UInt8) -> UInt8 {
        (byte >= 0x41 && byte <= 0x5A) ? (byte &+ 32) : byte
    }

    private static func matchesASCIIPrefix(_ haystack: Substring, lowercasedASCIIQuery needle: [UInt8]) -> Bool {
        let utf8 = haystack.utf8
        guard utf8.count >= needle.count else { return false }
        var idx = utf8.startIndex
        for qByte in needle {
            if asciiLowercased(utf8[idx]) != qByte {
                return false
            }
            idx = utf8.index(after: idx)
        }
        return true
    }

    private static func containsASCIISubstring(_ haystack: Substring, lowercasedASCIIQuery needle: [UInt8]) -> Bool {
        let utf8 = haystack.utf8
        let needleCount = needle.count
        let hayCount = utf8.count
        guard hayCount >= needleCount else { return false }
        let firstByte = needle[0]
        let lastStartOffset = hayCount - needleCount
        var startIdx = utf8.startIndex
        for _ in 0...lastStartOffset {
            if asciiLowercased(utf8[startIdx]) == firstByte {
                var hIdx = utf8.index(after: startIdx)
                var matched = true
                for j in 1..<needleCount {
                    if asciiLowercased(utf8[hIdx]) != needle[j] {
                        matched = false
                        break
                    }
                    hIdx = utf8.index(after: hIdx)
                }
                if matched {
                    return true
                }
            }
            startIdx = utf8.index(after: startIdx)
        }
        return false
    }
}

/// Opaque elevated floating card (matching `ZDRSlashCommandBar`'s contrast-safe opaque style)
/// listing matched remote workspace files with extension SF Symbols and 44pt tap-to-insert rows.
public struct ZDRWorkspaceFileBar: View {
    public nonisolated static let defaultMaxVisibleRows: Int = 5

    public let files: [ZDRWorkspaceFileItem]
    public let maxVisibleRows: Int
    public let onSelect: (ZDRWorkspaceFileItem) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @State private var selectionTick = 0

    public init(
        files: [ZDRWorkspaceFileItem],
        maxVisibleRows: Int = defaultMaxVisibleRows,
        onSelect: @escaping (ZDRWorkspaceFileItem) -> Void
    ) {
        self.files = files
        self.maxVisibleRows = max(1, maxVisibleRows)
        self.onSelect = onSelect
    }

    public nonisolated static func rowAccessibilityLabel(for item: ZDRWorkspaceFileItem) -> String {
        if let dir = item.directoryPath, !dir.isEmpty {
            return "\(item.fileName), in \(dir)"
        }
        return item.fileName
    }

    public var body: some View {
        let visibleFiles = Array(files.prefix(maxVisibleRows))
        let shape = RoundedRectangle(cornerRadius: ZDRRadius.card, style: .continuous)

        if !visibleFiles.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(visibleFiles.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        ZDRHairlineDivider(leadingInset: 44)
                    }
                    fileRow(for: item)
                }
            }
            .background(ZDRColor.surfaceElevated, in: shape)
            .clipShape(shape)
            .zdrHairlineBorder(in: shape)
            .zdrSensoryFeedback(.selection, trigger: selectionTick, enabled: hapticsEnabled)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("composer.workspaceFileBar")
        }
    }

    private func fileRow(for item: ZDRWorkspaceFileItem) -> some View {
        Button(action: { performSelectFile(item) }) {
            HStack(spacing: ZDRSpacing.sm) {
                Image(systemName: item.systemImage)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .frame(width: 20, alignment: .center)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.fileName)
                        .font(ZDRTypography.inlineCode.weight(.medium))
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        .truncationMode(.middle)

                    if let dir = item.directoryPath, !dir.isEmpty {
                        Text(dir)
                            .font(ZDRTypography.metadata)
                            .foregroundStyle(ZDRColor.inkTertiary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                            .truncationMode(.head)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, ZDRSpacing.sm)
            .padding(.vertical, ZDRSpacing.xs)
            .frame(maxWidth: .infinity, minHeight: ZDRSpacing.minTouchTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(ZDRPressScaleButtonStyle(pressedScale: 0.99, pressedOpacity: 0.86))
        .accessibilityIdentifier("workspaceFile.\(item.id)")
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(Self.rowAccessibilityLabel(for: item)))
        .accessibilityHint(Text("Double tap to mention file."))
    }

    internal func performSelectFile(_ item: ZDRWorkspaceFileItem) {
        selectionTick += 1
        onSelect(item)
    }
}
