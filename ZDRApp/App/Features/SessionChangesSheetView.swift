import SwiftUI
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

/// Native sheet displaying all aggregated session file diffs (`UnifiedDiffWell`)
/// and workspace checkpoints with confirmation-gated rewind.
struct SessionChangesSheetView: View {
    @Bindable var coordinator: HarnessCoordinator

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @State private var pendingRewindCheckpoint: CheckpointInfo?
    @State private var isRewinding: Bool
    @State private var rewindingCheckpointID: String?
    @State private var rewindErrorMessage: String?
    @State private var selectionTick = 0
    @State private var rewindTick = 0

    init(
        coordinator: HarnessCoordinator,
        initialIsRewinding: Bool = false,
        initialRewindingCheckpointID: String? = nil,
        initialRewindError: String? = nil
    ) {
        self.coordinator = coordinator
        _isRewinding = State(initialValue: initialIsRewinding)
        _rewindingCheckpointID = State(initialValue: initialRewindingCheckpointID)
        _rewindErrorMessage = State(initialValue: initialRewindError)
    }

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
                        VStack(alignment: .leading, spacing: ZDRSpacing.lg) {
                            if let rewindErrorMessage, !rewindErrorMessage.isEmpty {
                                ZDRSectionNotice(
                                    systemImage: "exclamationmark.triangle.fill",
                                    message: rewindErrorMessage,
                                    tone: .danger,
                                    actionTitle: "Dismiss",
                                    onAction: handleDismissRewindError
                                )
                                .accessibilityIdentifier("changes.rewindErrorNotice")
                            }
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
                    Button(action: dismiss.callAsFunction) {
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
                rewindConfirmationActions(for: checkpoint)
            } message: { _ in
                Text("Files edited after this checkpoint will be restored to their saved state.")
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("changes.sheet")
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .zdrSensoryFeedback(.selection, trigger: selectionTick, enabled: hapticsEnabled)
        .zdrSensoryFeedback(.impact(weight: .medium, intensity: 0.72), trigger: rewindTick, enabled: hapticsEnabled)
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
                    onCopy: SafePasteboard.copySensitiveDefault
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
                if isRewinding {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(ZDRColor.inkSecondary)
                        .accessibilityLabel(Text("Rewinding workspace"))
                        .accessibilityIdentifier("changes.rewindingIndicator")
                }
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

    @ViewBuilder
    private func checkpointRow(_ checkpoint: CheckpointInfo) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                    HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .frame(width: 22, alignment: .center)
                            .padding(.top, 2)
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
                    }

                    rewindButton(for: checkpoint)
                }
            } else {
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

                    rewindButton(for: checkpoint)
                }
            }
        }
        .padding(.horizontal, ZDRSpacing.md)
        .padding(.vertical, ZDRSpacing.xs)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("changes.checkpoint.\(checkpoint.id)")
    }

    private func rewindButton(for checkpoint: CheckpointInfo) -> some View {
        let isRewindingThis = isRewinding && rewindingCheckpointID == checkpoint.id
        return Button { handleRequestRewind(checkpoint) } label: {
            HStack(spacing: 6) {
                if isRewindingThis {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(ZDRColor.inkPrimary)
                }
                Text(isRewindingThis ? "Rewinding" : "Rewind")
                    .font(ZDRTypography.micro.weight(.semibold))
                    .foregroundStyle(ZDRColor.inkPrimary)
            }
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

    internal func handleRequestRewind(_ checkpoint: CheckpointInfo) {
        selectionTick += 1
        pendingRewindCheckpoint = checkpoint
    }

    internal func handleConfirmRewind(_ checkpoint: CheckpointInfo) {
        pendingRewindCheckpoint = nil
        rewindTick += 1
        Task {
            await performRewind(to: checkpoint)
        }
    }

    internal func handleCancelRewind() {
        pendingRewindCheckpoint = nil
    }

    @ViewBuilder
    internal func rewindConfirmationActions(for checkpoint: CheckpointInfo) -> some View {
        Button("Rewind to \"\(checkpoint.label)\"", role: .destructive) {
            handleConfirmRewind(checkpoint)
        }
        Button("Cancel", role: .cancel, action: handleCancelRewind)
    }

    internal func handleDismissRewindError() {
        rewindErrorMessage = nil
    }

    @MainActor
    internal func performRewind(to checkpoint: CheckpointInfo) async {
        isRewinding = true
        rewindingCheckpointID = checkpoint.id
        rewindErrorMessage = nil
        let previousBannerID = coordinator.bannerError?.id
        defer {
            isRewinding = false
            rewindingCheckpointID = nil
        }
        await coordinator.rewindToCheckpoint(id: checkpoint.id)
        if let newBanner = coordinator.bannerError,
           newBanner.id != previousBannerID,
           !newBanner.message.isEmpty {
            rewindErrorMessage = newBanner.message
        }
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
