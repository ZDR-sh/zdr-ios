import SwiftUI
import ZDRDesignSystem
import ZDRProtocol

// MARK: - Sheet

/// The account's hosted Hermes agent: status, conversation, approvals and runs.
///
/// This is the consumer of `HostedAgentStore`; every state the store can hold
/// has a visible, honest surface here (signed out, connecting, reconnecting,
/// offline, no agent, provisioning, needs attention).
struct HostedAgentSheetView: View {
    @Bindable var store: HostedAgentStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            HostedAgentView(store: store)
                .navigationTitle("Agent")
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
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task {
            await store.start()
        }
        .onDisappear {
            Task { await store.stopTurn() }
        }
    }
}

// MARK: - Content

struct HostedAgentView: View {
    @Bindable var store: HostedAgentStore

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled
    @FocusState private var composerFocused: Bool

    @State private var holdResetTrigger = 0
    @State private var showingDeleteConfirmation = false

    private var groupedListBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    private var groupedRowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    var body: some View {
        List {
            statusSection
            if !store.pendingApprovals.isEmpty {
                approvalSection
            }
            conversationSection
            if store.agent != nil {
                navigationSection
                notificationSection
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(ZDRSpacing.md)
        .scrollContentBackground(.hidden)
        .background(groupedListBackground)
        .scrollDismissesKeyboard(.interactively)
        .refreshable {
            await store.refreshAll()
        }
        // The screen is pushed from the Account hub as well as presented as a
        // sheet; the load belongs here, not to the sheet's wrapper, or the
        // pushed screen opens on an empty store and offers to create an agent
        // the account already has.
        .task {
            await store.start()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if store.agent != nil, store.agent?.state != .ending {
                composerBar
            }
        }
        .overlay(alignment: .center) {
            if store.isLoading, store.agent == nil, store.connection != .signedOut {
                ProgressView("Connecting to your agent")
                    .padding(ZDRSpacing.lg)
                    .background(ZDRColor.surface, in: RoundedRectangle(cornerRadius: ZDRRadius.card, style: .continuous))
                    .zdrHairlineBorder(in: RoundedRectangle(cornerRadius: ZDRRadius.card, style: .continuous), color: ZDRColor.hairline)
            }
        }
        .sensoryFeedback(trigger: holdResetTrigger) {
            hapticsEnabled ? .impact(weight: .light, intensity: 0.6) : nil
        }
    }

    // MARK: Status

    @ViewBuilder
    private var statusSection: some View {
        if store.connection == .signedOut {
            Section {
                ContentUnavailableView {
                    Label("Sign in to ZDR.sh", systemImage: "person.crop.circle.badge.questionmark")
                } description: {
                    Text("Your agent runs on your ZDR account. Sign in to see its state and talk to it.")
                } actions: {
                    Text("Settings, then Sign in with ZDR.sh.")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                }
            }
            .listRowBackground(Color.clear)
        } else if let agent = store.agent {
            Section {
                VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
                    HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                        ZDRSettingIcon(
                            systemImage: statusSymbol,
                            tone: statusTone,
                            size: 36,
                            cornerRadius: 10
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(agent.name)
                                .font(.headline)
                                .foregroundStyle(ZDRColor.inkPrimary)
                            Text(store.statusSummary)
                                .font(.subheadline)
                                .foregroundStyle(statusColor)
                                .accessibilityIdentifier("agent.statusLabel")
                        }
                        Spacer(minLength: 0)
                    }

                    if !agent.purpose.isEmpty {
                        Text(agent.purpose)
                            .font(.subheadline)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: ZDRSpacing.xs) {
                        ZDRMicroBadge(agent.kind.capitalized, systemImage: "cpu")
                        ZDRMicroBadge(agent.health.displayName, systemImage: "heart.text.square", tone: agent.health == .healthy ? .positive : .warning)
                        if agent.billingSuspended {
                            ZDRMicroBadge("Billing", systemImage: "creditcard", tone: .danger)
                        }
                    }
                }
                .padding(.vertical, ZDRSpacing.xxs)

                switch store.connection {
                case .reconnecting(let attempt, let retryInSeconds):
                    Label("Reconnecting · attempt \(attempt), retrying in \(retryInSeconds)s", systemImage: "arrow.triangle.2.circlepath")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.warning)
                case .offline:
                    Label("Your agent is unreachable right now.", systemImage: "wifi.slash")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.warning)
                case .failed(let message, _):
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.dangerText)
                case .streaming:
                    Label("Your agent is answering.", systemImage: "bolt.horizontal.circle")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                default:
                    EmptyView()
                }

