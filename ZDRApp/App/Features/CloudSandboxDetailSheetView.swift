import Observation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

// MARK: - Detail Overview ViewModel

@MainActor
@Observable
final class CloudSandboxDetailViewModel {
    let coordinator: HarnessCoordinator
    let boxID: String

    var operationError: String?
    var statusBannerMessage: String?
    var copiedHostname = false
    var showRenameSheet = false
    var showResizeSheet = false
    var deferredResizeTarget: CloudSandboxSize?
    var pendingResizeTarget: CloudSandboxSize?
    var showDeleteConfirmation = false
    var forkedBoxToSwitch: CloudSandboxSummary?
    var isForking = false
    var isDeleting = false
    var selectionTick = 0
    private var copiedHostnameResetTask: Task<Void, Never>?

    init(
        coordinator: HarnessCoordinator,
        boxID: String,
        initialOperationError: String? = nil,
        initialStatusBanner: String? = nil
    ) {
        self.coordinator = coordinator
        self.boxID = boxID
        self.operationError = initialOperationError
        self.statusBannerMessage = initialStatusBanner
    }

    var box: CloudSandboxSummary? {
        coordinator.cloudSandbox(forIdentifier: boxID)
    }

    func copyHostname(_ hostname: String, resetDelay: Duration = .milliseconds(1800)) {
        selectionTick += 1
        SafePasteboard.copySensitive(hostname)
        copiedHostname = true
        copiedHostnameResetTask?.cancel()
        copiedHostnameResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: resetDelay)
            guard !Task.isCancelled, let self else { return }
            self.copiedHostname = false
        }
    }

    func cancelCopyReset() {
        copiedHostnameResetTask?.cancel()
        copiedHostnameResetTask = nil
    }

    func queueResizeFromSheet(_ targetSize: CloudSandboxSize) {
        deferredResizeTarget = targetSize
        showResizeSheet = false
    }

    func handleResizeSheetDismissed() {
        guard let next = deferredResizeTarget else { return }
        deferredResizeTarget = nil
        pendingResizeTarget = next
    }

    func triggerLifecycle(action: CloudSandboxLifecycleAction) async {
        guard let box else { return }
        selectionTick += 1
        operationError = nil
        statusBannerMessage = nil
        let previousBannerID = coordinator.bannerError?.id
        await coordinator.performCloudSandboxLifecycle(identifier: box.id, action: action)
        if let newBanner = coordinator.bannerError,
           newBanner.id != previousBannerID,
           !newBanner.message.isEmpty {
            operationError = newBanner.message
        }
    }

    func applyPowerPatch(_ patch: CloudSandboxPatchRequest) async {
        guard let box else { return }
        selectionTick += 1
        operationError = nil
        do {
            _ = try await coordinator.patchCloudSandbox(identifier: box.id, patch: patch)
        } catch {
            operationError = error.localizedDescription
        }
    }

    func performResize(to targetSize: CloudSandboxSize) async {
        guard let box else { return }
        pendingResizeTarget = nil
        selectionTick += 1
        operationError = nil
        do {
            _ = try await coordinator.resizeCloudSandbox(identifier: box.id, size: targetSize)
            statusBannerMessage = "Upgraded to \(targetSize.displayName)."
        } catch {
            operationError = error.localizedDescription
        }
    }

    func performFork() async {
        guard let box, box.isRunning || box.isSuspended, !isForking else { return }
        selectionTick += 1
        isForking = true
        operationError = nil
        defer { isForking = false }
        do {
            let forked = try await coordinator.forkCloudSandbox(identifier: box.id)
            if let first = forked.first {
                forkedBoxToSwitch = first
            } else {
                statusBannerMessage = "Sandbox forked."
            }
        } catch {
            operationError = error.localizedDescription
        }
    }

    func performDelete() async -> Bool {
        guard let box, !isDeleting else { return false }
        isDeleting = true
        operationError = nil
        defer { isDeleting = false }
        let previousBannerID = coordinator.bannerError?.id
        do {
            try await coordinator.deleteCloudSandbox(identifier: box.id)
            return true
        } catch {
            if let newBanner = coordinator.bannerError,
               newBanner.id != previousBannerID,
               !newBanner.message.isEmpty {
                operationError = newBanner.message
            } else {
                operationError = error.localizedDescription
            }
            return false
        }
    }

    func switchToForkedSandbox(_ forked: CloudSandboxSummary) async {
        forkedBoxToSwitch = nil
        await coordinator.selectTarget(.cloudSandbox(id: forked.id, name: forked.name))
    }

    func dismissError() { operationError = nil }
    func dismissStatusBanner() { statusBannerMessage = nil }

    func refreshBox() async {
        guard !coordinator.isRunningQAScene, let box else { return }
        let previousBannerID = coordinator.bannerError?.id
        let refreshed = await coordinator.refreshCloudSandbox(identifier: box.id)
        if refreshed != nil {
            operationError = nil
        } else if let newBanner = coordinator.bannerError,
                  newBanner.id != previousBannerID,
                  !newBanner.message.isEmpty {
            // Pull-to-refresh failures used to be visible only on the canvas
            // behind the sheet. Surface the same message inside the detail view.
            operationError = newBanner.message
        }
    }

    func subscribeToLifecycleEvents() async {
        guard !coordinator.isRunningQAScene, coordinator.isCloudSignedIn else { return }
        let stream = coordinator.subscribeToCloudSandboxEvents(identifier: boxID)
        do {
            for try await _ in stream {
                if Task.isCancelled { break }
            }
        } catch {
            // Non-fatal: overview remains usable even if live event stream closes.
        }
    }
}

