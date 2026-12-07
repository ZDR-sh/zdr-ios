import SwiftUI
import ZDRDesignSystem
import ZDRProtocol

/// Screen 2: Remote Harness Switcher and Live Status Sheet.
/// Switch cleanly between ZDR Cloud and paired CLI or Desktop computers.
struct TargetsSheetView: View {
    @Bindable var coordinator: HarnessCoordinator

    @Environment(\.dismiss) private var dismiss
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled
    @State private var selectionTick = 0
    @State private var showModelPicker = false

    var body: some View {
        NavigationStack {
            List {
                Section("Cloud") {
                    cloudRow
                }

                Section("Paired devices") {
                    if coordinator.pairedHarnesses.isEmpty {
                        Text("Pair your Mac or Linux terminal to run local tasks securely from your iPhone.")
                            .font(ZDRTypography.metadata)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .padding(.vertical, ZDRSpacing.xs)
                    } else {
                        ForEach(coordinator.pairedHarnesses) { harness in
                            harnessRow(harness)
                        }
                    }
                }

                let unpairedPeers = coordinator.discoveredPeers.filter { peer in
                    !coordinator.pairedHarnesses.contains(where: { $0.id == peer.harnessID })
                }
                if !unpairedPeers.isEmpty {
                    Section("Nearby on Wi-Fi") {
                        ForEach(unpairedPeers) { peer in
                            Button {
                                selectionTick += 1
                                coordinator.beginPairingSheet()
                            } label: {
                                HStack(spacing: ZDRSpacing.sm) {
                                    deviceGlyph(kind: peer.kind)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(peer.displayName)
                                            .font(ZDRTypography.listTitle)
                                            .foregroundStyle(ZDRColor.inkPrimary)
                                        Text("Available to pair")
                                            .font(ZDRTypography.metadata)
                                            .foregroundStyle(ZDRColor.inkSecondary)
                                    }

                                    Spacer()

                                    Image(systemName: "qrcode.viewfinder")
                                        .font(.subheadline)
                                        .foregroundStyle(ZDRColor.inkSecondary)
                                }
                                .frame(minHeight: 52)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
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
            .safeAreaBar(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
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
                }
                .padding(.horizontal, ZDRSpacing.screenMargin)
                .padding(.vertical, ZDRSpacing.sm)
            }
            .navigationDestination(isPresented: $showModelPicker) {
                CloudModelPickerView(coordinator: coordinator)
            }
        }
        .presentationDetents([.fraction(0.74), .large])
        .presentationDragIndicator(.visible)
        .sensoryFeedback(trigger: selectionTick) {
            hapticsEnabled ? .selection : nil
        }
    }

    private var cloudRow: some View {
        let isSelected = coordinator.activeTarget == .zdrCloud
        return HStack(spacing: ZDRSpacing.sm) {
            Button {
                selectionTick += 1
                Task { await coordinator.selectTarget(.zdrCloud) }
                dismiss()
            } label: {
                HStack(spacing: ZDRSpacing.sm) {
                    ZStack {
                        RoundedRectangle(cornerRadius: ZDRRadius.chip, style: .continuous)
                            .fill(ZDRColor.surfaceElevated)
                            .frame(width: 36, height: 36)
                        Image(systemName: "cloud")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(ZDRColor.inkPrimary)
                    }
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("ZDR Cloud")
                            .font(ZDRTypography.listTitle)
                            .foregroundStyle(ZDRColor.inkPrimary)
                        Text("\(coordinator.activeModelDisplayName) · Zero retention")
                            .font(ZDRTypography.metadata)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: ZDRSpacing.xs)

                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .accessibilityLabel(Text("Selected"))
                    }
                }
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("targets.zdrCloudRow")

            Button {
                selectionTick += 1
                showModelPicker = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel(Text("Choose cloud model"))
        }
        .listRowBackground(ZDRColor.surface)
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
            HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                deviceGlyph(kind: harness.kind)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 4) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: ZDRSpacing.xs) {
                            Text(harness.displayName)
                                .font(ZDRTypography.listTitle)
                                .foregroundStyle(ZDRColor.inkPrimary)
                                .lineLimit(1)

                            Spacer(minLength: ZDRSpacing.xxs)

                            StatusPillBadge(
                                systemImage: harness.isOnline ? "lock.shield.fill" : "wifi.slash",
                                label: harness.connectionLabel,
                                tone: harness.isOnline ? .positive : .neutral
                            )
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(harness.displayName)
                                .font(ZDRTypography.listTitle)
                                .foregroundStyle(ZDRColor.inkPrimary)
                            StatusPillBadge(
                                systemImage: harness.isOnline ? "lock.shield.fill" : "wifi.slash",
                                label: harness.connectionLabel,
                                tone: harness.isOnline ? .positive : .neutral
                            )
                        }
                    }

                    if let location = harness.locationLine {
                        Text(location)
                            .font(ZDRTypography.metadata.monospaced())
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    if harness.hasPendingApproval {
                        HStack(spacing: ZDRSpacing.xxs) {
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
                    }
                }

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .padding(.top, 4)
                        .accessibilityLabel(Text("Selected"))
                }
            }
            .padding(.vertical, ZDRSpacing.xxs)
            .frame(minHeight: 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(ZDRColor.surface)
    }

    private func deviceGlyph(kind: DiscoveredHarnessKind) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: ZDRRadius.chip, style: .continuous)
                .fill(ZDRColor.surfaceElevated)
                .frame(width: 36, height: 36)
            Image(systemName: kind == .desktop ? "desktopcomputer" : "terminal")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(ZDRColor.inkPrimary)
        }
        .accessibilityHidden(true)
    }
}