                if let run = store.activeRun {
                    HStack(spacing: ZDRSpacing.xs) {
                        QuietThinkingStatus(text: "Working", detail: run.toolCalls > 0 ? "\(run.toolCalls) tool calls" : nil)
                        Spacer()
                        Button("Stop") {
                            Task { await store.stopTurn() }
                        }
                        .buttonStyle(.glass)
                        .disabled(store.isStopping)
                        .accessibilityIdentifier("agent.stopRunButton")
                    }
                }
            } header: {
                sectionHeader("Status")
            } footer: {
                // The platform has no stop route for a run: the gateway ends the
                // run when the request it is streaming to goes away, so "Stop"
                // closes the connection and the run is marked stopped.
                Text("Stop ends the turn. Closing the connection is how the platform stops the run; it is marked stopped, not failed.")
            }
            .listRowBackground(groupedRowBackground)

            Section {
                if agent.state == .paused {
                    Button {
                        Task { await store.setPaused(false) }
                    } label: {
                        Label("Resume agent", systemImage: "play.fill")
                    }
                    .disabled(store.isWorkingOnAgent)
                } else {
                    Button {
                        Task { await store.setPaused(true) }
                    } label: {
                        Label("Pause agent", systemImage: "pause.fill")
                    }
                    .disabled(store.isWorkingOnAgent || agent.state == .starting)
                }

                Button {
                    Task { await store.rebuild() }
                } label: {
                    Label("Rebuild agent", systemImage: "hammer")
                }
                .disabled(store.isWorkingOnAgent)

                Button {
                    Task { await store.refreshAll() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(store.isLoading)

                Button(role: .destructive) {
                    showingDeleteConfirmation = true
                } label: {
                    Label("Delete agent", systemImage: "trash")
                }
                .disabled(store.isWorkingOnAgent)
                .confirmationDialog(
                    "Delete your agent?",
                    isPresented: $showingDeleteConfirmation,
                    titleVisibility: .visible
                ) {
                    Button("Delete agent", role: .destructive) {
                        Task { await store.deleteAgent() }
                    }
                    Button("Keep it", role: .cancel) {}
                } message: {
                    Text("Its machine and workspace are erased. This cannot be undone.")
                }
            } header: {
                sectionHeader("Control")
            } footer: {
                if let transition = store.transitions.first {
                    // The platform answers an RFC3339 instant; the screen shows
                    // the person's own clock, and the word the transition used
                    // with its underscores spelled out.
                    let word = transition.state.replacingOccurrences(of: "_", with: " ")
                    if let at = ISO8601DateFormatter().date(from: transition.at) {
                        Text("Last state change: \(word) at \(at.formatted(date: .abbreviated, time: .shortened))")
                    } else {
                        Text("Last state change: \(word) at \(transition.at)")
                    }
                } else if let lastCheckedAt = agent.lastCheckedAt, let date = ISO8601DateFormatter().date(from: lastCheckedAt) {
                    Text("Last checked \(date.formatted(date: .abbreviated, time: .shortened))")
                } else {
                    Text("The platform has not checked this agent recently.")
                }
            }
            .listRowBackground(groupedRowBackground)
        } else if store.isLoading {
            Section {
                HStack(spacing: ZDRSpacing.xs) {
                    ProgressView().controlSize(.small)
                    Text("Loading your agent")
                        .font(.subheadline)
                        .foregroundStyle(ZDRColor.inkSecondary)
                }
            }
            .listRowBackground(groupedRowBackground)
        } else if let message = loadFailureMessage {
            Section {
                VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                    Label(message, systemImage: "wifi.exclamationmark")
                        .font(.subheadline)
                        .foregroundStyle(ZDRColor.dangerText)
                    Button {
                        Task { await store.refreshAll() }
                    } label: {
                        Label("Try again", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.glass)
                    .accessibilityIdentifier("agent.retryButton")
                }
            } header: {
                sectionHeader("Connection")
            }
            .listRowBackground(groupedRowBackground)
        } else if store.connection != .signedOut {
            Section {
                HostedAgentCreateView(isWorking: store.isWorkingOnAgent) { name, purpose in
                    await store.createAgent(name: name, purpose: purpose)
                }
            } header: {
                sectionHeader("Set up your agent")
            } footer: {
                Text("Your agent runs in a private machine on your account. Setup takes about a minute.")
            }
            .listRowBackground(groupedRowBackground)
        }
    }

    /// A load failure is not an empty account. Show the reason and a retry
    /// instead of offering to create a second agent.
    private var loadFailureMessage: String? {
        switch store.connection {
        case .offline:
            return "Your agent is unreachable right now."
        case .failed(let message, let requestID):
            if let requestID, !requestID.isEmpty {
                return "\(message) (request \(requestID))"
            }
            return message
        default:
            return nil
        }
    }

    // MARK: Approvals

    @ViewBuilder
    private var approvalSection: some View {
        Section {
            ForEach(store.pendingApprovals) { approval in
                HostedAgentApprovalRow(
                    approval: approval,
                    isResolving: store.resolvingApprovalIDs.contains(approval.id)
                ) { decision in
                    holdResetTrigger += 1
                    Task { await store.resolve(approval, decision: decision) }
                }
            }
        } header: {
            sectionHeader("Waiting for you")
        } footer: {
            Text("Approve or deny the action your agent is blocked on. High-risk actions need a hold.")
        }
        .listRowBackground(groupedRowBackground)
    }

    // MARK: Conversation

    @ViewBuilder
    private var conversationSection: some View {
        Section {
            if store.messages.isEmpty, store.agent != nil {
                Text(store.agent.map { "Ask \($0.name) to do something, or ask what it is working on." } ?? "Ask your agent to do something.")
                    .font(.subheadline)
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, ZDRSpacing.xs)
            }

            ForEach(store.messages) { message in
                HostedAgentMessageRow(message: message)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 3, leading: ZDRSpacing.md, bottom: 3, trailing: ZDRSpacing.md))
                    .listRowBackground(Color.clear)
            }

            if store.isStreaming {
                HStack(alignment: .top, spacing: ZDRSpacing.xs) {
                    Text(store.liveDraft.isEmpty ? "Thinking" : store.liveDraft)
                        .font(ZDRTypography.prose)
                        .foregroundStyle(store.liveDraft.isEmpty ? ZDRColor.inkSecondary : ZDRColor.inkPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    if store.liveDraft.isEmpty {
                        ProgressView().controlSize(.small)
                    }
                }
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 3, leading: ZDRSpacing.md, bottom: 3, trailing: ZDRSpacing.md))
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("agent.liveDraft")
            }
        } header: {
            if store.agent != nil {
                sectionHeader("Conversation")
            }
        } footer: {
            if let error = store.lastError {
                Text(error)
                    .foregroundStyle(ZDRColor.dangerText)
            }
        }
        .listRowBackground(Color.clear)
    }

    // MARK: Navigation & notifications

    private var navigationSection: some View {
        Section {
            NavigationLink {
                HostedAgentRunsView(store: store)
            } label: {
                Label {
                    Text("Runs")
                } icon: {
                    ZDRSettingIcon(systemImage: "list.bullet.rectangle", tone: .neutral)
                }
                .accessibilityIdentifier("agent.runsRow")
            }
            .settingsIconSeparatorInsetCompat()
        } header: {
            sectionHeader("History")
        }
        .listRowBackground(groupedRowBackground)
    }

    private var notificationSection: some View {
        Section {
            Toggle(isOn: $store.notificationsEnabled) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Alerts on this iPhone")
                        Text("Approve, finished and attention events.")
                            .font(.footnote)
                            .foregroundStyle(ZDRColor.inkSecondary)
                    }
                } icon: {
                    ZDRSettingIcon(systemImage: "bell", tone: .neutral)
                }
            }
            .tint(ZDRColor.positive)
            .accessibilityIdentifier("agent.notificationsToggle")
            .settingsIconSeparatorInsetCompat()
        } header: {
            sectionHeader("Notifications")
        } footer: {
            Text("Remote notifications are delivered by the platform's agent events. While the app is open the same events update this screen.")
        }
        .listRowBackground(groupedRowBackground)
    }

    // MARK: Composer

    private var composerBar: some View {
        VStack(spacing: 0) {
            ZDRHairlineDivider()
            HStack(alignment: .bottom, spacing: ZDRSpacing.xs) {
                TextField("Message \(store.agent?.name ?? "your agent")", text: $store.draft, axis: .vertical)
                    .font(ZDRTypography.control)
                    .lineLimit(1...5)
                    .padding(.horizontal, ZDRSpacing.sm)
                    .padding(.vertical, 9)
                    .background(ZDRColor.surface, in: RoundedRectangle(cornerRadius: ZDRRadius.composer, style: .continuous))
                    .zdrHairlineBorder(in: RoundedRectangle(cornerRadius: ZDRRadius.composer, style: .continuous), color: ZDRColor.hairline)
                    .focused($composerFocused)
                    .disabled(store.agent?.state.isAcceptingTurns == false)
                    .accessibilityIdentifier("agent.composerField")

                Button {
                    if store.isStreaming || store.activeRun != nil {
                        Task { await store.stopTurn() }
                    } else {
                        Task { await store.send() }
                    }
                } label: {
                    Image(systemName: actionSymbol)
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.glassProminent)
                .tint(ZDRColor.primaryActionFill)
                .foregroundStyle(ZDRColor.primaryActionInk)
                .clipShape(Circle())
                .disabled(!canSend)
                .accessibilityLabel(Text(store.isStreaming ? "Stop" : "Send"))
                .accessibilityIdentifier("agent.sendButton")
            }
            .padding(.horizontal, ZDRSpacing.screenMargin)
            .padding(.vertical, ZDRSpacing.xs)
        }
        .background(groupedListBackground)
    }

    private var canSend: Bool {
        if store.isStreaming { return true }
        return !store.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var actionSymbol: String {
        if store.isStreaming || store.activeRun != nil {
            return "stop.fill"
        }
        return "arrow.up"
    }

    // MARK: Status styling

    private var statusTone: ZDRStatusTone {
        if store.needsAttention { return .warning }
        switch store.connection {
        case .ready, .streaming: return .positive
        case .connecting, .reconnecting: return .warning
        case .offline, .failed: return .danger
        case .signedOut, .idle: return .neutral
        }
    }

    private var statusSymbol: String {
        if store.needsAttention { return "hand.raised" }
        switch store.connection {
        case .ready: return "checkmark.shield"
        case .streaming: return "bolt.horizontal.circle"
        case .connecting, .reconnecting: return "arrow.triangle.2.circlepath"
        case .offline: return "wifi.slash"
        case .failed: return "exclamationmark.triangle"
        case .signedOut, .idle: return "person.crop.circle"
        }
    }

    private var statusColor: Color {
        switch statusTone {
        case .positive: ZDRColor.positive
        case .warning: ZDRColor.warning
        case .danger: ZDRColor.dangerText
        case .neutral: ZDRColor.inkSecondary
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.footnote)
            .foregroundStyle(ZDRColor.inkSecondary)
            .textCase(nil)
    }
}

