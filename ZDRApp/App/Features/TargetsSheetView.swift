import SwiftUI
import ZDRDesignSystem
import ZDRProtocol

/// Screen 2: Native 1-Tap Models & Paired Computers Sheet.
/// Uses the same authentic `List(.insetGrouped)` elevation and borderless SF Symbols
/// as `SettingsSheetView` and `CloudModelPickerView`.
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
        if coordinator.activeTarget == .zdrCloud,
           !primary.contains(where: { $0.id == coordinator.selectedModelID }),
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

    var body: some View {
        NavigationStack {
            List {
                cloudModelsSection
                pairedComputersSection
                if !unpairedPeers.isEmpty {
                    nearbyPeersSection
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(ZDRSpacing.lg)
            .scrollContentBackground(.hidden)
            .background(groupedListBackground)
            .zdrSoftScrollEdge()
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
                            .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .zdrPrimaryGlassButton()
                    .accessibilityIdentifier("targets.pairNewButton")
                    .padding(.horizontal, ZDRSpacing.screenMargin)
                    .padding(.top, ZDRSpacing.sm)
                    .padding(.bottom, ZDRSpacing.sm)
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

    // MARK: - Section 1: ZDR Cloud Models (1-Tap Selection)

    private var cloudModelsSection: some View {
        Section {
            ForEach(Array(displayedModels.enumerated()), id: \.element.id) { index, model in
                cloudModelRow(model, isFirst: index == 0)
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
            sectionHeader("ZDR Cloud models")
        } footer: {
            sectionFooter("Zero data retention enforced on every cloud route.")
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    func selectCloudModelRow(_ model: ZdrModelInfo) {
        selectionTick += 1
        if coordinator.activeTarget == .zdrCloud {
            Task { await coordinator.selectModel(model.id) }
        } else {
            Task { await coordinator.selectCloudModel(model.id) }
        }
        dismiss()
    }

    private func cloudModelRow(_ model: ZdrModelInfo, isFirst: Bool) -> some View {
        let isSelected = coordinator.activeTarget == .zdrCloud && coordinator.selectedModelID == model.id
        let contextLabel = CloudModelPickerView.compactContextLabel(model.contextWindow)
        let supportsReasoning = !model.supportedReasoningEfforts.isEmpty

        return Button {
            selectCloudModelRow(model)
        } label: {
            HStack(alignment: .center, spacing: ZDRSpacing.sm) {
                rowIcon("cloud", color: isSelected ? ZDRColor.positive : ZDRColor.inkSecondary)

                VStack(alignment: .leading, spacing: 3) {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.displayName)
                                .font(.body.weight(isSelected ? .medium : .regular))
                                .foregroundStyle(ZDRColor.inkPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            modelMetadataLine(contextLabel: contextLabel, supportsReasoning: supportsReasoning)
                        }
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: ZDRSpacing.xs) {
                                Text(model.displayName)
                                    .font(.body.weight(isSelected ? .medium : .regular))
                                    .foregroundStyle(ZDRColor.inkPrimary)
                                    .lineLimit(1)
                                modelMetadataLine(contextLabel: contextLabel, supportsReasoning: supportsReasoning)
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.displayName)
                                    .font(.body.weight(isSelected ? .medium : .regular))
                                    .foregroundStyle(ZDRColor.inkPrimary)
                                    .fixedSize(horizontal: false, vertical: true)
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
        .accessibilityIdentifier(isFirst ? "targets.zdrCloudRow" : "targets.model.\(model.id)")
    }

    private func modelMetadataLine(contextLabel: String, supportsReasoning: Bool) -> some View {
        HStack(spacing: 5) {
            Text(contextLabel)
                .foregroundStyle(ZDRColor.inkTertiary)
            if supportsReasoning {
                Text("·")
                    .foregroundStyle(ZDRColor.inkTertiary)
                    .accessibilityHidden(true)
                Text("Reasoning")
                    .foregroundStyle(ZDRColor.inkSecondary)
            }
        }
        .font(.caption.monospacedDigit())
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - Section 2: Paired Computers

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

                    if let location = harness.locationLine {
                        Text(location)
                            .font(.caption.monospaced())
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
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

    // MARK: - Section 3: Nearby on Wi-Fi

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
            }
        } header: {
            sectionHeader("Nearby on Wi-Fi")
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    // MARK: - Helpers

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
