import SwiftUI
import ZDRDesignSystem
import ZDRProtocol

/// Screen 2: Native 2-Axis Targets Sheet ("Where it runs" + "Model and reasoning").
/// Uses authentic `List(.insetGrouped)` elevation and borderless SF Symbols matching
/// `SettingsSheetView`. Switching models applies to the active target without ever
/// disconnecting a paired computer or Cloud Sandbox.
struct TargetsSheetView: View {
    @Bindable var coordinator: HarnessCoordinator

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @ScaledMetric(relativeTo: .body) private var iconColumnWidth: CGFloat = 24

    @State private var selectionTick = 0
    @State private var showAllModels: Bool
    @State private var isRefreshingSandboxes = false
    @State private var pendingStopSandbox: CloudSandboxSummary?
    @State private var pendingDeleteSandbox: CloudSandboxSummary?
    @State private var sandboxActionFeedback: String?
    @State private var remoteMicroVmHarness: PairedHarnessStatus?

    private let onRequestSheetTransition: ((ActiveCoordinatorSheet) -> Void)?

    init(
        coordinator: HarnessCoordinator,
        initialShowAllModels: Bool = false,
        initialSandboxFeedback: String? = nil,
        initialPendingStopSandbox: CloudSandboxSummary? = nil,
        initialPendingDeleteSandbox: CloudSandboxSummary? = nil,
        onRequestSheetTransition: ((ActiveCoordinatorSheet) -> Void)? = nil
    ) {
        self.coordinator = coordinator
        self.onRequestSheetTransition = onRequestSheetTransition
        _showAllModels = State(initialValue: initialShowAllModels)
        _sandboxActionFeedback = State(initialValue: initialSandboxFeedback)
        _pendingStopSandbox = State(initialValue: initialPendingStopSandbox)
        _pendingDeleteSandbox = State(initialValue: initialPendingDeleteSandbox)
    }

    private var groupedListBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    private var groupedRowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    private var iconSeparatorInset: CGFloat {
        iconColumnWidth + ZDRSpacing.sm
    }

    private var chatModels: [ZdrModelInfo] {
        coordinator.models.filter { !$0.isEmbedding }
    }

    private var displayedModels: [ZdrModelInfo] {
        guard !showAllModels && chatModels.count > 4 else {
            return chatModels
        }
        let primary = Array(chatModels.prefix(4))
        if !primary.contains(where: { $0.id == coordinator.selectedModelID }),
           let active = chatModels.first(where: { $0.id == coordinator.selectedModelID }) {
            return Array(primary.prefix(3)) + [active]
        }
        return primary
    }

    private var unpairedPeers: [DiscoveredHarnessPeer] {
        coordinator.discoveredPeers.filter { peer in
            !coordinator.pairedHarnesses.contains(where: { $0.id == peer.harnessID })
        }
    }

    private var showsCloudSandboxesSection: Bool {
        if coordinator.cloudBetaEnabled || !coordinator.cloudSandboxes.isEmpty { return true }
        guard coordinator.isCloudSignedIn else { return false }
        // Keep the section visible while the first list loads or after a failed
        // load so the loading row and retry notice are reachable.
        return coordinator.isLoadingCloudSandboxes || coordinator.cloudSandboxListError != nil
    }

