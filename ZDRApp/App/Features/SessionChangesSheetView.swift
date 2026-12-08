import SwiftUI
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

/// Native sheet displaying all aggregated session file diffs (`UnifiedDiffWell`)
/// and workspace checkpoints with confirmation-gated rewind.
struct SessionChangesSheetView: View {
    @Bindable var coordinator: HarnessCoordinator

    @Environment(\.dismiss) private var dismiss
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @State private var pendingRewindCheckpoint: CheckpointInfo?
    @State private var isRewinding = false
    @State private var selectionTick = 0
    @State private var rewindTick = 0

    var body: some View {
        NavigationStack {
            Group {
                if coordinator.sessionDiffs.isEmpty && coordinator.checkpoints.isEmpty {
                    ContentUnavailableView(
                        "No session changes yet",
                        systemImage: "doc.text.magnifyingglass",
                        description: Text("File edits and checkpoints created during this session appear here.")
                    )
                    .background(ZDRColor.canvas)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: ZDRSpacing.lg) {
                            if !coordinator.sessionDiffs.isEmpty {
                                diffsSection
                            }
                            if !coordinator.checkpoints.isEmpty {
                                checkpointsSection
                            }
                        }
                        .padding(.horizontal, ZDRSpacing.screenMargin)
                        .padding(.top, ZDRSpacing.sm)
                        .padding(.bottom, ZDRSpacing.xl)
                        .frame(maxWidth: ZDRSpacing.proseMaxWidth, alignment: .leading)
                        .frame(maxWidth: .infinity)
                    }
                    .background(ZDRColor.canvas)
                    .zdrSoftScrollEdge()
                }
            }
            .navigationTitle("Session changes")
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
            .confirmationDialog(
                "Rewind workspace to this checkpoint?",
                isPresented: Binding(
                    get: { pendingRewindCheckpoint != nil },
                    set: { if !$0 { pendingRewindCheckpoint = nil } }
                ),
                titleVisibility: .visible,
                presenting: pendingRewindCheckpoint
            ) { checkpoint in
                Button("Rewind to \"\(checkpoint.label)\"", role: .destructive) {
                    pendingRewindCheckpoint = nil
                    rewindTick += 1
                    Task {
                        isRewinding = true
                        await coordinator.rewindToCheckpoint(id: checkpoint.id)
                        isRewinding = false
                    }
                }
                Button("Cancel", role: .cancel) {
                    pendingRewindCheckpoint = nil
                }
            } message: { _ in
                Text("Files edited after this checkpoint will be restored to their saved state.")
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("changes.sheet")
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .sensoryFeedback(trigger: selectionTick) {
            hapticsEnabled ? .selection : nil
        }
        .sensoryFeedback(trigger: rewindTick) {
            hapticsEnabled ? .impact(weight: .medium, intensity: 0.72) : nil
        }
    }

    // MARK: - Changed Files

    private var diffsSection: some View {
        LazyVStack(alignment: .leading, spacing: ZDRSpacing.sm) {
            HStack(spacing: ZDRSpacing.xs) {
                Text("Changed files")
                    .font(ZDRTypography.micro.weight(.medium))
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: ZDRSpacing.xs)
                Text("\(coordinator.sessionDiffs.count)")
                    .font(ZDRTypography.micro.monospacedDigit())
                    .foregroundStyle(ZDRColor.inkTertiary)
            }

            ForEach(coordinator.sessionDiffs) { diff in
                UnifiedDiffWell(
                    filePath: diff.path,
                    unifiedDiff: diff.unifiedDiff,
                    addedLines: diff.addedLines,
                    removedLines: diff.removedLines,
                    maxHeight: nil,
                    onCopy: { text in
                        selectionTick += 1
                        SafePasteboard.copySensitive(text)
                    }
                )
                .accessibilityIdentifier("changes.diff.\(diff.path)")
            }
        }
    }

    // MARK: - Checkpoints

    private var checkpointsSection: some View {
        let shape = RoundedRectangle(cornerRadius: ZDRRadius.card, style: .continuous)

        return VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
            HStack(spacing: ZDRSpacing.xs) {
                Text("Checkpoints")
                    .font(ZDRTypography.micro.weight(.medium))
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: ZDRSpacing.xs)
                Text("\(coordinator.checkpoints.count)")
                    .font(ZDRTypography.micro.monospacedDigit())
                    .foregroundStyle(ZDRColor.inkTertiary)
            }

            VStack(spacing: 0) {
                ForEach(Array(coordinator.checkpoints.enumerated()), id: \.element.id) { index, checkpoint in
                    if index > 0 {
                        ZDRHairlineDivider(leadingInset: ZDRSpacing.md)
                    }
                    checkpointRow(checkpoint)
                }
            }
            .background(ZDRColor.surface, in: shape)
            .clipShape(shape)
            .zdrHairlineBorder(in: shape)
        }
    }

    private func checkpointRow(_ checkpoint: CheckpointInfo) -> some View {
        HStack(spacing: ZDRSpacing.sm) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(ZDRColor.inkSecondary)
                .frame(width: 22, alignment: .center)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(checkpoint.label)
                    .font(ZDRTypography.listTitle)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(Self.formattedCheckpointTime(createdAtMs: checkpoint.createdAtMs))
                    .font(ZDRTypography.micro.monospacedDigit())
                    .foregroundStyle(ZDRColor.inkTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                selectionTick += 1
                pendingRewindCheckpoint = checkpoint
            } label: {
                Text("Rewind")
                    .font(ZDRTypography.micro.weight(.semibold))
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .padding(.horizontal, ZDRSpacing.sm)
                    .frame(minHeight: 34)
                    .background(ZDRColor.surfaceElevated, in: Capsule())
                    .zdrHairlineBorder(in: Capsule(), color: ZDRColor.hairlineStrong, strongColor: ZDRColor.hairlineStrong)
                    .frame(minHeight: ZDRSpacing.minTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ZDRPressScaleButtonStyle())
            .disabled(isRewinding)
            .accessibilityIdentifier("changes.rewindButton.\(checkpoint.id)")
        }
        .padding(.horizontal, ZDRSpacing.md)
        .padding(.vertical, ZDRSpacing.xs)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("changes.checkpoint.\(checkpoint.id)")
    }

    nonisolated static func formattedCheckpointTime(createdAtMs: Int64, now: Date = Date()) -> String {
        guard createdAtMs > 0 else { return "Saved checkpoint" }
        let date = Date(timeIntervalSince1970: Double(createdAtMs) / 1000.0)
        let elapsed = max(0, now.timeIntervalSince(date))
        if elapsed < 60 {
            return "Just now"
        }
        let minutes = Int(elapsed / 60)
        if minutes < 60 {
            return "\(minutes)m ago"
        }
        let hours = Int(elapsed / 3600)
        if hours < 24 {
            return "\(hours)h ago"
        }
        let days = Int(elapsed / 86_400)
        return "\(days)d ago"
    }
}
