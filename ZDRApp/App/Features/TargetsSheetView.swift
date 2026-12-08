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

    init(coordinator: HarnessCoordinator, initialShowAllModels: Bool = false) {
        self.coordinator = coordinator
        _showAllModels = State(initialValue: initialShowAllModels)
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
        coordinator.cloudBetaEnabled || !coordinator.cloudSandboxes.isEmpty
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
            .zdrSoftScrollEdge()
            .refreshable {
                await coordinator.refreshCloudSandboxes()
            }
            .navigationTitle("Targets")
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
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    ZDRHairlineDivider()
                    Button {
                        selectionTick += 1
                        coordinator.beginPairingSheet()
                    } label: {
                        Label("Pair new device", systemImage: "qrcode.viewfinder")
                            .font(ZDRTypography.control)
                            .frame(maxWidth: .infinity, minHeight: ZDRSpacing.minTouchTarget)
                    }
                    .zdrPrimaryGlassButton()
                    .accessibilityIdentifier("targets.pairNewButton")
                    .padding(.horizontal, ZDRSpacing.screenMargin)
                    .padding(.vertical, ZDRSpacing.xs)
                }
                .background(groupedListBackground)
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .sensoryFeedback(trigger: selectionTick) {
            hapticsEnabled ? .selection : nil
        }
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
                                : "Sign in for zero-retention chat"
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
            if coordinator.cloudSandboxes.isEmpty {
                HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                    rowIcon("cube")
                        .padding(.top, 2)
                    Text("No cloud sandboxes found on this account yet.")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            } else {
                ForEach(coordinator.cloudSandboxes) { box in
                    cloudSandboxRow(box)
                        .targetsIconSeparatorInset(iconSeparatorInset)
                }
            }
        } header: {
            HStack(spacing: ZDRSpacing.xs) {
                sectionHeader("Cloud sandboxes")
                Spacer(minLength: ZDRSpacing.xs)
                Button {
                    selectionTick += 1
                    Task {
                        isRefreshingSandboxes = true
                        await coordinator.refreshCloudSandboxes()
                        isRefreshingSandboxes = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        if isRefreshingSandboxes {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(ZDRColor.inkSecondary)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption2.weight(.semibold))
                        }
                        Text("Refresh")
                            .font(.footnote.weight(.medium))
                    }
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .textCase(nil)
                }
                .buttonStyle(.plain)
                .disabled(isRefreshingSandboxes)
                .accessibilityIdentifier("targets.refreshSandboxesButton")
            }
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    private func cloudSandboxRow(_ box: CloudSandboxSummary) -> some View {
        let isSelected: Bool = {
            if case .cloudSandbox(let id, _) = coordinator.activeTarget {
                return id == box.id
            }
            return false
        }()
        let iconName = box.isRunning ? "cube.fill" : "cube"
        let iconColor = box.isRunning ? ZDRColor.positive : ZDRColor.inkSecondary
        let statusColor = box.isRunning ? ZDRColor.positive : ZDRColor.inkTertiary
        let detailSubtitle = Self.sandboxDetailLine(for: box)

        return Button {
            selectionTick += 1
            Task { await coordinator.selectTarget(.cloudSandbox(id: box.id, name: box.name)) }
            dismiss()
        } label: {
            HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                rowIcon(iconName, color: iconColor)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: ZDRSpacing.xs) {
                        Text(box.name)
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

                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(box.displayStatus)
                                .font(.footnote)
                                .foregroundStyle(statusColor)
                            if let detailSubtitle {
                                Text(detailSubtitle)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(ZDRColor.inkSecondary)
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
                                    .truncationMode(.middle)
                            }
                        }
                        .font(.footnote)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .listRowInsets(EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14))
        .contextMenu {
            if box.isRunning {
                Button {
                    selectionTick += 1
                    Task { await coordinator.performCloudSandboxLifecycle(name: box.name, action: .suspend) }
                } label: {
                    Label("Suspend", systemImage: "pause.circle")
                }

                Button(role: .destructive) {
                    selectionTick += 1
                    Task { await coordinator.performCloudSandboxLifecycle(name: box.name, action: .stop) }
                } label: {
                    Label("Stop", systemImage: "stop.circle")
                }
            } else {
                Button {
                    selectionTick += 1
                    Task { await coordinator.performCloudSandboxLifecycle(name: box.name, action: .start) }
                } label: {
                    Label("Start", systemImage: "play.circle")
                }
            }
        }
        .accessibilityIdentifier("targets.sandbox.\(box.name)")
    }

    // MARK: - Section 1c: Paired Computers

    private var pairedComputersSection: some View {
        Section {
            if coordinator.pairedHarnesses.isEmpty {
                HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                    rowIcon("desktopcomputer")
                        .padding(.top, 2)
                    Text("Pair your Mac or Linux terminal to run local tasks privately from your iPhone.")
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

        return Button {
            selectionTick += 1
            Task { await coordinator.selectTarget(.pairedHarness(id: harness.id)) }
            dismiss()
        } label: {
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
        .listRowInsets(EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14))
        .accessibilityIdentifier("targets.harness.\(harness.displayName)")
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

    private var nearbyPeersSection: some View {
        Section {
            ForEach(unpairedPeers) { peer in
                Button {
                    selectionTick += 1
                    coordinator.beginPairingSheet()
                } label: {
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
            if !supportedEfforts.isEmpty {
                reasoningPickerRow(supportedEfforts: supportedEfforts)
                    .targetsIconSeparatorInset(iconSeparatorInset)
            }

            ForEach(displayedModels) { model in
                activeTargetModelRow(model)
                    .targetsIconSeparatorInset(iconSeparatorInset)
            }

            if chatModels.count > 4 {
                Button {
                    selectionTick += 1
                    withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                        showAllModels.toggle()
                    }
                } label: {
                    HStack(spacing: ZDRSpacing.sm) {
                        rowIcon(showAllModels ? "chevron.up" : "chevron.down")
                        Text(showAllModels ? "Show fewer models" : "Show all models")
                            .font(.body)
                            .foregroundStyle(ZDRColor.inkSecondary)
                        Spacer(minLength: ZDRSpacing.xs)
                        if !showAllModels {
                            Text("+\(chatModels.count - displayedModels.count)")
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(ZDRColor.inkTertiary)
                        }
                    }
                }
                .targetsIconSeparatorInset(iconSeparatorInset)
                .accessibilityIdentifier("targets.toggleAllModelsButton")
            }
        } header: {
            sectionHeader("Model and reasoning")
        } footer: {
            sectionFooter(Self.modelSectionFooter(for: coordinator.activeTarget, targetName: coordinator.targetDisplayName))
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    func selectActiveTargetModelRow(_ model: ZdrModelInfo) {
        selectionTick += 1
        Task { await coordinator.selectModelForActiveTarget(model.id) }
        dismiss()
    }

    private func reasoningPickerRow(supportedEfforts: [ReasoningEffort]) -> some View {
        let currentEffort = coordinator.effectiveCloudReasoningEffort(for: coordinator.selectedModelID)
        return Menu {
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
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: ZDRSpacing.xs) {
                                Text(model.displayName)
                                    .font(.body.weight(isSelected ? .medium : .regular))
                                    .foregroundStyle(ZDRColor.inkPrimary)
                                    .lineLimit(1)
                                if contextLabel != nil || supportsReasoning {
                                    modelMetadataLine(contextLabel: contextLabel, supportsReasoning: supportsReasoning)
                                }
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.displayName)
                                    .font(.body.weight(isSelected ? .medium : .regular))
                                    .foregroundStyle(ZDRColor.inkPrimary)
                                    .fixedSize(horizontal: false, vertical: true)
                                if contextLabel != nil || supportsReasoning {
                                    modelMetadataLine(contextLabel: contextLabel, supportsReasoning: supportsReasoning)
                                }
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
        let parts = [box.region, box.image]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " · ")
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