    var body: some View {
        NavigationStack {
            List {
                whereItRunsSection
                if showsCloudSandboxesSection {
                    cloudSandboxesSection
                }
                pairedComputersSection
                if !unpairedPeers.isEmpty {
                    nearbyPeersSection
                }
                modelAndReasoningSection
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(ZDRSpacing.xs)
            .scrollContentBackground(.hidden)
            .background(groupedListBackground)
            .contentMargins(.bottom, ZDRSpacing.md, for: .scrollContent)
            .zdrSoftScrollEdge()
            .refreshable(action: refreshAllTargets)
            .navigationTitle("Targets")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: performDismiss) {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(Text("Close"))
                }
            }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                Button(action: performOpenPairingFromBottomBar) {
                    Label("Pair new device", systemImage: "qrcode.viewfinder")
                        .font(ZDRTypography.control)
                        .frame(maxWidth: .infinity, minHeight: ZDRSpacing.minTouchTarget)
                }
                .zdrSecondaryGlassButton()
                .accessibilityIdentifier("targets.pairNewButton")
                .padding(.horizontal, ZDRSpacing.screenMargin)
                .padding(.vertical, ZDRSpacing.sm)
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .confirmationDialog(
            "Stop sandbox?",
            isPresented: Binding(
                get: { pendingStopSandbox != nil },
                set: { if !$0 { pendingStopSandbox = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingStopSandbox
        ) { sandbox in
            stopSandboxDialogActions(for: sandbox)
        } message: { sandbox in
            Text("Stopping \(sandbox.name) ends any running processes in the sandbox. Your files on disk are kept.")
        }
        .confirmationDialog(
            "Delete sandbox?",
            isPresented: Binding(
                get: { pendingDeleteSandbox != nil },
                set: { if !$0 { pendingDeleteSandbox = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeleteSandbox
        ) { sandbox in
            deleteSandboxDialogActions(for: sandbox)
        } message: { sandbox in
            Text("This permanently deletes \(sandbox.name) and its local disk contents.")
        }
        .sheet(item: $remoteMicroVmHarness) { harness in
            RunInMicroVmSheetView(
                coordinator: coordinator,
                harnessID: harness.id,
                harnessName: harness.displayName
            )
        }
        .zdrSensoryFeedback(.selection, trigger: selectionTick, enabled: hapticsEnabled)
    }

    // MARK: - Section 1: Where It Runs

    private var whereItRunsSection: some View {
        let isCloudSelected = coordinator.activeTarget == .zdrCloud

        return Section {
            Button {
                selectionTick += 1
                Task { await coordinator.selectTarget(.zdrCloud) }
                dismiss()
            } label: {
                HStack(alignment: .center, spacing: ZDRSpacing.sm) {
                    rowIcon("cloud", color: isCloudSelected ? ZDRColor.positive : ZDRColor.inkSecondary)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("ZDR Cloud")
                            .font(.body.weight(isCloudSelected ? .medium : .regular))
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .fixedSize(horizontal: false, vertical: true)

                        Text(
                            coordinator.isCloudSignedIn
                                ? "Zero data retention active"
                                : "Sign in with your passkey to chat"
                        )
                        .font(.footnote)
                        .foregroundStyle(
                            coordinator.isCloudSignedIn && isCloudSelected
                                ? ZDRColor.positive
                                : ZDRColor.inkSecondary
                        )
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if isCloudSelected {
                        Image(systemName: "checkmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(ZDRColor.positive)
                            .accessibilityLabel(Text("Selected"))
                    }
                }
                .contentShape(Rectangle())
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14))
            .targetsIconSeparatorInset(iconSeparatorInset)
            .accessibilityIdentifier("targets.zdrCloudRow")
        } header: {
            sectionHeader("Where it runs")
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    // MARK: - Section 1b: Cloud Sandboxes

    private var cloudSandboxesSection: some View {
        Section {
            if let feedback = sandboxActionFeedback, !feedback.isEmpty {
                ZDRSectionNotice(
                    systemImage: "info.circle",
                    message: feedback,
                    tone: .neutral,
                    actionTitle: "Dismiss",
                    onAction: dismissSandboxFeedback
                )
                .listRowInsets(EdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14))
            }

            if let listError = coordinator.cloudSandboxListError, !listError.isEmpty {
                ZDRSectionNotice(
                    systemImage: "exclamationmark.triangle",
                    message: listError,
                    tone: .warning,
                    actionTitle: "Retry",
                    onAction: performRefreshCloudSandboxes,
                    secondaryActionTitle: "Dismiss",
                    onSecondaryAction: dismissCloudSandboxListError
                )
                .listRowInsets(EdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14))
                .accessibilityIdentifier("targets.sandboxListError")
            }

            if coordinator.cloudSandboxes.isEmpty {
                if coordinator.isLoadingCloudSandboxes {
                    HStack(spacing: ZDRSpacing.sm) {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(ZDRColor.inkSecondary)
                        Text("Checking cloud sandboxes...")
                            .font(.footnote)
                            .foregroundStyle(ZDRColor.inkSecondary)
                    }
                    .padding(.vertical, 2)
                    .accessibilityIdentifier("targets.sandboxListLoading")
                } else if coordinator.cloudSandboxListError == nil {
                    HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                        rowIcon("cube")
                            .padding(.top, 2)
                        Text(
                            coordinator.hasLoadedCloudSandboxes
                                ? "No cloud sandboxes found on this account yet."
                                : "Cloud sandboxes have not been loaded yet."
                        )
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)
                }
            } else {
                ForEach(coordinator.cloudSandboxes) { box in
                    cloudSandboxRow(box)
                        .targetsIconSeparatorInset(iconSeparatorInset)
                }
            }
        } header: {
            cloudSandboxesSectionHeader
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    internal func performRefreshCloudSandboxes() {
        selectionTick += 1
        Task {
            isRefreshingSandboxes = true
            await coordinator.refreshCloudSandboxes()
            isRefreshingSandboxes = false
        }
    }

    @MainActor
    internal func dismissCloudSandboxListError() {
        coordinator.cloudSandboxListError = nil
    }

    @ViewBuilder
    private var cloudSandboxesSectionHeader: some View {
        let refreshButton = Button(action: performRefreshCloudSandboxes) {
            HStack(spacing: 4) {
                if isRefreshingSandboxes || coordinator.isLoadingCloudSandboxes {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(ZDRColor.inkSecondary)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption2.weight(.semibold))
                }
                Text("Refresh")
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(ZDRColor.inkSecondary)
            .textCase(nil)
            .padding(.horizontal, ZDRSpacing.xxs)
            .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isRefreshingSandboxes || coordinator.isLoadingCloudSandboxes)
        .accessibilityIdentifier("targets.refreshSandboxesButton")

        let newButton = Button(action: handleTapNewSandbox) {
            HStack(spacing: 3) {
                Image(systemName: "plus")
                    .font(.caption2.weight(.semibold))
                Text("New")
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(ZDRColor.positive)
            .textCase(nil)
            .padding(.horizontal, ZDRSpacing.xxs)
            .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("targets.newSandboxButton")
        .accessibilityLabel(Text("New cloud sandbox"))

        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: ZDRSpacing.xxs) {
                sectionHeader("Cloud sandboxes")
                HStack(spacing: ZDRSpacing.sm) {
                    refreshButton
                    if coordinator.cloudBetaEnabled {
                        newButton
                    }
                    Spacer(minLength: 0)
                }
            }
        } else {
            HStack(spacing: ZDRSpacing.xxs) {
                sectionHeader("Cloud sandboxes")
                Spacer(minLength: ZDRSpacing.xs)
                refreshButton
                if coordinator.cloudBetaEnabled {
                    newButton
                }
            }
        }
    }

    private func cloudSandboxRow(_ box: CloudSandboxSummary) -> some View {
        let isSelected: Bool = {
            if case .cloudSandbox(let id, _) = coordinator.activeTarget {
                return id == box.id
            }
            return false
        }()
        let typedState = ZDRCloudSandboxState(rawState: box.state, errorMessage: box.stopReason)
        let statusColor = Self.statusColor(for: typedState)
        let detailSubtitle = Self.sandboxDetailLine(for: box)
        let canSnapshotOrFork = box.isRunning || box.isSuspended

        return HStack(alignment: .center, spacing: ZDRSpacing.xs) {
            Button {
                selectionTick += 1
                Task { await coordinator.selectTarget(.cloudSandbox(id: box.id, name: box.name)) }
                dismiss()
            } label: {
                HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                    Group {
                        if typedState.isTransitioning {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(statusColor)
                        } else {
                            Circle()
                                .fill(statusColor)
                                .frame(width: 9, height: 9)
                        }
                    }
                    .frame(width: iconColumnWidth, height: 20, alignment: .center)
                    .padding(.top, 2)
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: ZDRSpacing.xs) {
                            Text(box.name)
                                .font(.body.weight(isSelected ? .medium : .regular))
                                .foregroundStyle(ZDRColor.inkPrimary)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                                .truncationMode(.middle)

                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(ZDRColor.positive)
                                    .accessibilityLabel(Text("Selected"))
                            }
                        }

                        if dynamicTypeSize.isAccessibilitySize {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(box.displayStatus)
                                    .font(.footnote)
                                    .foregroundStyle(statusColor)
                                if let detailSubtitle {
                                    Text(detailSubtitle)
                                        .font(.caption)
                                        .foregroundStyle(ZDRColor.inkSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        } else {
                            HStack(spacing: 5) {
                                Text(box.displayStatus)
                                    .foregroundStyle(statusColor)
                                    .lineLimit(1)
                                if let detailSubtitle {
                                    Text("·")
                                        .foregroundStyle(ZDRColor.inkTertiary)
                                        .accessibilityHidden(true)
                                    Text(detailSubtitle)
                                        .foregroundStyle(ZDRColor.inkSecondary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                            }
                            .font(.footnote)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("targets.sandbox.\(box.name)")

            Button { performOpenSandboxDetail(box.id) } label: {
                Image(systemName: "info.circle")
                    .font(.body)
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("targets.sandboxInfo.\(box.id)")
            .accessibilityLabel(Text("Manage \(box.name)"))
        }
        .listRowInsets(EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 10))
        .contextMenu {
            sandboxContextMenuContent(for: box, canSnapshotOrFork: canSnapshotOrFork)
        }
    }

    @ViewBuilder
    internal func sandboxContextMenuContent(
        for box: CloudSandboxSummary,
        canSnapshotOrFork: Bool
    ) -> some View {
        Button { performOpenSandboxDetail(box.id) } label: {
            Label("Manage sandbox", systemImage: "slider.horizontal.3")
        }

        if box.isSuspended {
            Button { performSandboxLifecycle(box.id, action: .resume) } label: {
                Label("Resume", systemImage: "play.circle")
            }
        } else if box.isStopped || box.isFailed {
            Button { performSandboxLifecycle(box.id, action: .start) } label: {
                Label("Start", systemImage: "play.circle")
            }
        } else if box.isRunning {
            Button { performSandboxLifecycle(box.id, action: .suspend) } label: {
                Label("Suspend", systemImage: "pause.circle")
            }

            Button(role: .destructive) { performRequestStopSandbox(box) } label: {
                Label("Stop", systemImage: "stop.circle")
            }
        }

        if canSnapshotOrFork {
            Button { performTriggerSnapshot(box) } label: {
                Label("Take snapshot", systemImage: "square.stack")
            }

            Button { performTriggerFork(box) } label: {
                Label("Fork sandbox", systemImage: "doc.on.doc")
            }
        }

        Button(role: .destructive) { performRequestDeleteSandbox(box) } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    // MARK: - Section 1c: Paired Computers

    private var pairedComputersSection: some View {
        Section {
            if coordinator.pairedHarnesses.isEmpty {
                HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                    rowIcon("desktopcomputer")
                        .padding(.top, 2)
                    Text("Pair your Mac or Linux terminal to run local tasks privately from this device.")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            } else {
                ForEach(coordinator.pairedHarnesses) { harness in
                    harnessRow(harness)
                        .targetsIconSeparatorInset(iconSeparatorInset)
                }
            }
        } header: {
            sectionHeader("Paired computers")
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    private func harnessRow(_ harness: PairedHarnessStatus) -> some View {
        let isSelected: Bool = {
            if case .pairedHarness(let id) = coordinator.activeTarget {
                return id == harness.id
            }
            return false
        }()
        let iconName = harness.kind == .desktop ? "desktopcomputer" : "terminal"
        let iconColor = harness.isOnline ? ZDRColor.positive : ZDRColor.inkSecondary
        let statusColor = harness.isOnline ? ZDRColor.positive : ZDRColor.inkTertiary

        return HStack(alignment: .top, spacing: ZDRSpacing.xxs) {
            Button { performSelectHarness(harness.id) } label: {
                HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                    rowIcon(iconName, color: iconColor)
                        .padding(.top, 2)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: ZDRSpacing.xs) {
                            Text(harness.displayName)
                                .font(.body.weight(isSelected ? .medium : .regular))
                                .foregroundStyle(ZDRColor.inkPrimary)
                                .fixedSize(horizontal: false, vertical: true)

                            Spacer(minLength: ZDRSpacing.xs)

                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(ZDRColor.positive)
                                    .accessibilityLabel(Text("Selected"))
                            }
                        }

                        harnessStatusLine(harness, statusColor: statusColor)

                        if harness.isOnline, let location = harness.locationLine {
                            Text(location)
                                .font(.caption.monospaced())
                                .foregroundStyle(ZDRColor.inkSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("targets.harness.\(harness.displayName)")

            Menu {
                Button {
                    remoteMicroVmHarness = harness
                } label: {
                    Label("Run in MicroVM", systemImage: "cube")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.body)
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("More actions for \(harness.displayName)"))
            .accessibilityIdentifier("targets.harness.menu.\(harness.displayName)")
        }
        .listRowInsets(EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14))
        .contextMenu {
            Button {
                remoteMicroVmHarness = harness
            } label: {
                Label("Run in MicroVM", systemImage: "cube")
            }
        }
    }

    @ViewBuilder
    private func harnessStatusLine(_ harness: PairedHarnessStatus, statusColor: Color) -> some View {
        let secondaryLabel: (text: String, color: Color)? = {
            if harness.hasPendingApproval {
                return ("Approval waiting", ZDRColor.warning)
            }
            if let activeStatus = harness.activeStatusText, !activeStatus.isEmpty {
                return (activeStatus, ZDRColor.inkSecondary)
            }
            return nil
        }()

        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                Text(harness.connectionLabel)
                    .font(.footnote)
                    .foregroundStyle(statusColor)
                if let secondary = secondaryLabel {
                    Text(secondary.text)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(secondary.color)
                }
            }
        } else {
            HStack(spacing: 5) {
                Text(harness.connectionLabel)
                    .foregroundStyle(statusColor)
                    .lineLimit(1)
                if let secondary = secondaryLabel {
                    Text("·")
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .accessibilityHidden(true)
                    Text(secondary.text)
                        .foregroundStyle(secondary.color)
                        .lineLimit(1)
                }
            }
            .font(.footnote.monospacedDigit())
        }
    }

    // MARK: - Section 1d: Nearby on Wi-Fi

    internal func handleNearbyPeerTap() {
        selectionTick += 1
        openPairingSheet()
    }

    private var nearbyPeersSection: some View {
        Section {
            ForEach(unpairedPeers) { peer in
                Button(action: handleNearbyPeerTap) {
                    HStack(spacing: ZDRSpacing.sm) {
                        rowIcon(peer.kind == .desktop ? "desktopcomputer" : "terminal")

                        VStack(alignment: .leading, spacing: 2) {
                            Text(peer.displayName)
                                .font(.body)
                                .foregroundStyle(ZDRColor.inkPrimary)
                            Text("Available to pair")
                                .font(.footnote)
                                .foregroundStyle(ZDRColor.inkSecondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Image(systemName: "qrcode.viewfinder")
                            .font(.subheadline)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .targetsIconSeparatorInset(iconSeparatorInset)
                .accessibilityIdentifier("targets.nearbyPeer.\(peer.id)")
            }
        } header: {
            sectionHeader("Nearby on Wi-Fi")
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    // MARK: - Section 2: Model and Reasoning (Applies to Active Target)

    private var modelAndReasoningSection: some View {
        let supportedEfforts = coordinator.activeModelSupportedReasoningEfforts

        return Section {
            currentModelNavigationRow
            if !supportedEfforts.isEmpty {
                reasoningPickerRow(supportedEfforts: supportedEfforts)
                    .targetsIconSeparatorInset(iconSeparatorInset)
            }
        } header: {
            sectionHeader("Model and reasoning")
        } footer: {
            sectionFooter(Self.modelSectionFooter(for: coordinator.activeTarget, targetName: coordinator.targetDisplayName))
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    /// One calm summary row into the grouped, searchable model browser. This
    /// replaces the old inline four-row list and keeps the Targets sheet about
    /// destinations, not a second copy of the model catalog.
    private var currentModelNavigationRow: some View {
        NavigationLink {
            CloudModelPickerView(coordinator: coordinator)
        } label: {
            HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                rowIcon("cpu", color: ZDRColor.inkSecondary)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Model")
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                    Text(coordinator.activeModelDisplayName)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let model = chatModels.first(where: { $0.id == coordinator.selectedModelID }) {
                        Text(model.routeDescription)
                            .font(.footnote)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(CloudModelCatalogPresentation.capabilityLine(for: model))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(ZDRColor.inkTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .targetsIconSeparatorInset(iconSeparatorInset)
        .accessibilityIdentifier("targets.modelPickerRow")
    }

    func selectActiveTargetModelRow(_ model: ZdrModelInfo) {
        selectionTick += 1
        Task { await coordinator.selectModelForActiveTarget(model.id) }
        dismiss()
    }

    @MainActor
    static func executeSandboxSnapshot(
        _ box: CloudSandboxSummary,
        coordinator: HarnessCoordinator
    ) async -> String {
        do {
            let snap = try await coordinator.createCloudSandboxSnapshot(identifier: box.id)
            return "Saved snapshot \(snap.displayName)."
        } catch {
            return error.localizedDescription
        }
    }

    @MainActor
    static func executeSandboxFork(
        _ box: CloudSandboxSummary,
        coordinator: HarnessCoordinator
    ) async -> String? {
        do {
            let forked = try await coordinator.forkCloudSandbox(identifier: box.id)
            return forked.first.map { "Forked \($0.name)." }
        } catch {
            return error.localizedDescription
        }
    }

    @MainActor
    static func executeSandboxDelete(
        _ box: CloudSandboxSummary,
        coordinator: HarnessCoordinator
    ) async -> String? {
        do {
            try await coordinator.deleteCloudSandbox(identifier: box.id)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    internal func performDismiss() {
        dismiss()
    }

    internal func performOpenPairingFromBottomBar() {
        selectionTick += 1
        openPairingSheet()
    }

    internal func performOpenSandboxDetail(_ boxID: String) {
        selectionTick += 1
        openSandboxDetailSheet(boxID: boxID)
    }

    internal func performSandboxLifecycle(_ boxID: String, action: CloudSandboxLifecycleAction) {
        selectionTick += 1
        Task { await coordinator.performCloudSandboxLifecycle(identifier: boxID, action: action) }
    }

    internal func performRequestStopSandbox(_ box: CloudSandboxSummary) {
        selectionTick += 1
        pendingStopSandbox = box
    }

    internal func performConfirmStopSandbox(_ sandbox: CloudSandboxSummary) {
        pendingStopSandbox = nil
        selectionTick += 1
        Task { await coordinator.performCloudSandboxLifecycle(identifier: sandbox.id, action: .stop) }
    }

    internal func performCancelStopSandbox() {
        pendingStopSandbox = nil
    }

    internal func performRequestDeleteSandbox(_ box: CloudSandboxSummary) {
        selectionTick += 1
        pendingDeleteSandbox = box
    }

    internal func performConfirmDeleteSandbox(_ sandbox: CloudSandboxSummary) {
        pendingDeleteSandbox = nil
        selectionTick += 1
        Task { await performDeleteSandbox(sandbox) }
    }

    internal func performCancelDeleteSandbox() {
        pendingDeleteSandbox = nil
    }

    internal func performTriggerSnapshot(_ box: CloudSandboxSummary) {
        selectionTick += 1
        Task { await performSnapshotSandbox(box) }
    }

    internal func performTriggerFork(_ box: CloudSandboxSummary) {
        selectionTick += 1
        Task { await performForkSandbox(box) }
    }

    internal func performSelectHarness(_ harnessID: String) {
        selectionTick += 1
        Task { await coordinator.selectTarget(.pairedHarness(id: harnessID)) }
        dismiss()
    }

    internal func performSnapshotSandbox(_ box: CloudSandboxSummary) async {
        sandboxActionFeedback = await Self.executeSandboxSnapshot(box, coordinator: coordinator)
    }

    internal func performForkSandbox(_ box: CloudSandboxSummary) async {
        sandboxActionFeedback = await Self.executeSandboxFork(box, coordinator: coordinator)
    }

    internal func performDeleteSandbox(_ box: CloudSandboxSummary) async {
        sandboxActionFeedback = await Self.executeSandboxDelete(box, coordinator: coordinator)
    }

    @MainActor
    internal func dismissSandboxFeedback() {
        sandboxActionFeedback = nil
    }

    internal func handleTapNewSandbox() {
        selectionTick += 1
        openCreateSandboxSheet()
    }

    func refreshAllTargets() async {
        async let sandboxes: Void = coordinator.refreshCloudSandboxes()
        async let metadata: Void = coordinator.refreshAccountAndUsage()
        async let harnesses: Void = refreshPairedHarnessesIfLive()
        _ = await (sandboxes, metadata, harnesses)
    }

    @MainActor
    private func refreshPairedHarnessesIfLive() async {
        guard !coordinator.isRunningQAScene else { return }
        await coordinator.reloadPairedHarnesses()
    }

    @ViewBuilder
    internal func stopSandboxDialogActions(for sandbox: CloudSandboxSummary) -> some View {
        Button("Stop \(sandbox.name)", role: .destructive) { performConfirmStopSandbox(sandbox) }
        Button("Cancel", role: .cancel, action: performCancelStopSandbox)
    }

    @ViewBuilder
    internal func deleteSandboxDialogActions(for sandbox: CloudSandboxSummary) -> some View {
        Button("Delete \(sandbox.name)", role: .destructive) { performConfirmDeleteSandbox(sandbox) }
        Button("Cancel", role: .cancel, action: performCancelDeleteSandbox)
    }

    @ViewBuilder
    internal func reasoningEffortMenuContent(supportedEfforts: [ReasoningEffort], currentEffort: ReasoningEffort) -> some View {
        ForEach(supportedEfforts, id: \.self) { effort in
            Button {
                selectionTick += 1
                Task { await coordinator.setReasoningEffort(effort) }
            } label: {
                if currentEffort == effort {
                    Label(effort.displayName, systemImage: "checkmark")
                } else {
                    Text(effort.displayName)
                }
            }
        }
    }

    private func reasoningPickerRow(supportedEfforts: [ReasoningEffort]) -> some View {
        let currentEffort = coordinator.effectiveCloudReasoningEffort(for: coordinator.selectedModelID)
        return Menu {
            reasoningEffortMenuContent(supportedEfforts: supportedEfforts, currentEffort: currentEffort)
        } label: {
            HStack(spacing: ZDRSpacing.sm) {
                rowIcon("lightbulb")
                Text("Reasoning")
                    .font(.body)
                    .foregroundStyle(ZDRColor.inkPrimary)
                Spacer(minLength: ZDRSpacing.xs)
                HStack(spacing: 4) {
                    Text(currentEffort.displayName)
                        .font(.subheadline)
                        .foregroundStyle(ZDRColor.inkSecondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("targets.reasoningPicker")
    }

    private func activeTargetModelRow(_ model: ZdrModelInfo) -> some View {
        let isSelected = coordinator.selectedModelID == model.id
        let contextLabel = Self.displayedContextLabel(for: model.contextWindow)
        let supportsReasoning = !model.supportedReasoningEfforts.isEmpty

        return Button {
            selectActiveTargetModelRow(model)
        } label: {
            HStack(alignment: .center, spacing: ZDRSpacing.sm) {
                rowIcon("cpu", color: isSelected ? ZDRColor.positive : ZDRColor.inkSecondary)

                VStack(alignment: .leading, spacing: 3) {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.displayName)
                                .font(.body.weight(isSelected ? .medium : .regular))
                                .foregroundStyle(ZDRColor.inkPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            if contextLabel != nil || supportsReasoning {
                                modelMetadataLine(contextLabel: contextLabel, supportsReasoning: supportsReasoning)
                            }
                        }
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: ZDRSpacing.xs) {
                            Text(model.displayName)
                                .font(.body.weight(isSelected ? .medium : .regular))
                                .foregroundStyle(ZDRColor.inkPrimary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.88)
                            if contextLabel != nil || supportsReasoning {
                                modelMetadataLine(contextLabel: contextLabel, supportsReasoning: supportsReasoning)
                            }
                        }
                    }

                    Text(model.routeDescription)
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ZDRColor.positive)
                        .accessibilityLabel(Text("Selected"))
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("targets.model.\(model.id)")
    }

    private func modelMetadataLine(contextLabel: String?, supportsReasoning: Bool) -> some View {
        HStack(spacing: 5) {
            if let contextLabel {
                Text(contextLabel)
                    .foregroundStyle(ZDRColor.inkTertiary)
            }
            if contextLabel != nil && supportsReasoning {
                Text("·")
                    .foregroundStyle(ZDRColor.inkTertiary)
                    .accessibilityHidden(true)
            }
            if supportsReasoning {
                Text("Reasoning")
                    .foregroundStyle(ZDRColor.inkSecondary)
            }
        }
        .font(.caption.monospacedDigit())
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - Pure Formatting Helpers

    nonisolated static func displayedContextLabel(for contextWindow: UInt64) -> String? {
        guard contextWindow < 1_000_000 else { return nil }
        return CloudModelPickerView.compactContextLabel(contextWindow)
    }

    nonisolated static func sandboxDetailLine(for box: CloudSandboxSummary) -> String? {
        var parts: [String] = []
        let imageLabel = box.imageDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !imageLabel.isEmpty {
            parts.append(imageLabel)
        }
        let specLabel = box.sizeSpecLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !specLabel.isEmpty {
            parts.append(specLabel)
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " · ")
    }

    static func statusColor(for state: ZDRCloudSandboxState) -> Color {
        switch state {
        case .running:
            return ZDRColor.positive
        case .suspended:
            return ZDRColor.warning
        case .failed:
            return ZDRColor.dangerText
        case .stopped, .creating, .starting, .suspending, .resuming, .stopping,
             .snapshotting, .forking, .resizing, .deleting:
            return ZDRColor.inkTertiary
        }
    }

    nonisolated static func modelSectionFooter(for target: TargetSelection, targetName: String) -> String {
        switch target {
        case .zdrCloud:
            return "Applies to ZDR Cloud. Zero data retention enforced on every route."
        case .cloudSandbox(_, let name):
            return "Applies to \(name) without disconnecting your sandbox."
        case .pairedHarness, .loopback:
            return "Applies to \(targetName) without disconnecting your computer."
        }
    }

    // MARK: - Native Section Chrome Helpers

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

    private func openPairingSheet() {
        if let onRequestSheetTransition {
            onRequestSheetTransition(.pairing)
        } else {
            coordinator.beginPairingSheet()
        }
    }

    internal func openCreateSandboxSheet() {
        if let onRequestSheetTransition {
            onRequestSheetTransition(.createCloudSandbox)
        } else {
            coordinator.openCreateCloudSandbox()
        }
    }

    private func openSandboxDetailSheet(boxID: String) {
        if let onRequestSheetTransition {
            onRequestSheetTransition(.cloudSandboxDetail(boxID: boxID))
        } else {
            coordinator.openCloudSandboxDetail(boxID: boxID)
        }
    }

    private func rowIcon(_ systemName: String, color: Color = ZDRColor.inkSecondary) -> some View {
        Image(systemName: systemName)
            .font(.body)
            .foregroundStyle(color)
            .frame(width: iconColumnWidth, alignment: .center)
            .accessibilityHidden(true)
    }
}

private extension View {
    func targetsIconSeparatorInset(_ inset: CGFloat) -> some View {
        alignmentGuide(.listRowSeparatorLeading) { dimensions in
            dimensions[.leading] + inset
        }
    }
}
