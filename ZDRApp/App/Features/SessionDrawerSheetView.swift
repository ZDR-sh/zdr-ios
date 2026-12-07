import SwiftUI
import ZDRDesignSystem
import ZDRProtocol

/// Screen 5: Minimal Session Drawer and History.
/// Honors Zero Data Retention with clear on-device posture and instant Burn controls.
struct SessionDrawerSheetView: View {
    @Bindable var coordinator: HarnessCoordinator

    @Environment(\.dismiss) private var dismiss
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @State private var showBurnAllConfirmation = false
    @State private var burnHapticTick = 0
    @State private var selectionHapticTick = 0

    private var todaySessions: [ConversationSession] {
        coordinator.sessions.filter { Calendar.current.isDateInToday($0.updatedAt) }
    }

    private var earlierSessions: [ConversationSession] {
        coordinator.sessions.filter { !Calendar.current.isDateInToday($0.updatedAt) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: ZDRSpacing.xs) {
                    Image(systemName: "lock.shield")
                        .font(.caption)
                        .foregroundStyle(ZDRColor.positive)
                        .accessibilityHidden(true)
                    Text(coordinator.historyPolicy.postureSummary)
                        .font(ZDRTypography.metadata)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer()
                }
                .padding(.horizontal, ZDRSpacing.screenMargin)
                .padding(.vertical, ZDRSpacing.xs)
                .background(ZDRColor.rail)

                if coordinator.sessions.isEmpty {
                    emptySessionsView
                } else {
                    sessionsList
                }
            }
            .background(ZDRColor.rail)
            .navigationTitle("Sessions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(Text("Close"))
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        selectionHapticTick += 1
                        coordinator.activeSheet = .settings
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityIdentifier("sessions.settingsButton")
                    .accessibilityLabel(Text("Settings"))

                    Button {
                        selectionHapticTick += 1
                        coordinator.startNewSession()
                        dismiss()
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .accessibilityIdentifier("sessions.newChatButton")
                    .accessibilityLabel(Text("New conversation"))
                }
            }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                if !coordinator.sessions.isEmpty {
                    VStack(spacing: 0) {
                        Button {
                            showBurnAllConfirmation = true
                        } label: {
                            Label("Burn all sessions", systemImage: "flame")
                                .font(ZDRTypography.control)
                                .foregroundStyle(ZDRColor.dangerText)
                                .frame(maxWidth: .infinity, minHeight: 48)
                        }
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("sessions.burnAllButton")
                    }
                    .padding(.horizontal, ZDRSpacing.screenMargin)
                    .padding(.vertical, ZDRSpacing.sm)
                }
            }
            .confirmationDialog(
                "Erase all sessions on this iPhone?",
                isPresented: $showBurnAllConfirmation,
                titleVisibility: .visible
            ) {
                Button("Burn all sessions", role: .destructive) {
                    burnHapticTick += 1
                    Task {
                        await coordinator.burnAllSessions()
                        dismiss()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This permanently erases all local conversation history and clears memory buffers.")
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .sensoryFeedback(trigger: burnHapticTick) {
            hapticsEnabled ? .impact(weight: .heavy, intensity: 0.75) : nil
        }
        .sensoryFeedback(trigger: selectionHapticTick) {
            hapticsEnabled ? .selection : nil
        }
    }

    private var emptySessionsView: some View {
        VStack(spacing: ZDRSpacing.sm) {
            Spacer()
            Image(systemName: "bubble.left")
                .font(.title2.weight(.light))
                .foregroundStyle(ZDRColor.inkTertiary)
                .accessibilityHidden(true)
            Text("No saved sessions")
                .font(ZDRTypography.listTitle)
                .foregroundStyle(ZDRColor.inkPrimary)
            Text("Conversations stay only on this iPhone until you burn them.")
                .font(ZDRTypography.metadata)
                .foregroundStyle(ZDRColor.inkSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, ZDRSpacing.xl)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var sessionsList: some View {
        List {
            if !todaySessions.isEmpty {
                Section("Today") {
                    ForEach(todaySessions) { session in
                        sessionRow(session)
                    }
                }
            }

            if !earlierSessions.isEmpty {
                Section("Earlier") {
                    ForEach(earlierSessions) { session in
                        sessionRow(session)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(ZDRColor.rail)
        .zdrSoftScrollEdge()
    }

    private func sessionRow(_ session: ConversationSession) -> some View {
        let isActive = session.id == coordinator.activeSessionID
        return Button {
            selectionHapticTick += 1
            coordinator.openSession(session)
            dismiss()
        } label: {
            HStack(spacing: ZDRSpacing.sm) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.title)
                        .font(ZDRTypography.listTitle)
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .lineLimit(1)

                    HStack(spacing: 5) {
                        Image(systemName: session.targetIsHarness ? "terminal" : "cloud")
                            .font(.caption2)
                            .foregroundStyle(ZDRColor.inkTertiary)
                            .accessibilityHidden(true)

                        Text(session.targetName)
                            .font(ZDRTypography.metadata)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .lineLimit(1)

                        Text("·")
                            .foregroundStyle(ZDRColor.inkTertiary)
                            .accessibilityHidden(true)

                        Text(Self.relativeTimestamp(session.updatedAt))
                            .font(ZDRTypography.metadata.monospacedDigit())
                            .foregroundStyle(ZDRColor.inkTertiary)
                    }
                }

                Spacer(minLength: ZDRSpacing.xs)

                if isActive {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .accessibilityLabel(Text("Current session"))
                }
            }
            .padding(.vertical, ZDRSpacing.xxs)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(ZDRColor.surface)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                burnHapticTick += 1
                Task { await coordinator.burnSession(id: session.id) }
            } label: {
                Label("Burn", systemImage: "flame.fill")
            }
            .tint(ZDRColor.danger)
        }
    }

    private static func relativeTimestamp(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}