/// Dedicated Cloud Sandbox Manager (`List(.insetGrouped)` inside `NavigationStack`).
/// Subscribes to live non-waking SSE lifecycle events while open, presents state-aware
/// lifecycle controls, power settings, pushed tool/inspection screens, snapshots, ports,
/// network access rules, and sandbox management actions.
/// Strictly Layer-1 opaque (zero Liquid Glass on content, zero billing/purchase copy).
struct CloudSandboxDetailSheetView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.dismiss) private var dismiss
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @ScaledMetric(relativeTo: .body) private var iconColumnWidth: CGFloat = 24
    @State private var model: CloudSandboxDetailViewModel

    init(model: CloudSandboxDetailViewModel) {
        _model = State(initialValue: model)
    }

    init(
        coordinator: HarnessCoordinator,
        boxID: String,
        initialOperationError: String? = nil,
        initialStatusBanner: String? = nil
    ) {
        _model = State(
            initialValue: CloudSandboxDetailViewModel(
                coordinator: coordinator,
                boxID: boxID,
                initialOperationError: initialOperationError,
                initialStatusBanner: initialStatusBanner
            )
        )
    }

    private var groupedListBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    private var groupedRowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    var body: some View {
        let box = model.box

        NavigationStack {
            Group {
                if let box {
                    detailList(for: box)
                } else {
                    ContentUnavailableView(
                        "Sandbox unavailable",
                        systemImage: "cube",
                        description: Text("This cloud sandbox is no longer available on this account.")
                    )
                    .background(groupedListBackground)
                }
            }
            .navigationTitle(box?.name ?? "Cloud sandbox")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: handleClose) { Image(systemName: "xmark") }
                        .accessibilityLabel(Text("Close"))
                        .accessibilityIdentifier("sandbox.detail.closeButton")
                }
            }
            .sheet(isPresented: $model.showRenameSheet, content: renameSheetContent)
            .sheet(
                isPresented: $model.showResizeSheet,
                onDismiss: model.handleResizeSheetDismissed,
                content: resizeSheetContent
            )
            .confirmationDialog(
                "Upgrade sandbox size?",
                isPresented: Binding(
                    get: { model.pendingResizeTarget != nil },
                    set: { if !$0 { model.pendingResizeTarget = nil } }
                ),
                titleVisibility: .visible,
                presenting: model.pendingResizeTarget
            ) { targetSize in
                resizeConfirmationDialogActions(for: targetSize)
            } message: { targetSize in
                Text("Resizing to \(targetSize.displayName) (\(targetSize.specLabel)) restarts the sandbox and cannot be shrunk later.")
            }
            .confirmationDialog(
                "Delete sandbox?",
                isPresented: $model.showDeleteConfirmation,
                titleVisibility: .visible
            ) {
                deleteConfirmationDialogActions
            } message: {
                Text("This permanently deletes \(model.box?.name ?? "this sandbox") and its local disk contents.")
            }
            .alert(
                "Sandbox forked",
                isPresented: Binding(
                    get: { model.forkedBoxToSwitch != nil },
                    set: { if !$0 { model.forkedBoxToSwitch = nil } }
                ),
                presenting: model.forkedBoxToSwitch
            ) { forked in
                forkedAlertActions(for: forked)
            } message: { forked in
                Text("Created a copy named \(forked.name).")
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task(id: model.boxID) { await model.subscribeToLifecycleEvents() }
        .onDisappear { model.cancelCopyReset() }
        .zdrSensoryFeedback(.selection, trigger: model.selectionTick, enabled: hapticsEnabled)
    }

    @ViewBuilder
    internal func renameSheetContent() -> some View {
        if let box = model.box {
            SandboxRenameSheet(currentName: box.name) { try await handleRenameSave(boxID: box.id, newName: $0) }
        }
    }

    @ViewBuilder
    internal func resizeSheetContent() -> some View {
        if let box = model.box {
            SandboxUpgradeSizeSheet(currentBox: box, onSelectSize: model.queueResizeFromSheet)
        }
    }

    // MARK: - Overview List

    internal func handleClose() {
        dismiss()
    }

    internal func handleRenameSave(boxID: String, newName: String) async throws -> CloudSandboxSummary {
        try await model.coordinator.renameCloudSandbox(identifier: boxID, newName: newName)
    }

    internal func handleConfirmResize(to targetSize: CloudSandboxSize) {
        Task { await model.performResize(to: targetSize) }
    }

    internal func handleCancelResize() {
        model.pendingResizeTarget = nil
    }

    internal func handleConfirmDelete() {
        Task {
            if await model.performDelete() {
                dismiss()
            }
        }
    }

    internal func handleSwitchToForked(_ forked: CloudSandboxSummary) {
        Task {
            await model.switchToForkedSandbox(forked)
            dismiss()
        }
    }

    internal func handleKeepCurrentAfterFork() {
        model.forkedBoxToSwitch = nil
    }

    internal func handleTriggerLifecycle(_ action: CloudSandboxLifecycleAction) {
        Task { await model.triggerLifecycle(action: action) }
    }

    internal func handleSetKeepAwake(_ value: Bool) {
        Task { await model.applyPowerPatch(CloudSandboxPatchRequest(keepAwake: value)) }
    }

    internal func handleSetAutoSleepSeconds(_ seconds: Int) {
        Task { await model.applyPowerPatch(CloudSandboxPatchRequest(keepAwake: false, idleTimeout: .seconds(seconds))) }
    }

    internal func handleSetWakeOnStopped(_ value: Bool) {
        Task { await model.applyPowerPatch(CloudSandboxPatchRequest(wakeOnStopped: value)) }
    }

    internal func handleForkSandbox() {
        Task { await model.performFork() }
    }

    @ViewBuilder
    internal func resizeConfirmationDialogActions(for targetSize: CloudSandboxSize) -> some View {
        Button("Upgrade to \(targetSize.displayName) and restart") { handleConfirmResize(to: targetSize) }
        Button("Cancel", role: .cancel, action: handleCancelResize)
    }

    @ViewBuilder
    internal var deleteConfirmationDialogActions: some View {
        Button("Delete sandbox", role: .destructive, action: handleConfirmDelete)
        Button("Cancel", role: .cancel) {}
    }

    @ViewBuilder
    internal func forkedAlertActions(for forked: CloudSandboxSummary) -> some View {
        Button("Switch to \(forked.name)") { handleSwitchToForked(forked) }
        Button("Keep current", role: .cancel, action: handleKeepCurrentAfterFork)
    }

    private func detailList(for box: CloudSandboxSummary) -> some View {
        let typedState = ZDRCloudSandboxState(rawState: box.state, errorMessage: box.stopReason)

        return List {
            if let operationError = model.operationError, !operationError.isEmpty {
                Section {
                    ZDRSectionNotice(
                        systemImage: "exclamationmark.triangle",
                        message: operationError,
                        tone: .danger,
                        actionTitle: "Dismiss",
                        onAction: model.dismissError
                    )
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    .listRowBackground(Color.clear)
                }
            }

            if let statusBanner = model.statusBannerMessage, !statusBanner.isEmpty {
                Section {
                    ZDRSectionNotice(
                        systemImage: "checkmark.circle",
                        message: statusBanner,
                        tone: .positive,
                        actionTitle: "Dismiss",
                        onAction: model.dismissStatusBanner
                    )
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    .listRowBackground(Color.clear)
                }
            }

            statusAndLifecycleSection(box: box, state: typedState)
            powerSection(box: box)
            toolsAndInspectionSection(box: box)
            snapshotsAndNetworkingSection(box: box)
            manageSection(box: box)
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(ZDRSpacing.sm)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(groupedListBackground)
        .zdrSoftScrollEdge()
        .refreshable(action: model.refreshBox)
    }

    private func statusAndLifecycleSection(box: CloudSandboxSummary, state: ZDRCloudSandboxState) -> some View {
        let quietMetadata = Self.quietMetadataLine(for: box)
        let quietUsage = Self.quietUsageLine(for: box.usage)

        return Section {
            VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                        Text(box.name)
                            .font(.headline.monospaced())
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)

                        statusPill(for: state)
                    }
                } else {
                    HStack(alignment: .center, spacing: ZDRSpacing.xs) {
                        Text(box.name)
                            .font(.headline.monospaced())
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Spacer(minLength: ZDRSpacing.xs)

                        statusPill(for: state)
                    }
                }

                Text(box.detailSpecLine)
                    .font(.subheadline)
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let hostname = box.hostname, !hostname.isEmpty {
                    Button { model.copyHostname(hostname) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(hostname)
                                .font(.caption.monospaced())
                                .foregroundStyle(ZDRColor.inkTertiary)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                                .truncationMode(dynamicTypeSize.isAccessibilitySize ? .tail : .middle)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
                            Image(systemName: model.copiedHostname ? "checkmark" : "doc.on.doc")
                                .font(.caption2)
                                .foregroundStyle(model.copiedHostname ? ZDRColor.positive : ZDRColor.inkTertiary)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(model.copiedHostname ? "Copied hostname" : "Copy hostname \(hostname)"))
                }

                if let quietMetadata {
                    Text(quietMetadata)
                        .font(.caption)
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let quietUsage {
                    Text(quietUsage)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 4)
            .listRowBackground(groupedRowBackground)

            lifecycleControlRows(box: box, state: state)
        } header: {
            sectionHeader("Status and lifecycle")
        }
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    private func statusPill(for state: ZDRCloudSandboxState) -> some View {
        let pillStyle = Self.statusPillColors(for: state.badgeTone)

        return HStack(spacing: 5) {
            if state.isTransitioning {
                ProgressView()
                    .controlSize(.mini)
                    .tint(state.badgeTint)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: state.statusSymbol)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(state.badgeTint)
                    .accessibilityHidden(true)
            }

            Text(state.statusLabel)
                .font(.caption.weight(.semibold))
                .foregroundStyle(state.badgeTint)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(pillStyle.background, in: Capsule())
        .zdrHairlineBorder(in: Capsule(), color: pillStyle.border, strongColor: state.badgeTint)
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(1)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sandbox.detail.statusPill")
        .accessibilityLabel(Text("Status: \(state.statusLabel)"))
    }

    @ViewBuilder
    private func lifecycleControlRows(box: CloudSandboxSummary, state: ZDRCloudSandboxState) -> some View {
        if state.isTransitioning {
            HStack(spacing: ZDRSpacing.sm) {
                ProgressView().controlSize(.small)
                Text("\(state.statusLabel)...")
                    .font(.body)
                    .foregroundStyle(ZDRColor.inkSecondary)
            }
            .listRowBackground(groupedRowBackground)
            .accessibilityIdentifier("sandbox.detail.primaryAction")
        } else if box.isSuspended {
            lifecycleButton(icon: "play.fill", title: "Resume", color: ZDRColor.positive, bold: true, action: .resume)
                .accessibilityIdentifier("sandbox.detail.primaryAction")
        } else if box.isStopped || box.isFailed {
            lifecycleButton(icon: "play.fill", title: "Start", color: ZDRColor.positive, bold: true, action: .start)
                .accessibilityIdentifier("sandbox.detail.primaryAction")
        } else {
            lifecycleButton(icon: "pause.fill", title: "Suspend", color: ZDRColor.warning, bold: false, action: .suspend)
                .accessibilityIdentifier("sandbox.detail.primaryAction")
            lifecycleButton(icon: "stop.fill", title: "Stop", color: ZDRColor.dangerText, bold: false, role: .destructive, action: .stop)
                .accessibilityIdentifier("sandbox.detail.stopAction")
        }
    }

    private func lifecycleButton(
        icon: String,
        title: String,
        color: Color,
        bold: Bool,
        role: ButtonRole? = nil,
        action: CloudSandboxLifecycleAction
    ) -> some View {
        Button(role: role) { handleTriggerLifecycle(action) } label: {
            HStack(spacing: ZDRSpacing.sm) {
                rowIcon(icon, color: color)
                Text(title)
                    .font(.body.weight(bold ? .semibold : .medium))
                    .foregroundStyle(role == .destructive ? ZDRColor.dangerText : (bold ? color : ZDRColor.inkPrimary))
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .listRowBackground(groupedRowBackground)
    }

    private func powerSection(box: CloudSandboxSummary) -> some View {
        let keepAwakeBinding = Binding<Bool>(
            get: { box.keepAwake },
            set: handleSetKeepAwake
        )
        let autoSleepBinding = Binding<Int>(
            get: { Self.normalizedIdleTimeoutSelection(box.idleTimeoutSeconds) },
            set: handleSetAutoSleepSeconds
        )
        let wakeBinding = Binding<Bool>(
            get: { box.wakeOnStopped },
            set: handleSetWakeOnStopped
        )

        return Section {
            Toggle(isOn: keepAwakeBinding) {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon("bolt")
                    Text("Keep awake").font(.body).foregroundStyle(ZDRColor.inkPrimary)
                }
            }
            .tint(ZDRColor.positive)
            .disabled(model.coordinator.isSubmittingCloudSandboxAction)
            .listRowBackground(groupedRowBackground)
            .accessibilityIdentifier("sandbox.detail.keepAwakeToggle")

            Picker(selection: autoSleepBinding) {
                Text("5 min").tag(300)
                Text("15 min").tag(900)
                Text("1 hour").tag(3600)
            } label: {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon("moon")
                    Text("Auto-sleep").font(.body).foregroundStyle(ZDRColor.inkPrimary)
                }
            }
            .tint(ZDRColor.inkSecondary)
            .disabled(box.keepAwake || model.coordinator.isSubmittingCloudSandboxAction)
            .listRowBackground(groupedRowBackground)
            .accessibilityIdentifier("sandbox.detail.autoSleepPicker")

            Toggle(isOn: wakeBinding) {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon("sunrise")
                    Text("Wake when stopped").font(.body).foregroundStyle(ZDRColor.inkPrimary)
                }
            }
            .tint(ZDRColor.positive)
            .disabled(model.coordinator.isSubmittingCloudSandboxAction)
            .listRowBackground(groupedRowBackground)
            .accessibilityIdentifier("sandbox.detail.wakeOnStoppedToggle")
        } header: {
            sectionHeader("Power")
        } footer: {
            sectionFooter("Keep awake prevents automatic suspension. Turning it on while suspended resumes the sandbox.")
        }
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    private func toolsAndInspectionSection(box: CloudSandboxSummary) -> some View {
        Section {
            NavigationLink {
                SandboxShellSubView(coordinator: model.coordinator, boxID: box.id)
            } label: {
                navigationRowLabel(icon: "terminal", title: "Quick Shell", detail: "/workspace")
            }
            .listRowBackground(groupedRowBackground)
            .accessibilityIdentifier("sandbox.detail.quickShellLink")

            NavigationLink {
                SandboxFilesSubView(coordinator: model.coordinator, boxID: box.id)
            } label: {
                navigationRowLabel(icon: "folder", title: "Files", detail: "/workspace")
            }
            .listRowBackground(groupedRowBackground)
            .accessibilityIdentifier("sandbox.detail.filesLink")

            NavigationLink {
                SandboxTelemetrySubView(coordinator: model.coordinator, boxID: box.id)
            } label: {
                navigationRowLabel(icon: "waveform.path.ecg", title: "Activity and Logs", detail: nil)
            }
            .listRowBackground(groupedRowBackground)
            .accessibilityIdentifier("sandbox.detail.telemetryLink")

            if box.desktop {
                NavigationLink {
                    SandboxDesktopPreviewSubView(coordinator: model.coordinator, boxID: box.id)
                } label: {
                    navigationRowLabel(icon: "macwindow", title: "Desktop Preview", detail: "Live screen")
                }
                .listRowBackground(groupedRowBackground)
                .accessibilityIdentifier("sandbox.detail.desktopLink")
            }
        } header: {
            sectionHeader("Tools and inspection")
        } footer: {
            sectionFooter("Opening tools wakes a suspended sandbox only when you run a command or inspect activity.")
        }
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    private func snapshotsAndNetworkingSection(box: CloudSandboxSummary) -> some View {
        let portDetail = box.ports.isEmpty ? nil : "\(box.ports.count)"

        return Section {
            NavigationLink {
                SandboxSnapshotsSubView(coordinator: model.coordinator, boxID: box.id, boxName: box.name)
            } label: {
                navigationRowLabel(icon: "square.stack", title: "Snapshots", detail: nil)
            }
            .listRowBackground(groupedRowBackground)
            .accessibilityIdentifier("sandbox.detail.snapshotsLink")

            NavigationLink {
                SandboxPortsSubView(coordinator: model.coordinator, boxID: box.id)
            } label: {
                navigationRowLabel(icon: "network", title: "Ports", detail: portDetail)
            }
            .listRowBackground(groupedRowBackground)
            .accessibilityIdentifier("sandbox.detail.portsLink")

            NavigationLink {
                SandboxNetworkSubView(coordinator: model.coordinator, boxID: box.id)
            } label: {
                navigationRowLabel(icon: "shield.lefthalf.filled", title: "Network Access", detail: nil)
            }
            .listRowBackground(groupedRowBackground)
            .accessibilityIdentifier("sandbox.detail.networkLink")
        } header: {
            sectionHeader("Snapshots and networking")
        }
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    private func manageSection(box: CloudSandboxSummary) -> some View {
        let largerSizes = box.parsedSize?.largerSizes ?? []
        let canFork = box.isRunning || box.isSuspended

        return Section {
            Button {
                model.selectionTick += 1
                model.showRenameSheet = true
            } label: {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon("pencil")
                    Text("Rename").font(.body).foregroundStyle(ZDRColor.inkPrimary)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .listRowBackground(groupedRowBackground)
            .accessibilityIdentifier("sandbox.detail.renameButton")

            if !largerSizes.isEmpty {
                Button {
                    model.selectionTick += 1
                    model.showResizeSheet = true
                } label: {
                    HStack(spacing: ZDRSpacing.sm) {
                        rowIcon("arrow.up.right.square")
                        Text("Upgrade size").font(.body).foregroundStyle(ZDRColor.inkPrimary)
                        Spacer()
                        if let current = box.parsedSize {
                            Text(current.displayName).font(.subheadline).foregroundStyle(ZDRColor.inkSecondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .listRowBackground(groupedRowBackground)
                .accessibilityIdentifier("sandbox.detail.resizeButton")
            }

            Button(action: handleForkSandbox) {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon("doc.on.doc")
                    Text("Fork sandbox")
                        .font(.body)
                        .foregroundStyle(canFork ? ZDRColor.inkPrimary : ZDRColor.inkTertiary)
                    Spacer()
                    if model.isForking { ProgressView().controlSize(.small) }
                }
                .contentShape(Rectangle())
            }
            .disabled(!canFork || model.isForking)
            .listRowBackground(groupedRowBackground)
            .accessibilityIdentifier("sandbox.detail.forkButton")

            Button(role: .destructive) {
                model.selectionTick += 1
                model.showDeleteConfirmation = true
            } label: {
                HStack(spacing: ZDRSpacing.sm) {
                    rowIcon("trash", color: ZDRColor.dangerText)
                    Text("Delete sandbox").font(.body).foregroundStyle(ZDRColor.dangerText)
                    Spacer()
                    if model.isDeleting { ProgressView().controlSize(.small) }
                }
                .contentShape(Rectangle())
            }
            .disabled(model.isDeleting)
            .listRowBackground(groupedRowBackground)
            .accessibilityIdentifier("sandbox.detail.deleteButton")
        } header: {
            sectionHeader("Manage")
        }
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    // MARK: - Pure Formatting Helpers

    static func statusPillColors(for tone: ZDRStatusTone) -> (background: Color, border: Color) {
        switch tone {
        case .positive: (ZDRColor.positiveTint, ZDRColor.positive.opacity(0.32))
        case .warning: (ZDRColor.warningTint, ZDRColor.warning.opacity(0.35))
        case .danger: (ZDRColor.dangerTint, ZDRColor.danger.opacity(0.35))
        case .neutral: (ZDRColor.surface, ZDRColor.hairline)
        }
    }

    nonisolated static func normalizedIdleTimeoutSelection(_ rawSeconds: Int?) -> Int {
        guard let rawSeconds else { return 300 }
        if rawSeconds <= 300 { return 300 }
        if rawSeconds <= 900 { return 900 }
        return 3600
    }

    nonisolated static func quietMetadataLine(for box: CloudSandboxSummary, now: Date = Date()) -> String? {
        var parts: [String] = []
        if let lastActive = box.lastActiveAt,
           let relative = CreateCloudSandboxSheetView.relativeTimestamp(lastActive, now: now) {
            parts.append("Active \(relative)")
        } else if let updated = box.updatedAt,
                  let relative = CreateCloudSandboxSheetView.relativeTimestamp(updated, now: now) {
            parts.append("Updated \(relative)")
        }
        if let forkedFrom = box.forkedFrom, !forkedFrom.isEmpty {
            parts.append("Forked from \(forkedFrom)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Quiet read-only session resource usage (compute time and storage only; zero billing/currency).
    nonisolated static func quietUsageLine(for usage: CloudSandboxUsage?) -> String? {
        guard let usage else { return nil }
        var parts: [String] = []
        if let seconds = usage.computeSeconds, seconds > 0 {
            parts.append("Session time \(formatDuration(seconds: UInt64(seconds)))")
        }
        if let storageGiB = usage.storageGiB, storageGiB > 0 {
            parts.append(String(format: "%.1f GB stored", storageGiB))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    nonisolated static func formatDuration(seconds: UInt64) -> String {
        if seconds < 60 { return "\(seconds)s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        let remMinutes = minutes % 60
        return remMinutes == 0 ? "\(hours)h" : "\(hours)h \(remMinutes)m"
    }

    nonisolated static func formatByteCount(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))), countStyle: .binary)
    }

    // MARK: - Chrome Helpers

    private func navigationRowLabel(icon: String, title: String, detail: String?) -> some View {
        HStack(spacing: ZDRSpacing.sm) {
            rowIcon(icon)
            Text(title).font(.body).foregroundStyle(ZDRColor.inkPrimary)
            Spacer(minLength: ZDRSpacing.xs)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .lineLimit(1)
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.footnote.weight(.medium))
            .foregroundStyle(ZDRColor.inkSecondary)
            .textCase(nil)
    }

    private func sectionFooter(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(ZDRColor.inkTertiary)
    }

    private func rowIcon(_ systemName: String, color: Color = ZDRColor.inkSecondary) -> some View {
        Image(systemName: systemName)
            .font(.body)
            .foregroundStyle(color)
            .frame(width: iconColumnWidth, alignment: .center)
            .accessibilityHidden(true)
    }
}

// MARK: - Rename & Upgrade Size Modal Helpers

@MainActor
@Observable
final class SandboxRenameViewModel {
    let currentName: String
    let onSave: @MainActor (String) async throws -> CloudSandboxSummary

    var draft: String
    var isSaving = false
    var errorMessage: String?

    init(
        currentName: String,
        onSave: @escaping @MainActor (String) async throws -> CloudSandboxSummary
    ) {
        self.currentName = currentName
        self.onSave = onSave
        self.draft = currentName
    }

    var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isValid: Bool {
        CloudSandboxValidator.isValidCreateOrRenameName(trimmedDraft) && trimmedDraft != currentName
    }

    func dismissError() { errorMessage = nil }

    func save() async -> Bool {
        guard isValid, !isSaving else { return false }
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            _ = try await onSave(trimmedDraft)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
}

struct SandboxRenameSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @State private var model: SandboxRenameViewModel

    init(model: SandboxRenameViewModel) {
        _model = State(initialValue: model)
    }

    init(
        currentName: String,
        onSave: @escaping @MainActor (String) async throws -> CloudSandboxSummary
    ) {
        _model = State(initialValue: SandboxRenameViewModel(currentName: currentName, onSave: onSave))
    }

    private var groupedListBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    private var groupedRowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    internal func handleSaveRename() {
        Task { if await model.save() { dismiss() } }
    }

    var body: some View {
        let invalidDraft = !model.trimmedDraft.isEmpty
            && !CloudSandboxValidator.isValidCreateOrRenameName(model.trimmedDraft)

        NavigationStack {
            List {
                if let errorMessage = model.errorMessage {
                    Section {
                        ZDRSectionNotice(
                            systemImage: "exclamationmark.triangle",
                            message: errorMessage,
                            tone: .danger,
                            actionTitle: "Dismiss",
                            onAction: model.dismissError
                        )
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                        .listRowBackground(Color.clear)
                    }
                }

                Section {
                    TextField("Sandbox name", text: $model.draft)
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .listRowBackground(groupedRowBackground)
                        .accessibilityIdentifier("sandbox.rename.field")
                } footer: {
                    Text("Use 1 to 24 lowercase letters, numbers, or hyphens, starting with a letter or number.")
                        .font(.footnote)
                        .foregroundStyle(invalidDraft ? ZDRColor.dangerText : ZDRColor.inkTertiary)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(groupedListBackground)
            .navigationTitle("Rename sandbox")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(model.isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: handleSaveRename)
                        .disabled(!model.isValid || model.isSaving)
                        .accessibilityIdentifier("sandbox.rename.saveButton")
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

struct SandboxUpgradeSizeSheet: View {
    let currentBox: CloudSandboxSummary
    let onSelectSize: (CloudSandboxSize) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    private var groupedListBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    private var groupedRowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    var body: some View {
        let largerSizes = currentBox.parsedSize?.largerSizes ?? []

        NavigationStack {
            List {
                Section {
                    ForEach(largerSizes) { size in
                        Button { onSelectSize(size) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(size.displayName).font(.body.weight(.medium)).foregroundStyle(ZDRColor.inkPrimary)
                                    Text(CreateCloudSandboxSheetView.sizeSpecDescription(for: size))
                                        .font(.footnote.monospacedDigit())
                                        .foregroundStyle(ZDRColor.inkSecondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(ZDRColor.inkTertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .listRowBackground(groupedRowBackground)
                        .accessibilityIdentifier("sandbox.resize.option.\(size.rawValue)")
                    }
                } header: {
                    Text("Available upgrades")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .textCase(nil)
                } footer: {
                    Text("Upgrading restarts your sandbox and permanently increases capacity.")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkTertiary)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(groupedListBackground)
            .navigationTitle("Upgrade size")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Subview 1: Quick Shell

@MainActor
@Observable
final class SandboxShellViewModel {
    let coordinator: HarnessCoordinator
    let boxID: String

    var commandInput: String
    var cwd: String = "/workspace"
    var outputText: String
    var isRunning: Bool = false
    var exitCode: Int?
    var durationMs: Int64?
    var timedOut: Bool = false
    var truncated: Bool = false
    var errorMessage: String?
    var copiedOutput: Bool = false
    var selectionTick = 0
    private var streamTask: Task<Void, Never>?
    private var copiedOutputResetTask: Task<Void, Never>?

    init(
        coordinator: HarnessCoordinator,
        boxID: String,
        initialCommand: String = "",
        initialOutput: String = "",
        initialExitCode: Int? = nil,
        initialDurationMs: Int64? = nil
    ) {
        self.coordinator = coordinator
        self.boxID = boxID
        self.commandInput = initialCommand
        self.outputText = initialOutput
        self.exitCode = initialExitCode
        self.durationMs = initialDurationMs
    }

    func dismissError() { errorMessage = nil }
    func runCurrentCommand() { run(commandInput) }
    func copyOutputDefault() { copyOutput() }

    func copyOutput(resetDelay: Duration = .milliseconds(1800)) {
        guard !outputText.isEmpty else { return }
        selectionTick += 1
        SafePasteboard.copySensitive(outputText)
        copiedOutput = true
        copiedOutputResetTask?.cancel()
        copiedOutputResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: resetDelay)
            guard !Task.isCancelled, let self else { return }
            self.copiedOutput = false
        }
    }

    func cancel() {
        streamTask?.cancel()
        streamTask = nil
        copiedOutputResetTask?.cancel()
        copiedOutputResetTask = nil
        isRunning = false
    }

    func run(_ rawCommand: String) {
        let trimmed = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        cancel()
        selectionTick += 1
        commandInput = trimmed
        outputText = ""
        copiedOutput = false
        exitCode = nil
        durationMs = nil
        timedOut = false
        truncated = false
        errorMessage = nil

        if coordinator.isRunningQAScene {
            outputText = "$ \(trimmed)\nCargo.toml\nREADME.md\nsrc/\n"
            exitCode = 0
            durationMs = 42
            return
        }

        isRunning = true
        streamTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.executeStream(command: trimmed)
        }
    }

    func executeStream(command: String) async {
        isRunning = true
        defer { isRunning = false }
        let stream = coordinator.streamCloudSandboxQuickCommand(
            identifier: boxID,
            command: command,
            cwd: cwd
        )
        let clock = ContinuousClock()
        var bufferedOutput = outputText
        var hasUnflushedOutput = false
        var lastFlush = clock.now
        let flushInterval: Duration = .milliseconds(33)
        let maxBytes = SandboxShellSubView.maxOutputBytes

        func flushBuffered() {
            guard hasUnflushedOutput else { return }
            if bufferedOutput.utf8.count > maxBytes {
                bufferedOutput = SandboxShellSubView.appendingBoundedOutput(existing: "", chunk: bufferedOutput, maxBytes: maxBytes)
            }
            outputText = bufferedOutput
            hasUnflushedOutput = false
        }

        do {
            for try await event in stream {
                if Task.isCancelled { break }
                switch event {
                case .stdout(let chunk), .stderr(let chunk):
                    guard !chunk.isEmpty else { continue }
                    bufferedOutput.append(chunk)
                    if bufferedOutput.utf8.count > maxBytes * 2 {
                        bufferedOutput = SandboxShellSubView.appendingBoundedOutput(existing: "", chunk: bufferedOutput, maxBytes: maxBytes)
                    }
                    hasUnflushedOutput = true
                    let now = clock.now
                    if now - lastFlush >= flushInterval {
                        flushBuffered()
                        lastFlush = now
                    }
                case .exit(let code, let didTimeout, let duration, let outTrunc, let errTrunc):
                    flushBuffered()
                    exitCode = code
                    timedOut = didTimeout
                    durationMs = duration
                    truncated = outTrunc || errTrunc
                case .error(let message):
                    flushBuffered()
                    errorMessage = message
                }
            }
            flushBuffered()
        } catch is CancellationError {
            // Cancelled cleanly.
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct SandboxShellSubView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled
    @State private var model: SandboxShellViewModel

    nonisolated static let quickChips: [String] = ["ls -la", "git status", "uname -a"]
    nonisolated static let maxOutputBytes: Int = 64 * 1024

    init(model: SandboxShellViewModel) {
        _model = State(initialValue: model)
    }

    init(
        coordinator: HarnessCoordinator,
        boxID: String,
        initialCommand: String = "",
        initialOutput: String = "",
        initialExitCode: Int? = nil,
        initialDurationMs: Int64? = nil
    ) {
        _model = State(
            initialValue: SandboxShellViewModel(
                coordinator: coordinator,
                boxID: boxID,
                initialCommand: initialCommand,
                initialOutput: initialOutput,
                initialExitCode: initialExitCode,
                initialDurationMs: initialDurationMs
            )
        )
    }

    private var groupedListBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    private var groupedRowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    internal func handleToggleRunOrStop() {
        if model.isRunning { model.cancel() } else { model.run(model.commandInput) }
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                    Text(model.cwd)
                        .font(.caption.monospaced())
                        .foregroundStyle(ZDRColor.inkTertiary)

                    HStack(spacing: ZDRSpacing.xs) {
                        TextField("Run a command", text: $model.commandInput)
                            .font(.body.monospaced())
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .submitLabel(.go)
                            .onSubmit(model.runCurrentCommand)
                            .accessibilityIdentifier("sandbox.shell.commandField")

                        Button(action: handleToggleRunOrStop) {
                            Text(model.isRunning ? "Stop" : "Run")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(model.isRunning ? ZDRColor.dangerText : ZDRColor.primaryActionInk)
                                .padding(.horizontal, 14)
                                .frame(minHeight: 36)
                                .background(
                                    model.isRunning ? ZDRColor.dangerTint : ZDRColor.primaryActionFill,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(!model.isRunning && model.commandInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("sandbox.shell.runButton")
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: ZDRSpacing.xs) {
                            ForEach(Self.quickChips, id: \.self) { chip in
                                Button { model.run(chip) } label: {
                                    Text(chip)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(ZDRColor.inkSecondary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(ZDRColor.surface, in: Capsule())
                                        .zdrHairlineBorder(in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .disabled(model.isRunning)
                                .accessibilityIdentifier("sandbox.shell.chip.\(chip)")
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
                .listRowBackground(groupedRowBackground)
            } header: {
                Text("Command").font(.footnote.weight(.medium)).foregroundStyle(ZDRColor.inkSecondary).textCase(nil)
            }

            if let errorMessage = model.errorMessage, !errorMessage.isEmpty {
                Section {
                    ZDRSectionNotice(
                        systemImage: "exclamationmark.triangle",
                        message: errorMessage,
                        tone: .danger,
                        actionTitle: "Dismiss",
                        onAction: model.dismissError
                    )
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    .listRowBackground(Color.clear)
                }
            }

            Section {
                VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                    HStack(spacing: ZDRSpacing.xs) {
                        if model.isRunning {
                            ProgressView().controlSize(.mini)
                            Text("Running...").font(.caption.weight(.medium)).foregroundStyle(ZDRColor.inkSecondary)
                        } else if let exitCode = model.exitCode {
                            let isOK = exitCode == 0 && !model.timedOut
                            Text(Self.exitBadgeText(exitCode: exitCode, durationMs: model.durationMs, timedOut: model.timedOut))
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(isOK ? ZDRColor.positive : ZDRColor.dangerText)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(isOK ? ZDRColor.positiveTint : ZDRColor.dangerTint, in: Capsule())
                                .accessibilityIdentifier("sandbox.shell.exitBadge")
                        } else {
                            Text("Ready").font(.caption).foregroundStyle(ZDRColor.inkTertiary)
                        }

                        if model.truncated {
                            Text("Truncated").font(.caption2).foregroundStyle(ZDRColor.warning)
                        }

                        Spacer()

                        if !model.outputText.isEmpty {
                            Button(action: model.copyOutputDefault) {
                                Label(model.copiedOutput ? "Copied" : "Copy", systemImage: model.copiedOutput ? "checkmark" : "doc.on.doc")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(model.copiedOutput ? ZDRColor.positive : ZDRColor.inkSecondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    ScrollView([.horizontal, .vertical], showsIndicators: true) {
                        Text(model.outputText.isEmpty ? "Command output appears here." : model.outputText)
                            .font(ZDRTypography.codeBlock)
                            .foregroundStyle(model.outputText.isEmpty ? ZDRColor.inkTertiary : ZDRColor.inkPrimary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(ZDRSpacing.sm)
                    .frame(minHeight: 140, maxHeight: 260, alignment: .topLeading)
                    .background(ZDRColor.codeWell, in: RoundedRectangle(cornerRadius: ZDRRadius.tool, style: .continuous))
                    .zdrHairlineBorder(in: RoundedRectangle(cornerRadius: ZDRRadius.tool, style: .continuous))
                }
                .padding(.vertical, 4)
                .listRowBackground(groupedRowBackground)
            } header: {
                Text("Output").font(.footnote.weight(.medium)).foregroundStyle(ZDRColor.inkSecondary).textCase(nil)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(groupedListBackground)
        .zdrSoftScrollEdge()
        .navigationTitle("Quick Shell")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { model.cancel() }
        .zdrSensoryFeedback(.selection, trigger: model.selectionTick, enabled: hapticsEnabled)
    }

    nonisolated static func appendingBoundedOutput(existing: String, chunk: String, maxBytes: Int = maxOutputBytes) -> String {
        guard !chunk.isEmpty else { return existing }
        let combined = existing + chunk
        let utf8 = combined.utf8
        guard utf8.count > maxBytes else { return combined }
        let start = utf8.index(utf8.endIndex, offsetBy: -maxBytes)
        return String(decoding: utf8[start...], as: UTF8.self)
    }

    nonisolated static func exitBadgeText(exitCode: Int, durationMs: Int64?, timedOut: Bool) -> String {
        var parts: [String] = [timedOut ? "Timed out (exit \(exitCode))" : "Exit \(exitCode)"]
        if let durationMs {
            if durationMs >= 1000 {
                parts.append(String(format: "%.1fs", Double(durationMs) / 1000.0))
            } else {
                parts.append("\(durationMs) ms")
            }
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Subview 2: Files Browser & Editor

@MainActor
@Observable
final class SandboxFilesViewModel {
    let coordinator: HarnessCoordinator
    let boxID: String

    var currentDirectory: String
    var entries: [CloudSandboxFileEntry]
    var isLoading: Bool = false
    var errorMessage: String?
    var showNewFileSheet: Bool = false
    var selectionTick = 0

    init(
        coordinator: HarnessCoordinator,
        boxID: String,
        initialDirectory: String = "/workspace",
        initialEntries: [CloudSandboxFileEntry] = []
    ) {
        self.coordinator = coordinator
        self.boxID = boxID
        self.currentDirectory = initialDirectory
        self.entries = initialEntries
    }

    func navigate(to path: String) async {
        selectionTick += 1
        currentDirectory = path
        await loadDirectory(path)
    }

    func reloadCurrentDirectory() async {
        await loadDirectory(currentDirectory)
    }

    func triggerReloadCurrentDirectory() {
        Task { await loadDirectory(currentDirectory) }
    }

    func loadDirectory(_ path: String) async {
        if coordinator.isRunningQAScene {
            if entries.isEmpty {
                entries = [
                    CloudSandboxFileEntry(name: "src", path: "/workspace/src", isDirectory: true),
                    CloudSandboxFileEntry(name: "Cargo.toml", path: "/workspace/Cargo.toml", isDirectory: false),
                    CloudSandboxFileEntry(name: "README.md", path: "/workspace/README.md", isDirectory: false)
                ]
            }
            return
        }
        isLoading = true
        errorMessage = nil
        do {
            entries = try await coordinator.listCloudSandboxDirectory(identifier: boxID, directory: path)
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    func createNewFile(name: String, content: String) async throws {
        guard let resolved = CloudSandboxValidator.resolveSandboxPath(name, baseDirectory: currentDirectory) else {
            throw ZDRTransportError.validationFailed(.invalidIdentifier("path"))
        }
        if coordinator.isRunningQAScene {
            entries.append(CloudSandboxFileEntry(name: name, path: resolved, isDirectory: false))
        } else {
            try await coordinator.writeCloudSandboxFile(identifier: boxID, path: resolved, content: content)
            await loadDirectory(currentDirectory)
        }
    }
}

struct SandboxFilesSubView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled
    @State private var model: SandboxFilesViewModel

    init(model: SandboxFilesViewModel) {
        _model = State(initialValue: model)
    }

    init(
        coordinator: HarnessCoordinator,
        boxID: String,
        initialDirectory: String = "/workspace",
        initialEntries: [CloudSandboxFileEntry] = []
    ) {
        _model = State(
            initialValue: SandboxFilesViewModel(
                coordinator: coordinator,
                boxID: boxID,
                initialDirectory: initialDirectory,
                initialEntries: initialEntries
            )
        )
    }

    private var groupedListBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    private var groupedRowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    internal func handleNavigateBreadcrumb(_ path: String) {
        guard path != model.currentDirectory else { return }
        Task { await model.navigate(to: path) }
    }

    internal func handleOpenDirectoryEntry(_ path: String) {
        Task { await model.navigate(to: path) }
    }

    internal func handleCreateNewFile(name: String, content: String) async throws {
        try await model.createNewFile(name: name, content: content)
    }

    var body: some View {
        let breadcrumbs = Self.breadcrumbs(for: model.currentDirectory)

        List {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(breadcrumbs.enumerated()), id: \.element.path) { index, crumb in
                            if index > 0 {
                                Text("/").font(.caption.monospaced()).foregroundStyle(ZDRColor.inkTertiary).accessibilityHidden(true)
                            }
                            Button { handleNavigateBreadcrumb(crumb.path) } label: {
                                Text(crumb.label)
                                    .font(.caption.monospaced().weight(crumb.path == model.currentDirectory ? .semibold : .regular))
                                    .foregroundStyle(crumb.path == model.currentDirectory ? ZDRColor.inkPrimary : ZDRColor.inkSecondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 4)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .listRowBackground(groupedRowBackground)
            } header: {
                Text("Location").font(.footnote.weight(.medium)).foregroundStyle(ZDRColor.inkSecondary).textCase(nil)
            }

            if let errorMessage = model.errorMessage, !errorMessage.isEmpty {
                Section {
                    ZDRSectionNotice(
                        systemImage: "exclamationmark.triangle",
                        message: errorMessage,
                        tone: .danger,
                        actionTitle: "Retry",
                        onAction: model.triggerReloadCurrentDirectory
                    )
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    .listRowBackground(Color.clear)
                }
            }

            Section {
                if model.isLoading && model.entries.isEmpty {
                    HStack(spacing: ZDRSpacing.sm) {
                        ProgressView().controlSize(.small)
                        Text("Loading directory...").font(.subheadline).foregroundStyle(ZDRColor.inkSecondary)
                    }
                    .listRowBackground(groupedRowBackground)
                } else if model.entries.isEmpty {
                    Text("This folder is empty.").font(.footnote).foregroundStyle(ZDRColor.inkSecondary)
                        .listRowBackground(groupedRowBackground)
                } else {
                    ForEach(model.entries) { entry in
                        if entry.isDirectory {
                            Button { handleOpenDirectoryEntry(entry.path) } label: {
                                HStack(spacing: ZDRSpacing.sm) {
                                    Image(systemName: "folder.fill").font(.body).foregroundStyle(ZDRColor.inkSecondary).frame(width: 24, alignment: .center)
                                    Text(entry.name).font(.body.monospaced()).foregroundStyle(ZDRColor.inkPrimary).lineLimit(1)
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(ZDRColor.inkTertiary)
                                }
                                .contentShape(Rectangle())
                            }
                            .listRowBackground(groupedRowBackground)
                        } else {
                            NavigationLink {
                                SandboxFileEditorSubView(coordinator: model.coordinator, boxID: model.boxID, filePath: entry.path)
                            } label: {
                                HStack(spacing: ZDRSpacing.sm) {
                                    Image(systemName: "doc.text").font(.body).foregroundStyle(ZDRColor.inkSecondary).frame(width: 24, alignment: .center)
                                    Text(entry.name).font(.body.monospaced()).foregroundStyle(ZDRColor.inkPrimary).lineLimit(1)
                                }
                            }
                            .listRowBackground(groupedRowBackground)
                        }
                    }
                }
            } header: {
                Text("Contents").font(.footnote.weight(.medium)).foregroundStyle(ZDRColor.inkSecondary).textCase(nil)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(groupedListBackground)
        .zdrSoftScrollEdge()
        .refreshable(action: model.reloadCurrentDirectory)
        .navigationTitle("Files")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { model.showNewFileSheet = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel(Text("New file"))
                    .accessibilityIdentifier("sandbox.files.newFileButton")
            }
        }
        .sheet(isPresented: $model.showNewFileSheet) {
            SandboxNewFileSheet(directory: model.currentDirectory, onCreate: handleCreateNewFile)
        }
        .task {
            if model.entries.isEmpty {
                await model.loadDirectory(model.currentDirectory)
            }
        }
        .zdrSensoryFeedback(.selection, trigger: model.selectionTick, enabled: hapticsEnabled)
    }

    struct Breadcrumb: Equatable, Sendable {
        let label: String
        let path: String
    }

    nonisolated static func breadcrumbs(for directory: String) -> [Breadcrumb] {
        let parts = directory.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !parts.isEmpty else {
            return [Breadcrumb(label: "/", path: "/")]
        }
        var result: [Breadcrumb] = [Breadcrumb(label: "/", path: "/")]
        var running = ""
        for part in parts {
            running += "/\(part)"
            result.append(Breadcrumb(label: part, path: running))
        }
        return result
    }
}

@MainActor
@Observable
final class SandboxFileEditorViewModel {
    let coordinator: HarnessCoordinator
    let boxID: String
    let filePath: String

    var content: String = ""
    var originalContent: String = ""
    var totalBytes: Int64 = 0
    var isTruncated: Bool = false
    var isBinary: Bool = false
    var isLoading: Bool = false
    var isSaving: Bool = false
    var showDiscardConfirmation: Bool = false
    var errorMessage: String?
    var statusMessage: String?
    var selectionTick = 0

    init(
        coordinator: HarnessCoordinator,
        boxID: String,
        filePath: String,
        initialReadResult: CloudSandboxFileReadResult? = nil
    ) {
        self.coordinator = coordinator
        self.boxID = boxID
        self.filePath = filePath
        if let initialReadResult {
            self.content = initialReadResult.content
            self.originalContent = initialReadResult.content
            self.totalBytes = initialReadResult.totalBytes
            self.isTruncated = initialReadResult.isTruncated
            self.isBinary = initialReadResult.isBinary
        }
    }

    var hasUnsavedChanges: Bool {
        !isLoading && !isBinary && !isTruncated && content != originalContent
    }

    var canSave: Bool {
        hasUnsavedChanges && !isSaving
    }

    func discardChanges() {
        content = originalContent
        showDiscardConfirmation = false
    }

    func dismissError() { errorMessage = nil }
    func dismissStatus() { statusMessage = nil }

    func copyContent() {
        guard !isBinary, !content.isEmpty else { return }
        selectionTick += 1
        SafePasteboard.copySensitive(content)
        statusMessage = "Copied to clipboard."
    }

    func loadFile() async {
        if coordinator.isRunningQAScene {
            let sample = "[package]\nname = \"zdr-service\"\nversion = \"0.4.2\"\n"
            content = sample
            originalContent = sample
            totalBytes = Int64(sample.utf8.count)
            return
        }
        isLoading = true
        errorMessage = nil
        do {
            let result = try await coordinator.readCloudSandboxFile(identifier: boxID, path: filePath)
            content = result.content
            originalContent = result.content
            totalBytes = result.totalBytes
            isTruncated = result.isTruncated
            isBinary = result.isBinary
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    func saveFile() async {
        guard canSave else { return }
        isSaving = true
        errorMessage = nil
        statusMessage = nil
        let payload = content
        do {
            if !coordinator.isRunningQAScene {
                try await coordinator.writeCloudSandboxFile(identifier: boxID, path: filePath, content: payload)
            }
            originalContent = payload
            statusMessage = "File saved."
        } catch {
            errorMessage = error.localizedDescription
        }
        isSaving = false
    }
}

struct SandboxFileEditorSubView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled
    @State private var model: SandboxFileEditorViewModel

    init(model: SandboxFileEditorViewModel) {
        _model = State(initialValue: model)
    }

    init(
        coordinator: HarnessCoordinator,
        boxID: String,
        filePath: String,
        initialReadResult: CloudSandboxFileReadResult? = nil
    ) {
        _model = State(
            initialValue: SandboxFileEditorViewModel(
                coordinator: coordinator,
                boxID: boxID,
                filePath: filePath,
                initialReadResult: initialReadResult
            )
        )
    }

    private var groupedListBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    internal func handleRequestDiscardBack() {
        model.showDiscardConfirmation = true
    }

    internal func handleSaveFile() {
        Task { await model.saveFile() }
    }

    internal func handleConfirmDiscardChanges() {
        model.discardChanges()
        dismiss()
    }

    @ViewBuilder
    internal var discardDialogActions: some View {
        Button("Discard changes", role: .destructive, action: handleConfirmDiscardChanges)
        Button("Keep editing", role: .cancel) {}
    }

    var body: some View {
        VStack(spacing: 0) {
            if let errorMessage = model.errorMessage {
                ZDRSectionNotice(
                    systemImage: "exclamationmark.triangle",
                    message: errorMessage,
                    tone: .danger,
                    actionTitle: "Dismiss",
                    onAction: model.dismissError
                )
                .padding(.horizontal, ZDRSpacing.screenMargin)
                .padding(.top, ZDRSpacing.xs)
            }

            if let statusMessage = model.statusMessage {
                ZDRSectionNotice(
                    systemImage: "checkmark.circle",
                    message: statusMessage,
                    tone: .positive,
                    actionTitle: "Dismiss",
                    onAction: model.dismissStatus
                )
                .padding(.horizontal, ZDRSpacing.screenMargin)
                .padding(.top, ZDRSpacing.xs)
            }

            if model.isTruncated {
                ZDRSectionNotice(
                    systemImage: "doc.text.magnifyingglass",
                    message: "Large file preview is truncated. Editing is disabled to prevent overwriting the rest of the file.",
                    tone: .warning
                )
                .padding(.horizontal, ZDRSpacing.screenMargin)
                .padding(.top, ZDRSpacing.xs)
            }

            if model.isLoading {
                Spacer()
                ProgressView("Reading file...").foregroundStyle(ZDRColor.inkSecondary)
                Spacer()
            } else if model.isBinary {
                ContentUnavailableView(
                    "Binary file",
                    systemImage: "doc.zipper",
                    description: Text("This file contains non-text data (\(CloudSandboxDetailSheetView.formatByteCount(UInt64(max(0, model.totalBytes))))).")
                )
            } else {
                TextEditor(text: $model.content)
                    .font(ZDRTypography.codeBlock)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .autocorrectionDisabled(true)
                    .textInputAutocapitalization(.never)
                    .scrollContentBackground(.hidden)
                    .scrollDismissesKeyboard(.interactively)
                    .disabled(model.isTruncated || model.isSaving)
                    .padding(ZDRSpacing.sm)
                    .background(ZDRColor.codeWell)
                    .accessibilityIdentifier("sandbox.fileEditor.textEditor")
            }
        }
        .background(groupedListBackground)
        .navigationTitle((model.filePath as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(model.hasUnsavedChanges)
        .interactiveDismissDisabled(model.hasUnsavedChanges)
        .toolbar {
            if model.hasUnsavedChanges {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: handleRequestDiscardBack) {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.backward")
                                .font(.body.weight(.semibold))
                            Text("Back")
                        }
                    }
                    .disabled(model.isSaving)
                    .accessibilityIdentifier("sandbox.fileEditor.backButton")
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !model.isBinary && !model.content.isEmpty {
                    Button(action: model.copyContent) { Image(systemName: "doc.on.doc") }
                        .accessibilityLabel(Text("Copy file content"))
                }
                Button(action: handleSaveFile) {
                    if model.isSaving {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Saving")
                        }
                    } else {
                        Text("Save")
                    }
                }
                .disabled(!model.canSave)
                .accessibilityIdentifier("sandbox.fileEditor.saveButton")
            }
        }
        .confirmationDialog(
            "Discard unsaved changes?",
            isPresented: $model.showDiscardConfirmation,
            titleVisibility: .visible
        ) {
            discardDialogActions
        } message: {
            Text("Your edits to \((model.filePath as NSString).lastPathComponent) have not been saved.")
        }
        .task {
            if model.originalContent.isEmpty && !model.isBinary && model.totalBytes == 0 {
                await model.loadFile()
            }
        }
        .zdrSensoryFeedback(.selection, trigger: model.selectionTick, enabled: hapticsEnabled)
    }
}

@MainActor
@Observable
final class SandboxNewFileViewModel {
    let directory: String
    let onCreate: @MainActor (String, String) async throws -> Void

    var filename: String = ""
    var fileContent: String = ""
    var isSaving: Bool = false
    var errorMessage: String?

    init(directory: String, onCreate: @escaping @MainActor (String, String) async throws -> Void) {
        self.directory = directory
        self.onCreate = onCreate
    }

    var isValidName: Bool {
        let trimmed = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("..") else { return false }
        return CloudSandboxValidator.resolveSandboxPath(trimmed, baseDirectory: directory) != nil
    }

    func create() async -> Bool {
        guard isValidName, !isSaving else { return false }
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            try await onCreate(filename.trimmingCharacters(in: .whitespacesAndNewlines), fileContent)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
}

struct SandboxNewFileSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @State private var model: SandboxNewFileViewModel

    init(model: SandboxNewFileViewModel) {
        _model = State(initialValue: model)
    }

    init(directory: String, onCreate: @escaping @MainActor (String, String) async throws -> Void) {
        _model = State(initialValue: SandboxNewFileViewModel(directory: directory, onCreate: onCreate))
    }

    private var groupedListBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    private var groupedRowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    internal func handleCreateFile() {
        Task { if await model.create() { dismiss() } }
    }

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage = model.errorMessage {
                    Section {
                        ZDRSectionNotice(systemImage: "exclamationmark.triangle", message: errorMessage, tone: .danger)
                            .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                            .listRowBackground(Color.clear)
                    }
                }

                Section {
                    TextField("Filename (e.g. notes.md)", text: $model.filename)
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .listRowBackground(groupedRowBackground)
                        .accessibilityIdentifier("sandbox.newFile.nameField")
                } header: {
                    Text("File in \(model.directory)").font(.footnote.weight(.medium)).foregroundStyle(ZDRColor.inkSecondary).textCase(nil)
                }

                Section {
                    TextEditor(text: $model.fileContent)
                        .font(ZDRTypography.codeBlock)
                        .autocorrectionDisabled(true)
                        .textInputAutocapitalization(.never)
                        .frame(minHeight: 140)
                        .listRowBackground(groupedRowBackground)
                        .accessibilityIdentifier("sandbox.newFile.contentEditor")
                } header: {
                    Text("Initial content").font(.footnote.weight(.medium)).foregroundStyle(ZDRColor.inkSecondary).textCase(nil)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(groupedListBackground)
            .navigationTitle("New file")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(model.isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: handleCreateFile) {
                        if model.isSaving {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Creating")
                            }
                        } else {
                            Text("Create")
                        }
                    }
                    .disabled(!model.isValidName || model.isSaving)
                    .accessibilityIdentifier("sandbox.newFile.createButton")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Subview 3: Activity and Logs

@MainActor
@Observable
final class SandboxTelemetryViewModel {
    let coordinator: HarnessCoordinator
    let boxID: String

    var stats: CloudSandboxStats?
    var logLines: [String]
    var logSearchQuery: String = ""
    var isLoading: Bool = false
    var errorMessage: String?

    init(
        coordinator: HarnessCoordinator,
        boxID: String,
        initialStats: CloudSandboxStats? = nil,
        initialLogLines: [String] = []
    ) {
        self.coordinator = coordinator
        self.boxID = boxID
        self.stats = initialStats
        self.logLines = initialLogLines
    }

    var box: CloudSandboxSummary? {
        coordinator.cloudSandbox(forIdentifier: boxID)
    }

    var filteredLogLines: [String] {
        let query = logSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return logLines }
        return logLines.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    func triggerRefreshTelemetry() {
        Task { await refreshTelemetry() }
    }

    func refreshTelemetry() async {
        if coordinator.isRunningQAScene {
            stats = CloudSandboxStats(
                boxID: boxID,
                state: "running",
                guest: CloudSandboxStats.GuestStats(
                    memoryUsedBytes: 1_180_000_000,
                    memoryTotalBytes: 4_294_967_296,
                    diskUsedBytes: 2_576_980_377,
                    processes: 28,
                    loadAvg1m: 0.42,
                    uptimeSeconds: 4_320
                )
            )
            logLines = [
                "[2026-12-07 22:09:12] sandbox ready at /workspace",
                "[2026-12-07 22:09:40] cargo test --workspace (exit 0)"
            ]
            return
        }
        isLoading = true
        errorMessage = nil
        do {
            async let fetchedStats = coordinator.fetchCloudSandboxStats(identifier: boxID)
            async let fetchedLogs = coordinator.fetchCloudSandboxLogs(identifier: boxID, tail: 200)
            stats = try await fetchedStats
            logLines = try await fetchedLogs.lines
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

struct SandboxTelemetrySubView: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var model: SandboxTelemetryViewModel

    init(model: SandboxTelemetryViewModel) {
        _model = State(initialValue: model)
    }

    init(
        coordinator: HarnessCoordinator,
        boxID: String,
        initialStats: CloudSandboxStats? = nil,
        initialLogLines: [String] = []
    ) {
        _model = State(
            initialValue: SandboxTelemetryViewModel(
                coordinator: coordinator,
                boxID: boxID,
                initialStats: initialStats,
                initialLogLines: initialLogLines
            )
        )
    }

    private var groupedListBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    private var groupedRowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    var body: some View {
        let filtered = model.filteredLogLines

        List {
            if let errorMessage = model.errorMessage, !errorMessage.isEmpty {
                Section {
                    ZDRSectionNotice(
                        systemImage: "exclamationmark.triangle",
                        message: errorMessage,
                        tone: .danger,
                        actionTitle: "Retry",
                        onAction: model.triggerRefreshTelemetry
                    )
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    .listRowBackground(Color.clear)
                }
            }

            Section {
                if model.isLoading && model.stats == nil {
                    HStack(spacing: ZDRSpacing.sm) {
                        ProgressView().controlSize(.small)
                        Text("Loading activity...").font(.subheadline).foregroundStyle(ZDRColor.inkSecondary)
                    }
                    .listRowBackground(groupedRowBackground)
                } else if let stats = model.stats {
                    telemetryMeters(stats: stats)
                } else {
                    Text("No activity snapshot available yet.").font(.footnote).foregroundStyle(ZDRColor.inkSecondary)
                        .listRowBackground(groupedRowBackground)
                }
            } header: {
                Text("Memory and CPU").font(.footnote.weight(.medium)).foregroundStyle(ZDRColor.inkSecondary).textCase(nil)
            }

            Section {
                TextField("Filter logs", text: $model.logSearchQuery)
                    .font(.subheadline)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .listRowBackground(groupedRowBackground)
                    .accessibilityIdentifier("sandbox.telemetry.logSearchField")

                if filtered.isEmpty {
                    Text(model.logLines.isEmpty ? "No console logs yet." : "No matching log lines.")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .listRowBackground(groupedRowBackground)
                } else {
                    ScrollView(.horizontal, showsIndicators: true) {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(filtered.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(ZDRTypography.codeBlock)
                                    .foregroundStyle(ZDRColor.inkPrimary)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .listRowBackground(groupedRowBackground)
                }
            } header: {
                HStack {
                    Text("Console logs").font(.footnote.weight(.medium)).foregroundStyle(ZDRColor.inkSecondary).textCase(nil)
                    Spacer()
                    if !filtered.isEmpty {
                        Button("Copy") { SafePasteboard.copySensitive(filtered.joined(separator: "\n")) }
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .textCase(nil)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(groupedListBackground)
        .zdrSoftScrollEdge()
        .refreshable(action: model.refreshTelemetry)
        .navigationTitle("Activity and Logs")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: model.triggerRefreshTelemetry) { Image(systemName: "arrow.clockwise") }
                    .disabled(model.isLoading)
                    .accessibilityLabel(Text("Refresh activity and logs"))
            }
        }
        .task {
            if model.stats == nil && model.logLines.isEmpty {
                await model.refreshTelemetry()
            }
        }
    }

    @ViewBuilder
    private func telemetryMeters(stats: CloudSandboxStats) -> some View {
        let box = model.box
        let memoryTotalBytes: UInt64 = stats.effectiveMemoryTotalBytes
            ?? UInt64((box?.memMiB ?? box?.parsedSize?.memMiB ?? 4096)) * 1024 * 1024
        let memoryUsedBytes = stats.effectiveMemoryUsedBytes ?? 0
        let memoryFraction = Self.clampedFraction(used: memoryUsedBytes, total: memoryTotalBytes)

        let diskTotalBytes: UInt64 = UInt64(box?.diskGiB ?? box?.parsedSize?.diskGiB ?? 64) * 1024 * 1024 * 1024
        let diskUsedBytes = stats.effectiveDiskUsedBytes ?? UInt64(max(0, box?.diskBytes ?? 0))
        let diskFraction = Self.clampedFraction(used: diskUsedBytes, total: diskTotalBytes)

        let cpuCount = Double(max(1, box?.vcpus ?? box?.parsedSize?.vcpus ?? 2))
        let load1m = stats.effectiveLoadAvg1m ?? 0.0
        let cpuFraction = min(1.0, max(0.0, load1m / cpuCount))

        VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
            meterRow(title: "CPU load", detail: String(format: "%.2f / %.0f vCPU", load1m, cpuCount), fraction: cpuFraction)
            meterRow(title: "Memory", detail: "\(CloudSandboxDetailSheetView.formatByteCount(memoryUsedBytes)) / \(CloudSandboxDetailSheetView.formatByteCount(memoryTotalBytes))", fraction: memoryFraction)
            meterRow(title: "Disk", detail: "\(CloudSandboxDetailSheetView.formatByteCount(diskUsedBytes)) / \(CloudSandboxDetailSheetView.formatByteCount(diskTotalBytes))", fraction: diskFraction)
        }
        .padding(.vertical, 4)
        .listRowBackground(groupedRowBackground)

        if let procs = stats.effectiveProcessCount {
            HStack {
                Text("Processes").foregroundStyle(ZDRColor.inkPrimary)
                Spacer()
                Text("\(procs)").font(.subheadline.monospacedDigit()).foregroundStyle(ZDRColor.inkSecondary)
            }
            .listRowBackground(groupedRowBackground)
        }

        if let uptime = stats.effectiveUptimeSeconds {
            HStack {
                Text("Uptime").foregroundStyle(ZDRColor.inkPrimary)
                Spacer()
                Text(CloudSandboxDetailSheetView.formatDuration(seconds: uptime))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(ZDRColor.inkSecondary)
            }
            .listRowBackground(groupedRowBackground)
        }
    }

    private func meterRow(title: String, detail: String, fraction: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(ZDRColor.inkPrimary)
                Spacer()
                Text(detail).font(.caption.monospacedDigit()).foregroundStyle(ZDRColor.inkSecondary)
            }
            ProgressView(value: fraction)
                .tint(fraction > 0.85 ? ZDRColor.warning : ZDRColor.positive)
        }
    }

    nonisolated static func clampedFraction(used: UInt64, total: UInt64) -> Double {
        guard total > 0 else { return 0 }
        return min(1.0, max(0.0, Double(used) / Double(total)))
    }
}

// MARK: - Subview 4: Desktop Preview

@MainActor
@Observable
final class SandboxDesktopPreviewViewModel {
    let coordinator: HarnessCoordinator
    let boxID: String

    var pngData: Data? {
        didSet {
            pngVersion &+= 1
        }
    }
    private(set) var pngVersion: UInt64 = 0
    var isLoading: Bool = false
    var errorMessage: String?
    var lightboxPayload: LightboxImagePayload?

    init(coordinator: HarnessCoordinator, boxID: String, initialPNGData: Data? = nil) {
        self.coordinator = coordinator
        self.boxID = boxID
        self.pngData = initialPNGData
        self.pngVersion = initialPNGData == nil ? 0 : 1
    }

    func openZoomLightbox() {
        guard let pngData else { return }
        lightboxPayload = LightboxImagePayload(
            id: "sandbox-desktop-\(boxID)",
            prompt: "Desktop Preview",
            styleLabel: "Desktop",
            imageData: pngData,
            messageID: nil,
            imageItemID: nil
        )
    }

    func triggerRefreshScreenshot() {
        Task { await refreshScreenshot() }
    }

    func refreshScreenshot() async {
        guard !coordinator.isRunningQAScene else { return }
        isLoading = true
        errorMessage = nil
        do {
            pngData = try await coordinator.fetchCloudSandboxScreenshot(identifier: boxID)
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

struct SandboxDesktopPreviewSubView: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var model: SandboxDesktopPreviewViewModel
    #if canImport(UIKit)
    @State private var decodedImage: UIImage?
    #endif
    @State private var isDecodingPreview = false

    init(model: SandboxDesktopPreviewViewModel) {
        _model = State(initialValue: model)
    }

    init(coordinator: HarnessCoordinator, boxID: String, initialPNGData: Data? = nil) {
        _model = State(
            initialValue: SandboxDesktopPreviewViewModel(
                coordinator: coordinator,
                boxID: boxID,
                initialPNGData: initialPNGData
            )
        )
    }

    private var groupedListBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    var body: some View {
        ScrollView {
            VStack(spacing: ZDRSpacing.md) {
                if let errorMessage = model.errorMessage, !errorMessage.isEmpty {
                    ZDRSectionNotice(
                        systemImage: "exclamationmark.triangle",
                        message: errorMessage,
                        tone: .danger,
                        actionTitle: "Retry",
                        onAction: model.triggerRefreshScreenshot
                    )
                }

                #if canImport(UIKit)
                if (model.isLoading && decodedImage == nil) || (model.pngData != nil && decodedImage == nil && isDecodingPreview) {
                    ProgressView("Capturing desktop preview...").padding(.vertical, ZDRSpacing.xl)
                } else if let image = decodedImage {
                    Button(action: model.openZoomLightbox) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: ZDRRadius.card, style: .continuous))
                            .zdrHairlineBorder(in: RoundedRectangle(cornerRadius: ZDRRadius.card, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Desktop preview. Double tap to zoom."))

                    Text("Tap the preview to zoom in.")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkTertiary)
                } else {
                    ContentUnavailableView(
                        "No preview available",
                        systemImage: "macwindow",
                        description: Text("Refresh to capture the current desktop screen.")
                    )
                }
                #else
                ContentUnavailableView(
                    "No preview available",
                    systemImage: "macwindow",
                    description: Text("Refresh to capture the current desktop screen.")
                )
                #endif
            }
            .padding(ZDRSpacing.screenMargin)
        }
        .background(groupedListBackground)
        .navigationTitle("Desktop Preview")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: model.triggerRefreshScreenshot) { Image(systemName: "arrow.clockwise") }
                    .disabled(model.isLoading)
                    .accessibilityLabel(Text("Refresh desktop preview"))
            }
        }
        .fullScreenCover(item: $model.lightboxPayload) { ImageLightboxView(payload: $0) }
        .task {
            if model.pngData == nil {
                await model.refreshScreenshot()
            }
        }
        .task(id: model.pngVersion) {
            #if canImport(UIKit)
            guard let pngData = model.pngData, !pngData.isEmpty else {
                decodedImage = nil
                isDecodingPreview = false
                return
            }
            isDecodingPreview = true
            let image = await ZDRDecodedImageCache.shared.loadImageAsync(
                forKey: "sandbox-desktop-\(model.boxID)",
                data: pngData,
                bucket: .card768
            )
            guard !Task.isCancelled else { return }
            decodedImage = image
            isDecodingPreview = false
            #endif
        }
    }
}

// MARK: - Subview 5: Snapshots

@MainActor
@Observable
final class SandboxSnapshotsViewModel {
    let coordinator: HarnessCoordinator
    let boxID: String
    let boxName: String

    var showCreateSnapshotAlert = false
    var newSnapshotName = ""
    var renamingSnapshot: CloudSandboxSnapshot?
    var renameSnapshotDraft = ""
    var restoreSnapshotTarget: CloudSandboxSnapshot?
    var isWorking = false
    var errorMessage: String?
    var selectionTick = 0

    init(coordinator: HarnessCoordinator, boxID: String, boxName: String) {
        self.coordinator = coordinator
        self.boxID = boxID
        self.boxName = boxName
    }

    var boxSnapshots: [CloudSandboxSnapshot] {
        coordinator.cloudSandboxSnapshots.filter { $0.sourceBox == boxName || $0.sourceBox == boxID }
    }

    var otherAccountSnapshots: [CloudSandboxSnapshot] {
        coordinator.cloudSandboxSnapshots.filter { $0.sourceBox != boxName && $0.sourceBox != boxID }
    }

    func dismissError() { errorMessage = nil }

    func loadSnapshotsIfNeeded() async {
        guard !coordinator.isRunningQAScene else { return }
        await coordinator.loadCloudSandboxSnapshots()
    }

    func takeSnapshot(name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && !CloudSandboxValidator.isValidSnapshotName(trimmed) {
            errorMessage = "Snapshot names may use up to 48 letters, numbers, dots, underscores, or hyphens."
            return
        }
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            _ = try await coordinator.createCloudSandboxSnapshot(
                identifier: boxID,
                name: trimmed.isEmpty ? nil : trimmed
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func renameSnapshot(_ snapshot: CloudSandboxSnapshot, newName: String) async {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CloudSandboxValidator.isValidSnapshotName(trimmed) else {
            errorMessage = "Snapshot names may use up to 48 letters, numbers, dots, underscores, or hyphens."
            return
        }
        renamingSnapshot = nil
        do {
            _ = try await coordinator.renameCloudSandboxSnapshot(identifier: snapshot.name, newName: trimmed)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteSnapshot(_ snapshot: CloudSandboxSnapshot) async {
        do {
            try await coordinator.deleteCloudSandboxSnapshot(identifier: snapshot.id)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct SandboxSnapshotsSubView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled
    @State private var model: SandboxSnapshotsViewModel

    init(model: SandboxSnapshotsViewModel) {
        _model = State(initialValue: model)
    }

    init(coordinator: HarnessCoordinator, boxID: String, boxName: String) {
        _model = State(initialValue: SandboxSnapshotsViewModel(coordinator: coordinator, boxID: boxID, boxName: boxName))
    }

    private var groupedListBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    private var groupedRowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    var body: some View {
        List {
            if let errorMessage = model.errorMessage, !errorMessage.isEmpty {
                Section {
                    ZDRSectionNotice(
                        systemImage: "exclamationmark.triangle",
                        message: errorMessage,
                        tone: .danger,
                        actionTitle: "Dismiss",
                        onAction: model.dismissError
                    )
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    .listRowBackground(Color.clear)
                }
            }

            Section {
                Button {
                    model.selectionTick += 1
                    model.newSnapshotName = ""
                    model.showCreateSnapshotAlert = true
                } label: {
                    HStack(spacing: ZDRSpacing.sm) {
                        Image(systemName: "plus.circle.fill").foregroundStyle(ZDRColor.positive)
                        Text("Take snapshot").font(.body.weight(.medium)).foregroundStyle(ZDRColor.inkPrimary)
                        Spacer()
                        if model.isWorking { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(model.isWorking)
                .listRowBackground(groupedRowBackground)
                .accessibilityIdentifier("sandbox.snapshots.takeButton")
            }

            Section {
                if model.boxSnapshots.isEmpty {
                    Text("No snapshots taken from \(model.boxName) yet.")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .listRowBackground(groupedRowBackground)
                } else {
                    ForEach(model.boxSnapshots) { snapshot in
                        snapshotRow(snapshot, allowMutate: true)
                    }
                }
            } header: {
                Text("This sandbox").font(.footnote.weight(.medium)).foregroundStyle(ZDRColor.inkSecondary).textCase(nil)
            }

            if !model.otherAccountSnapshots.isEmpty {
                Section {
                    ForEach(model.otherAccountSnapshots) { snapshot in
                        snapshotRow(snapshot, allowMutate: true)
                    }
                } header: {
                    Text("All account snapshots").font(.footnote.weight(.medium)).foregroundStyle(ZDRColor.inkSecondary).textCase(nil)
                }
            }

            if !model.coordinator.cloudSandboxGallerySnapshots.isEmpty {
                Section {
                    ForEach(model.coordinator.cloudSandboxGallerySnapshots) { snapshot in
                        snapshotRow(snapshot, allowMutate: false)
                    }
                } header: {
                    Text("Gallery").font(.footnote.weight(.medium)).foregroundStyle(ZDRColor.inkSecondary).textCase(nil)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(groupedListBackground)
        .zdrSoftScrollEdge()
        .refreshable(action: model.loadSnapshotsIfNeeded)
        .navigationTitle("Snapshots")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Take snapshot", isPresented: $model.showCreateSnapshotAlert) {
            TextField("Optional name (letters, numbers, . _ -)", text: $model.newSnapshotName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
            Button("Create") { Task { await model.takeSnapshot(name: model.newSnapshotName) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Captures the current disk and memory state of \(model.boxName).")
        }
        .alert(
            "Rename snapshot",
            isPresented: Binding(
                get: { model.renamingSnapshot != nil },
                set: { if !$0 { model.renamingSnapshot = nil } }
            ),
            presenting: model.renamingSnapshot
        ) { snapshot in
            renameSnapshotAlertActions(for: snapshot)
        }
        .sheet(item: $model.restoreSnapshotTarget, content: restoreSnapshotSheet)
        .task {
            if model.coordinator.cloudSandboxSnapshots.isEmpty {
                await model.loadSnapshotsIfNeeded()
            }
        }
        .zdrSensoryFeedback(.selection, trigger: model.selectionTick, enabled: hapticsEnabled)
    }

    internal func restoreSnapshotSheet(_ snapshot: CloudSandboxSnapshot) -> some View {
        CreateCloudSandboxSheetView(coordinator: model.coordinator, initialFromSnapshot: snapshot)
    }

    internal func handleBeginRenameSnapshot(_ snapshot: CloudSandboxSnapshot) {
        model.renameSnapshotDraft = snapshot.name
        model.renamingSnapshot = snapshot
    }

    internal func handleSaveRenamedSnapshot(_ snapshot: CloudSandboxSnapshot) {
        Task { await model.renameSnapshot(snapshot, newName: model.renameSnapshotDraft) }
    }

    internal func handleDeleteSnapshot(_ snapshot: CloudSandboxSnapshot) {
        Task { await model.deleteSnapshot(snapshot) }
    }

    @ViewBuilder
    internal func renameSnapshotAlertActions(for snapshot: CloudSandboxSnapshot) -> some View {
        TextField("Snapshot name", text: $model.renameSnapshotDraft)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(true)
        Button("Save") { handleSaveRenamedSnapshot(snapshot) }
        Button("Cancel", role: .cancel) { model.renamingSnapshot = nil }
    }

    @ViewBuilder
    internal func snapshotMenuContent(for snapshot: CloudSandboxSnapshot, allowMutate: Bool) -> some View {
        Button { model.restoreSnapshotTarget = snapshot } label: {
            Label("New sandbox from snapshot", systemImage: "plus.square.on.square")
        }
        if allowMutate {
            Button { handleBeginRenameSnapshot(snapshot) } label: {
                Label("Rename", systemImage: "pencil")
            }
            Button(role: .destructive) { handleDeleteSnapshot(snapshot) } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private func snapshotRow(_ snapshot: CloudSandboxSnapshot, allowMutate: Bool) -> some View {
        let subtitle = CreateCloudSandboxSheetView.snapshotSubtitle(for: snapshot)

        return HStack(spacing: ZDRSpacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(snapshot.displayName).font(.body).foregroundStyle(ZDRColor.inkPrimary).lineLimit(1).truncationMode(.middle)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.footnote).foregroundStyle(ZDRColor.inkSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Menu {
                snapshotMenuContent(for: snapshot, allowMutate: allowMutate)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.body)
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .frame(width: 32, height: 32)
            }
            .accessibilityLabel(Text("Snapshot actions for \(snapshot.displayName)"))
        }
        .listRowBackground(groupedRowBackground)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if allowMutate {
                Button(role: .destructive) { Task { await model.deleteSnapshot(snapshot) } } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
    }
}

// MARK: - Subview 6: Ports

@MainActor
@Observable
final class SandboxPortsViewModel {
    let coordinator: HarnessCoordinator
    let boxID: String

    var ports: [CloudSandboxPort]
    var isLoading: Bool = false
    var errorMessage: String?
    var copiedPort: Int?
    var showExposeSheet: Bool = false
    var selectionTick = 0
    private var copiedPortResetTask: Task<Void, Never>?

    init(coordinator: HarnessCoordinator, boxID: String, initialPorts: [CloudSandboxPort]? = nil) {
        self.coordinator = coordinator
        self.boxID = boxID
        self.ports = initialPorts ?? coordinator.cloudSandbox(forIdentifier: boxID)?.ports ?? []
    }

    func copyURL(for port: CloudSandboxPort, resetDelay: Duration = .milliseconds(1800)) {
        guard !port.url.isEmpty else { return }
        selectionTick += 1
        SafePasteboard.copySensitive(port.url)
        copiedPort = port.port
        copiedPortResetTask?.cancel()
        let portNumber = port.port
        copiedPortResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: resetDelay)
            guard !Task.isCancelled, let self, self.copiedPort == portNumber else { return }
            self.copiedPort = nil
        }
    }

    func cancelCopyReset() {
        copiedPortResetTask?.cancel()
        copiedPortResetTask = nil
    }

    func dismissError() { errorMessage = nil }

    func refreshPorts() async {
        guard !coordinator.isRunningQAScene else { return }
        isLoading = true
        errorMessage = nil
        do {
            ports = try await coordinator.listCloudSandboxPorts(identifier: boxID)
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    func exposePort(_ portNumber: Int, access: CloudSandboxPort.Access) async throws {
        let created = try await coordinator.setCloudSandboxPort(
            identifier: boxID,
            port: portNumber,
            access: access
        )
        var next = ports.filter { $0.port != created.port }
        next.append(created)
        next.sort { $0.port < $1.port }
        ports = next
    }

    func updateAccess(for port: CloudSandboxPort, makePublic: Bool) async {
        guard !CloudSandboxValidator.isPrivateOnlyPort(port.port) else { return }
        let nextAccess: CloudSandboxPort.Access = makePublic ? .public : .private
        do {
            let updated = try await coordinator.setCloudSandboxPort(
                identifier: boxID,
                port: port.port,
                access: nextAccess
            )
            if let idx = ports.firstIndex(where: { $0.port == updated.port }) {
                ports[idx] = updated
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deletePort(_ portNumber: Int) async {
        do {
            try await coordinator.deleteCloudSandboxPort(identifier: boxID, port: portNumber)
            ports.removeAll { $0.port == portNumber }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct SandboxPortsSubView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled
    @State private var model: SandboxPortsViewModel

    init(model: SandboxPortsViewModel) {
        _model = State(initialValue: model)
    }

    init(coordinator: HarnessCoordinator, boxID: String, initialPorts: [CloudSandboxPort]? = nil) {
        _model = State(
            initialValue: SandboxPortsViewModel(coordinator: coordinator, boxID: boxID, initialPorts: initialPorts)
        )
    }

    private var groupedListBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    private var groupedRowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    var body: some View {
        List {
            if let errorMessage = model.errorMessage, !errorMessage.isEmpty {
                Section {
                    ZDRSectionNotice(
                        systemImage: "exclamationmark.triangle",
                        message: errorMessage,
                        tone: .danger,
                        actionTitle: "Dismiss",
                        onAction: model.dismissError
                    )
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    .listRowBackground(Color.clear)
                }
            }

            Section {
                Button {
                    model.selectionTick += 1
                    model.showExposeSheet = true
                } label: {
                    HStack(spacing: ZDRSpacing.sm) {
                        Image(systemName: "plus.circle.fill").foregroundStyle(ZDRColor.positive)
                        Text("Expose port").font(.body.weight(.medium)).foregroundStyle(ZDRColor.inkPrimary)
                    }
                }
                .listRowBackground(groupedRowBackground)
                .accessibilityIdentifier("sandbox.ports.exposeButton")
            }

            Section {
                if model.isLoading && model.ports.isEmpty {
                    ProgressView("Loading ports...").listRowBackground(groupedRowBackground)
                } else if model.ports.isEmpty {
                    Text("No ports are exposed on this sandbox.").font(.footnote).foregroundStyle(ZDRColor.inkSecondary)
                        .listRowBackground(groupedRowBackground)
                } else {
                    ForEach(model.ports) { port in
                        portRow(port)
                    }
                }
            } header: {
                Text("Exposed ports").font(.footnote.weight(.medium)).foregroundStyle(ZDRColor.inkSecondary).textCase(nil)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(groupedListBackground)
        .zdrSoftScrollEdge()
        .refreshable(action: model.refreshPorts)
        .navigationTitle("Ports")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $model.showExposeSheet, content: exposePortSheet)
        .task { await model.refreshPorts() }
        .onDisappear { model.cancelCopyReset() }
        .zdrSensoryFeedback(.selection, trigger: model.selectionTick, enabled: hapticsEnabled)
    }

    internal func exposePortSheet() -> some View {
        SandboxExposePortSheet(onExpose: model.exposePort)
    }

    internal func handleOpenPublicPortURL(_ url: URL, urlOpener: ((URL) -> Void)? = nil) {
        model.selectionTick += 1
        ZDRURLOpening.open(url, using: openURL, override: urlOpener)
    }

    internal func handleDeletePort(_ portNumber: Int) {
        Task { await model.deletePort(portNumber) }
    }

    private func portRow(_ port: CloudSandboxPort) -> some View {
        let isPrivateOnly = CloudSandboxValidator.isPrivateOnlyPort(port.port)
        let isPublicBinding = Binding<Bool>(
            get: { port.access == .public },
            set: { makePublic in Task { await model.updateAccess(for: port, makePublic: makePublic) } }
        )
        let validatedPublicURL: ValidatedExternalURL? = port.access == .public
            ? SafeURLValidator.validateExternalLink(port.url)
            : nil

        return VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
            if isPrivateOnly {
                HStack {
                    Text("Port \(port.port)")
                        .font(.body.monospacedDigit().weight(.medium))
                        .foregroundStyle(ZDRColor.inkPrimary)
                    Spacer()
                    Text("Private only")
                        .font(.caption)
                        .foregroundStyle(ZDRColor.inkTertiary)
                }
            } else if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                    Text("Port \(port.port)")
                        .font(.body.monospacedDigit().weight(.medium))
                        .foregroundStyle(ZDRColor.inkPrimary)
                    Toggle(isOn: isPublicBinding) {
                        Text("Public URL")
                            .font(.subheadline)
                            .foregroundStyle(ZDRColor.inkSecondary)
                    }
                    .tint(ZDRColor.positive)
                    .accessibilityLabel(Text("Public URL for port \(port.port)"))
                }
            } else {
                HStack(spacing: ZDRSpacing.sm) {
                    Text("Port \(port.port)")
                        .font(.body.monospacedDigit().weight(.medium))
                        .foregroundStyle(ZDRColor.inkPrimary)
                    Spacer(minLength: ZDRSpacing.xs)
                    Toggle(isOn: isPublicBinding) {
                        Text("Public URL")
                            .font(.subheadline)
                            .foregroundStyle(ZDRColor.inkSecondary)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .tint(ZDRColor.positive)
                    .accessibilityLabel(Text("Public URL for port \(port.port)"))
                }
            }

            if !port.url.isEmpty {
                HStack(alignment: .center, spacing: ZDRSpacing.sm) {
                    Button { model.copyURL(for: port) } label: {
                        HStack(spacing: 5) {
                            Text(port.url)
                                .font(.caption.monospaced())
                                .foregroundStyle(ZDRColor.inkSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Image(systemName: model.copiedPort == port.port ? "checkmark" : "doc.on.doc")
                                .font(.caption2)
                                .foregroundStyle(model.copiedPort == port.port ? ZDRColor.positive : ZDRColor.inkTertiary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(model.copiedPort == port.port ? "Copied URL for port \(port.port)" : "Copy URL for port \(port.port)"))
                    .accessibilityIdentifier("sandbox.ports.copy.\(port.port)")

                    if let validated = validatedPublicURL {
                        Button { handleOpenPublicPortURL(validated.url) } label: {
                            HStack(spacing: 4) {
                                Text("Open")
                                    .font(.caption.weight(.medium))
                                Image(systemName: "arrow.up.right")
                                    .font(.caption2.weight(.semibold))
                            }
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 36)
                            .background(ZDRColor.surface, in: Capsule())
                            .zdrHairlineBorder(in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Open public URL for port \(port.port)"))
                        .accessibilityIdentifier("sandbox.ports.open.\(port.port)")
                    }
                }
            }
        }
        .padding(.vertical, 2)
        .listRowBackground(groupedRowBackground)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) { handleDeletePort(port.port) } label: {
                Label("Remove", systemImage: "trash")
            }
        }
    }
}

@MainActor
@Observable
final class SandboxExposePortViewModel {
    let onExpose: @MainActor (Int, CloudSandboxPort.Access) async throws -> Void

    var portText: String = "3000"
    var access: CloudSandboxPort.Access = .private
    var isSubmitting: Bool = false
    var errorMessage: String?

    init(onExpose: @escaping @MainActor (Int, CloudSandboxPort.Access) async throws -> Void) {
        self.onExpose = onExpose
    }

    var parsedPort: Int? {
        Int(portText.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var isPortValid: Bool {
        parsedPort.map(CloudSandboxValidator.isValidExposePort) ?? false
    }

    var isPrivateOnly: Bool {
        parsedPort.map(CloudSandboxValidator.isPrivateOnlyPort) ?? false
    }

    func reconcilePrivateOnly() {
        if isPrivateOnly { access = .private }
    }

    func submit() async -> Bool {
        guard let port = parsedPort, isPortValid, !isSubmitting else { return false }
        let effectiveAccess: CloudSandboxPort.Access = isPrivateOnly ? .private : access
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }
        do {
            try await onExpose(port, effectiveAccess)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
}

struct SandboxExposePortSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @State private var model: SandboxExposePortViewModel

    init(model: SandboxExposePortViewModel) {
        _model = State(initialValue: model)
    }

    init(onExpose: @escaping @MainActor (Int, CloudSandboxPort.Access) async throws -> Void) {
        _model = State(initialValue: SandboxExposePortViewModel(onExpose: onExpose))
    }

    private var groupedListBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    private var groupedRowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    internal func handleSubmitExposePort() {
        Task { if await model.submit() { dismiss() } }
    }

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage = model.errorMessage {
                    Section {
                        ZDRSectionNotice(systemImage: "exclamationmark.triangle", message: errorMessage, tone: .danger)
                            .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                            .listRowBackground(Color.clear)
                    }
                }

                Section {
                    TextField("Port number", text: $model.portText)
                        .keyboardType(.numberPad)
                        .font(.body.monospacedDigit())
                        .listRowBackground(groupedRowBackground)
                        .accessibilityIdentifier("sandbox.exposePort.portField")

                    Picker("Access", selection: $model.access) {
                        Text("Private").tag(CloudSandboxPort.Access.private)
                        if !model.isPrivateOnly {
                            Text("Public").tag(CloudSandboxPort.Access.public)
                        }
                    }
                    .listRowBackground(groupedRowBackground)
                } footer: {
                    Text("Allowed ports: 80 or 1024 to 65535. Desktop streaming ports stay private.")
                        .font(.footnote)
                        .foregroundStyle(model.isPortValid || model.portText.isEmpty ? ZDRColor.inkTertiary : ZDRColor.dangerText)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(groupedListBackground)
            .navigationTitle("Expose port")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(model.isSubmitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Expose", action: handleSubmitExposePort)
                        .disabled(!model.isPortValid || model.isSubmitting)
                        .accessibilityIdentifier("sandbox.exposePort.submitButton")
                }
            }
            .onChange(of: model.portText) { _, _ in model.reconcilePrivateOnly() }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Subview 7: Network Access

@MainActor
@Observable
final class SandboxNetworkViewModel {
    let coordinator: HarnessCoordinator
    let boxID: String

    var mode: CloudSandboxEgressPolicy.Mode = .allowAll
    var allowEntries: [String] = []
    var denyEntries: [String] = []
    var newAllowEntry: String = ""
    var newDenyEntry: String = ""
    var isLoading: Bool = false
    var isSaving: Bool = false
    var errorMessage: String?
    var statusMessage: String?
    var selectionTick = 0

    init(coordinator: HarnessCoordinator, boxID: String, initialPolicy: CloudSandboxEgressPolicy? = nil) {
        self.coordinator = coordinator
        self.boxID = boxID
        if let initialPolicy {
            self.mode = initialPolicy.mode
            self.allowEntries = initialPolicy.allow
            self.denyEntries = initialPolicy.deny
        }
    }

    func dismissError() { errorMessage = nil }
    func dismissStatus() { statusMessage = nil }

    func appendAllowEntry() {
        let cleaned = newAllowEntry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        if !allowEntries.contains(cleaned) { allowEntries.append(cleaned) }
        newAllowEntry = ""
        selectionTick += 1
    }

    func appendDenyEntry() {
        let cleaned = newDenyEntry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        if !denyEntries.contains(cleaned) { denyEntries.append(cleaned) }
        newDenyEntry = ""
        selectionTick += 1
    }

    func removeAllowEntry(_ entry: String) {
        allowEntries.removeAll { $0 == entry }
    }

    func removeDenyEntry(_ entry: String) {
        denyEntries.removeAll { $0 == entry }
    }

    func loadPolicy() async {
        guard !coordinator.isRunningQAScene else { return }
        isLoading = true
        errorMessage = nil
        do {
            let policy = try await coordinator.fetchCloudSandboxEgress(identifier: boxID)
            mode = policy.mode
            allowEntries = policy.allow
            denyEntries = policy.deny
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    func commitPendingEntries() {
        let cleanedAllow = newAllowEntry.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanedAllow.isEmpty {
            if !allowEntries.contains(cleanedAllow) { allowEntries.append(cleanedAllow) }
            newAllowEntry = ""
        }
        let cleanedDeny = newDenyEntry.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanedDeny.isEmpty {
            if !denyEntries.contains(cleanedDeny) { denyEntries.append(cleanedDeny) }
            newDenyEntry = ""
        }
    }

    func savePolicy() async {
        commitPendingEntries()
        isSaving = true
        errorMessage = nil
        statusMessage = nil
        let policy = CloudSandboxEgressPolicy(mode: mode, allow: allowEntries, deny: denyEntries)
        do {
            if !coordinator.isRunningQAScene {
                let saved = try await coordinator.updateCloudSandboxEgress(identifier: boxID, policy: policy)
                mode = saved.mode
                allowEntries = saved.allow
                denyEntries = saved.deny
            }
            statusMessage = "Network rules saved."
        } catch {
            errorMessage = error.localizedDescription
        }
        isSaving = false
    }
}

struct SandboxNetworkSubView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled
    @State private var model: SandboxNetworkViewModel

    init(model: SandboxNetworkViewModel) {
        _model = State(initialValue: model)
    }

    init(coordinator: HarnessCoordinator, boxID: String, initialPolicy: CloudSandboxEgressPolicy? = nil) {
        _model = State(
            initialValue: SandboxNetworkViewModel(
                coordinator: coordinator,
                boxID: boxID,
                initialPolicy: initialPolicy
            )
        )
    }

    private var groupedListBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    private var groupedRowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    var body: some View {
        List {
            if let errorMessage = model.errorMessage, !errorMessage.isEmpty {
                Section {
                    ZDRSectionNotice(
                        systemImage: "exclamationmark.triangle",
                        message: errorMessage,
                        tone: .danger,
                        actionTitle: "Dismiss",
                        onAction: model.dismissError
                    )
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    .listRowBackground(Color.clear)
                }
            }

            if let statusMessage = model.statusMessage, !statusMessage.isEmpty {
                Section {
                    ZDRSectionNotice(
                        systemImage: "checkmark.circle",
                        message: statusMessage,
                        tone: .positive,
                        actionTitle: "Dismiss",
                        onAction: model.dismissStatus
                    )
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    .listRowBackground(Color.clear)
                }
            }

            Section {
                Picker("Outbound policy", selection: $model.mode) {
                    ForEach(CloudSandboxEgressPolicy.Mode.allCases, id: \.self) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .listRowBackground(groupedRowBackground)
                .accessibilityIdentifier("sandbox.network.modePicker")
            } header: {
                Text("Outbound access").font(.footnote.weight(.medium)).foregroundStyle(ZDRColor.inkSecondary).textCase(nil)
            } footer: {
                Text("Private and loopback addresses are always blocked.").font(.footnote).foregroundStyle(ZDRColor.inkTertiary)
            }

            Section {
                HStack(spacing: ZDRSpacing.xs) {
                    TextField("Add domain or IP (e.g. api.github.com)", text: $model.newAllowEntry)
                        .font(.subheadline.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .submitLabel(.done)
                        .onSubmit(model.appendAllowEntry)
                        .accessibilityIdentifier("sandbox.network.allowField")
                    Button("Add", action: model.appendAllowEntry)
                        .disabled(model.newAllowEntry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .listRowBackground(groupedRowBackground)

                ForEach(model.allowEntries, id: \.self) { entry in
                    Text(entry)
                        .font(.subheadline.monospaced())
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .listRowBackground(groupedRowBackground)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) { model.removeAllowEntry(entry) } label: {
                                Label("Remove", systemImage: "trash")
                            }
                        }
                }
            } header: {
                Text("Allow list").font(.footnote.weight(.medium)).foregroundStyle(ZDRColor.inkSecondary).textCase(nil)
            }

            Section {
                HStack(spacing: ZDRSpacing.xs) {
                    TextField("Add blocked domain or IP", text: $model.newDenyEntry)
                        .font(.subheadline.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .submitLabel(.done)
                        .onSubmit(model.appendDenyEntry)
                        .accessibilityIdentifier("sandbox.network.denyField")
                    Button("Add", action: model.appendDenyEntry)
                        .disabled(model.newDenyEntry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .listRowBackground(groupedRowBackground)

                ForEach(model.denyEntries, id: \.self) { entry in
                    Text(entry)
                        .font(.subheadline.monospaced())
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .listRowBackground(groupedRowBackground)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) { model.removeDenyEntry(entry) } label: {
                                Label("Remove", systemImage: "trash")
                            }
                        }
                }
            } header: {
                Text("Deny list").font(.footnote.weight(.medium)).foregroundStyle(ZDRColor.inkSecondary).textCase(nil)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(groupedListBackground)
        .zdrSoftScrollEdge()
        .navigationTitle("Network Access")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await model.savePolicy() } }
                    .disabled(model.isSaving || model.isLoading)
                    .accessibilityIdentifier("sandbox.network.saveButton")
            }
        }
        .task {
            if model.allowEntries.isEmpty && model.denyEntries.isEmpty {
                await model.loadPolicy()
            }
        }
        .zdrSensoryFeedback(.selection, trigger: model.selectionTick, enabled: hapticsEnabled)
    }
}