// MARK: - Create

private struct HostedAgentCreateView: View {
    let isWorking: Bool
    let onCreate: (String, String) async -> Void

    @State private var name = ""
    @State private var purpose = ""

    var body: some View {
        VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
            TextField("Name", text: $name)
                .textContentType(.nickname)
                .autocorrectionDisabled()
                .accessibilityIdentifier("agent.nameField")
            TextField("What should it work on?", text: $purpose, axis: .vertical)
                .lineLimit(1...3)
                .accessibilityIdentifier("agent.purposeField")

            Button {
                Task {
                    await onCreate(
                        name.isEmpty ? "Hermes" : name,
                        purpose
                    )
                }
            } label: {
                HStack {
                    if isWorking {
                        ProgressView().controlSize(.small)
                    }
                    Text(isWorking ? "Setting up" : "Set up agent")
                        .font(ZDRTypography.control)
                }
                .frame(maxWidth: .infinity, minHeight: ZDRSpacing.minTouchTarget)
            }
            .buttonStyle(.glassProminent)
            .tint(ZDRColor.primaryActionFill)
            .foregroundStyle(ZDRColor.primaryActionInk)
            .disabled(isWorking)
            .accessibilityIdentifier("agent.createButton")
        }
        .padding(.vertical, ZDRSpacing.xxs)
    }
}

