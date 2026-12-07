import SwiftUI
import ZDRDesignSystem
import ZDRProtocol

/// Screen 2: Curated 1-Tap Models & Paired Computers Sheet.
/// Switches between ZDR Cloud models in one tap or paired CLI/Desktop computers with zero truncation.
struct TargetsSheetView: View {
    @Bindable var coordinator: HarnessCoordinator

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @State private var selectionTick = 0
    @State private var showAllModels = false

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
            ScrollView {
                VStack(alignment: .leading, spacing: ZDRSpacing.xl) {
                    cloudModelsSection
                    pairedComputersSection
                    if !unpairedPeers.isEmpty {
                        nearbyPeersSection
                    }
                }
                .padding(.horizontal, ZDRSpacing.screenMargin)
                .padding(.top, ZDRSpacing.md)
                .padding(.bottom, ZDRSpacing.xl)
            }
            .background(ZDRColor.rail)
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
                .background(ZDRColor.rail)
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
        ZDRGroupedSection(
            "ZDR Cloud models",
            footer: "Zero data retention enforced on every cloud route."
        ) {
            ForEach(Array(displayedModels.enumerated()), id: \.element.id) { index, model in
                if index > 0 {
                    ZDRHairlineDivider(leadingInset: 58)
                }
                cloudModelRow(model, isFirst: index == 0)
            }

            if chatModels.count > 4 {
                ZDRHairlineDivider(leadingInset: 58)
                Button {
                    selectionTick += 1
                    withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                        showAllModels.toggle()
                    }
                } label: {
                    HStack(spacing: ZDRSpacing.sm) {
                        ZDRSettingIcon(
                            systemImage: showAllModels ? "chevron.up" : "chevron.down",
                            size: 32,
                            cornerRadius: 9
                        )

                        Text(showAllModels ? "Show fewer models" : "Show all models")
                            .font(ZDRTypography.control)
                            .foregroundStyle(ZDRColor.inkSecondary)

                        Spacer(minLength: ZDRSpacing.xs)

                        if !showAllModels {
                            Text("+\(chatModels.count - displayedModels.count)")
                                .font(ZDRTypography.micro.monospacedDigit())
                                .foregroundStyle(ZDRColor.inkTertiary)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("targets.toggleAllModelsButton")
            }
        }
    }

    private func cloudModelRow(_ model: ZdrModelInfo, isFirst: Bool) -> some View {
        let isSelected = coordinator.activeTarget == .zdrCloud && coordinator.selectedModelID == model.id
        let contextLabel = CloudModelPickerView.compactContextLabel(model.contextWindow)
        let supportsReasoning = !model.supportedReasoningEfforts.isEmpty

        return Button {
            selectionTick += 1
            if coordinator.activeTarget == .zdrCloud {
                Task { await coordinator.selectModel(model.id) }
            } else {
                Task { await coordinator.selectCloudModel(model.id) }
            }
            dismiss()
        } label: {
            HStack(alignment: .center, spacing: 12) {
                ZDRSettingIcon(
                    systemImage: "cloud",
                    tone: isSelected ? .positive : .neutral,
                    size: 32,
                    cornerRadius: 9
                )

                VStack(alignment: .leading, spacing: 4) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            Text(model.displayName)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(ZDRColor.inkPrimary)
                                .lineLimit(1)
                            ZDRMicroBadge(contextLabel)
                            if supportsReasoning {
                                ZDRMicroBadge("Reasoning", tone: .positive)
                            }
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(model.displayName)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(ZDRColor.inkPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 6) {
                                ZDRMicroBadge(contextLabel)
                                if supportsReasoning {
                                    ZDRMicroBadge("Reasoning", tone: .positive)
                                }
                            }
                        }
                    }

                    Text(model.routeDescription)
                        .font(.caption)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .accessibilityLabel(Text("Selected"))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(minHeight: 58)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(isFirst ? "targets.zdrCloudRow" : "targets.model.\(model.id)")
    }

    // MARK: - Section 2: Paired Computers (Zero Truncation)

    private var pairedComputersSection: some View {
        ZDRGroupedSection("Paired computers") {
            if coordinator.pairedHarnesses.isEmpty {
                HStack(spacing: 12) {
                    ZDRSettingIcon(systemImage: "desktopcomputer", size: 34, cornerRadius: 9)
                    Text("Pair your Mac or Linux terminal to run local tasks privately from your iPhone.")
                        .font(ZDRTypography.metadata)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
            } else {
                ForEach(Array(coordinator.pairedHarnesses.enumerated()), id: \.element.id) { index, harness in
                    if index > 0 {
                        ZDRHairlineDivider(leadingInset: 60)
                    }
                    harnessRow(harness)
                }
            }
        }
    }

    private func harnessRow(_ harness: PairedHarnessStatus) -> some View {
        let isSelected: Bool = {
            if case .pairedHarness(let id) = coordinator.activeTarget {
                return id == harness.id
            }
            return false
        }()

        return Button {
            selectionTick += 1
            Task { await coordinator.selectTarget(.pairedHarness(id: harness.id)) }
            dismiss()
        } label: {
            HStack(alignment: .top, spacing: 12) {
                ZDRSettingIcon(
                    systemImage: harness.kind == .desktop ? "desktopcomputer" : "terminal",
                    tone: harness.isOnline ? .positive : .neutral,
                    size: 34,
                    cornerRadius: 9
                )
                .padding(.top, 2)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .center, spacing: ZDRSpacing.xs) {
                        Text(harness.displayName)
                            .font(ZDRTypography.listTitle)
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .fixedSize(horizontal: false, vertical: true)

                        Spacer(minLength: ZDRSpacing.xs)

                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(ZDRColor.inkPrimary)
                                .accessibilityLabel(Text("Selected"))
                        }
                    }

                    // Full-width status row guarantees StatusPillBadge is never truncated.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: ZDRSpacing.xs) {
                            StatusPillBadge(
                                systemImage: harness.isOnline ? "lock.shield.fill" : "wifi.slash",
                                label: harness.connectionLabel,
                                tone: harness.isOnline ? .positive : .neutral
                            )

                            harnessSecondaryStatus(harness)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            StatusPillBadge(
                                systemImage: harness.isOnline ? "lock.shield.fill" : "wifi.slash",
                                label: harness.connectionLabel,
                                tone: harness.isOnline ? .positive : .neutral
                            )

                            harnessSecondaryStatus(harness)
                        }
                    }

                    if let location = harness.locationLine {
                        Text(location)
                            .font(ZDRTypography.metadata.monospaced())
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(minHeight: 68)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("targets.harness.\(harness.displayName)")
    }

    @ViewBuilder
    private func harnessSecondaryStatus(_ harness: PairedHarnessStatus) -> some View {
        if harness.hasPendingApproval {
            HStack(spacing: 4) {
                Image(systemName: "hand.raised.fill")
                    .font(.caption2)
                Text("Approval waiting")
                    .font(ZDRTypography.micro.weight(.medium))
            }
            .foregroundStyle(ZDRColor.warning)
        } else if let activeStatus = harness.activeStatusText, !activeStatus.isEmpty {
            Text(activeStatus)
                .font(ZDRTypography.micro.monospacedDigit())
                .foregroundStyle(ZDRColor.inkSecondary)
                .lineLimit(1)
        }
    }

    // MARK: - Section 3: Nearby on Wi-Fi

    private var nearbyPeersSection: some View {
        ZDRGroupedSection("Nearby on Wi-Fi") {
            ForEach(Array(unpairedPeers.enumerated()), id: \.element.id) { index, peer in
                if index > 0 {
                    ZDRHairlineDivider(leadingInset: 60)
                }
                Button {
                    selectionTick += 1
                    coordinator.beginPairingSheet()
                } label: {
                    HStack(spacing: 12) {
                        ZDRSettingIcon(
                            systemImage: peer.kind == .desktop ? "desktopcomputer" : "terminal",
                            size: 34,
                            cornerRadius: 9
                        )

                        VStack(alignment: .leading, spacing: 2) {
                            Text(peer.displayName)
                                .font(ZDRTypography.listTitle)
                                .foregroundStyle(ZDRColor.inkPrimary)
                            Text("Available to pair")
                                .font(ZDRTypography.metadata)
                                .foregroundStyle(ZDRColor.inkSecondary)
                        }

                        Spacer(minLength: ZDRSpacing.xs)

                        Image(systemName: "qrcode.viewfinder")
                            .font(.subheadline)
                            .foregroundStyle(ZDRColor.inkSecondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .frame(minHeight: 56)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}