// MARK: - Approval row

private struct HostedAgentApprovalRow: View {
    let approval: HostedAgentApproval
    let isResolving: Bool
    let onDecision: (HostedAgentApprovalDecision) -> Void

    @State private var holdReset = 0

    var body: some View {
        VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
            HStack(spacing: ZDRSpacing.xs) {
                ZDRSettingIcon(
                    systemImage: approval.risk.isHighRisk ? "exclamationmark.triangle.fill" : "hand.raised",
                    tone: approval.risk.isHighRisk ? .danger : .warning,
                    size: 26,
                    cornerRadius: 7
                )
                Text(approval.summary.isEmpty ? "Your agent needs approval" : approval.summary)
                    .font(.body.weight(.medium))
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !approval.command.isEmpty {
                Text(approval.command)
                    .font(ZDRTypography.codeBlock)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .textSelection(.enabled)
                    .padding(ZDRSpacing.xs)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ZDRColor.codeWell, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .zdrHairlineBorder(in: RoundedRectangle(cornerRadius: 10, style: .continuous), color: ZDRColor.hairline)
            }

            Text("Risk · \(approval.risk.rawValue.capitalized)")
                .font(.caption)
                .foregroundStyle(approval.risk.isHighRisk ? ZDRColor.dangerText : ZDRColor.inkSecondary)

            if isResolving {
                HStack(spacing: ZDRSpacing.xs) {
                    ProgressView().controlSize(.small)
                    Text("Sending your decision")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                }
            } else {
                HStack(spacing: ZDRSpacing.sm) {
                    Button("Deny", role: .destructive) {
                        onDecision(.deny)
                    }
                    .buttonStyle(.glass)
                    .frame(minWidth: 96, minHeight: ZDRSpacing.minTouchTarget)
                    .accessibilityIdentifier("agent.denyButton")

                    Spacer(minLength: 0)

                    if approval.risk.isHighRisk {
                        HoldToConfirmCapsule(
                            title: "Hold to allow",
                            holdingTitle: "Keep holding",
                            completedTitle: "Allowed",
                            holdDurationMs: max(approval.minimumHoldMilliseconds, 900),
                            isDestructive: false,
                            systemImage: "checkmark",
                            resetTrigger: holdReset
                        ) {
                            onDecision(.allow)
                        }
                        .frame(maxWidth: 220)
                    } else {
                        Button("Allow once") {
                            onDecision(.allow)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(ZDRColor.primaryActionFill)
                        .foregroundStyle(ZDRColor.primaryActionInk)
                        .frame(minHeight: ZDRSpacing.minTouchTarget)
                        .accessibilityIdentifier("agent.allowButton")
                    }
                }
            }
        }
        .padding(.vertical, ZDRSpacing.xxs)
    }
}

// MARK: - Message row

private struct HostedAgentMessageRow: View {
    let message: HostedAgentMessage

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 48)
                Text(message.text)
                    .font(ZDRTypography.userMessage)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .padding(.horizontal, ZDRSpacing.sm)
                    .padding(.vertical, ZDRSpacing.xs)
                    .background(ZDRColor.surface, in: RoundedRectangle(cornerRadius: ZDRRadius.bubble, style: .continuous))
                    .zdrHairlineBorder(in: RoundedRectangle(cornerRadius: ZDRRadius.bubble, style: .continuous), color: ZDRColor.hairline)
                    .textSelection(.enabled)
            }
            .accessibilityElement(children: .combine)

        case .assistant:
            VStack(alignment: .leading, spacing: 2) {
                Text(message.text.isEmpty ? "…" : message.text)
                    .font(ZDRTypography.prose)
                    .lineSpacing(4)
                    .foregroundStyle(message.state == .failed ? ZDRColor.dangerText : ZDRColor.inkPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                // A turn the person stopped, or one whose stream was cut, keeps
                // the text it produced and says which of the two it was.
                if message.state == .stopped {
                    Text("Stopped")
                        .font(.caption)
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .accessibilityLabel(Text("This turn stopped before it finished"))
                }
            }

        case .notice:
            Text(message.text)
                .font(.footnote)
                .foregroundStyle(ZDRColor.inkSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Runs

struct HostedAgentRunsView: View {
    @Bindable var store: HostedAgentStore

    var body: some View {
        List {
            if store.runs.isEmpty {
                ContentUnavailableView(
                    "No runs yet",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Runs appear here after your agent works.")
                )
                .listRowBackground(Color.clear)
            } else {
                ForEach(store.runs) { run in
                    HostedAgentRunRow(run: run) {
                        Task { await store.stopActiveRun() }
                    }
                }
            }
        }
        .navigationTitle("Runs")
        .navigationBarTitleDisplayMode(.inline)
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(ZDRColor.canvas)
        .refreshable {
            await store.refreshAll()
        }
    }
}

private struct HostedAgentRunRow: View {
    let run: HostedAgentRun
    let onStop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(run.state.displayName)
                    .font(.body.weight(.medium))
                    .foregroundStyle(stateColor)
                Spacer()
                if let started = ISO8601DateFormatter().date(from: run.startedAt) {
                    Text(started, format: .dateTime.month(.abbreviated).day().hour().minute())
                        .font(.caption)
                        .foregroundStyle(ZDRColor.inkTertiary)
                }
            }
            HStack(spacing: ZDRSpacing.sm) {
                Text("\(run.toolCalls) tool calls")
                Text("\(run.inputTokens) in · \(run.outputTokens) out").monospacedDigit()
            }
            .font(.caption)
            .foregroundStyle(ZDRColor.inkSecondary)

            if let error = run.error, !error.isEmpty {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(ZDRColor.dangerText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if run.state == .running {
                Button("Stop", action: onStop)
                    .font(.subheadline)
            }
        }
        .padding(.vertical, 2)
    }

    private var stateColor: Color {
        switch run.state {
        case .running: ZDRColor.warning
        case .ok: ZDRColor.positive
        case .failed: ZDRColor.dangerText
        case .stopped, .unknown: ZDRColor.inkSecondary
        }
    }
}

// MARK: - Small helpers

private struct QuietThinkingStatus: View {
    let text: String
    let detail: String?

    var body: some View {
        HStack(spacing: ZDRSpacing.xs) {
            ProgressView().controlSize(.small)
            Text(detail.map { "\(text) · \($0)" } ?? text)
                .font(.footnote)
                .foregroundStyle(ZDRColor.inkSecondary)
                .monospacedDigit()
        }
    }
}

private extension View {
    /// Mirrors the settings rows' icon-to-label inset without pulling in the
    /// private helpers of `SettingsSheetView`.
    func settingsIconSeparatorInsetCompat() -> some View {
        padding(.leading, 0)
    }
}

extension HostedAgentView {
    /// The caption a tool event reads as in one line: the tool and its subject, or whichever of
    /// the two it carries. A caption is words, never a raw event type, so a person can read the
    /// transcript without decoding it.
    nonisolated static func toolEventCaption(for event: HostedAgentToolEvent?) -> String? {
        guard let event else { return nil }
        let tool = event.tool.trimmingCharacters(in: .whitespacesAndNewlines)
        let subject = event.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = event.message.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tool.isEmpty && !subject.isEmpty {
            return "\(tool) · \(subject)"
        }
        if !subject.isEmpty {
            return subject
        }
        if !tool.isEmpty {
            return tool
        }
        return message.isEmpty ? nil : message
    }
}
