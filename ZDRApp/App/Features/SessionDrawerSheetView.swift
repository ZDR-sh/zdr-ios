import SwiftUI
import ZDRDesignSystem
import ZDRProtocol

/// Screen 5: Curated Full-Height Slide-Over Sessions Sidebar.
/// Integrates directly over `RootAgentView` with inline live search, Pinned + time-grouped
/// rows, native swipe actions (Pin/Unpin & Delete), context menu with Rename and Markdown
/// export, and a grounded pinned account & settings bar.
struct SessionSidebarView: View {
    @Bindable var coordinator: HarnessCoordinator
    let onClose: () -> Void
    let onSelectSession: (ConversationSession) -> Void
    let onSelectRemoteSession: ((SessionSummaryView) -> Void)?
    let onNewSession: () -> Void
    let onOpenSettings: () -> Void
    let onOpenSignIn: () -> Void
    let onOpenAccount: (() -> Void)?
    let onOpenAgent: (() -> Void)?
    let onCloseDragChanged: (CGFloat) -> Void
    let onCloseDragEnded: (CGFloat, CGFloat) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @FocusState private var isSearchFocused: Bool
    @State private var searchQuery: String
    @State private var showBurnAllConfirmation = false
    @State private var pendingDeleteSession: ConversationSession?
    @State private var pendingDeleteRemoteSession: SessionSummaryView?
    @State private var renamingSession: ConversationSession?
    @State private var renamingRemoteSession: SessionSummaryView?
    @State private var renameDraft = ""
    @State private var burnHapticTick = 0
    @State private var selectionHapticTick = 0

    init(
        coordinator: HarnessCoordinator,
        onClose: @escaping () -> Void,
        onSelectSession: @escaping (ConversationSession) -> Void,
        onSelectRemoteSession: ((SessionSummaryView) -> Void)? = nil,
        onNewSession: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onOpenSignIn: @escaping () -> Void,
        onOpenAccount: (() -> Void)? = nil,
        onOpenAgent: (() -> Void)? = nil,
        onCloseDragChanged: @escaping (CGFloat) -> Void,
        onCloseDragEnded: @escaping (CGFloat, CGFloat) -> Void,
        initialSearchQuery: String = ""
    ) {
        self.coordinator = coordinator
        self.onClose = onClose
        self.onSelectSession = onSelectSession
        self.onSelectRemoteSession = onSelectRemoteSession
        self.onNewSession = onNewSession
        self.onOpenSettings = onOpenSettings
        self.onOpenSignIn = onOpenSignIn
        self.onOpenAccount = onOpenAccount
        self.onOpenAgent = onOpenAgent
        self.onCloseDragChanged = onCloseDragChanged
        self.onCloseDragEnded = onCloseDragEnded
        _searchQuery = State(initialValue: initialSearchQuery)
    }

    struct SessionGroup: Identifiable, Equatable {
        let id: String
        let title: String
        let sessions: [ConversationSession]
    }

    static func filterSessions(_ sessions: [ConversationSession], query: String) -> [ConversationSession] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return sessions }
        return sessions.filter { session in
            if session.title.localizedCaseInsensitiveContains(trimmed) { return true }
            if session.targetName.localizedCaseInsensitiveContains(trimmed) { return true }
            return session.messages.contains { $0.text.localizedCaseInsensitiveContains(trimmed) }
        }
    }

    static func filterRemoteSessions(_ sessions: [SessionSummaryView], query: String) -> [SessionSummaryView] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return sessions }
        return sessions.filter { summary in
            summary.title.localizedCaseInsensitiveContains(trimmed)
                || summary.cwd.localizedCaseInsensitiveContains(trimmed)
                || summary.model.localizedCaseInsensitiveContains(trimmed)
        }
    }

    static func isCloudSandboxSession(_ session: ConversationSession) -> Bool {
        !session.targetIsHarness && session.harnessID != nil
    }

    static func deduplicateLocalSessions(
        _ sessions: [ConversationSession],
        excludingRemoteIDs remoteIDs: Set<String>
    ) -> [ConversationSession] {
        guard !remoteIDs.isEmpty else { return sessions }
        return sessions.filter { !remoteIDs.contains($0.id) }
    }

    static func rowPreviewSubtitle(for session: ConversationSession) -> String {
        let snippet = session.previewSnippet.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = session.targetName.trimmingCharacters(in: .whitespacesAndNewlines)
        if (session.targetIsHarness || isCloudSandboxSession(session)) && !target.isEmpty {
            if snippet.isEmpty {
                return target
            }
            return "\(target) · \(snippet)"
        }
        return snippet.isEmpty ? target : snippet
    }

    static func remoteSessionSubtitle(for summary: SessionSummaryView) -> String {
        if summary.hasPendingApproval {
            return "Approval waiting"
        }
        let messageLabel = summary.messageCount == 1 ? "1 message" : "\(summary.messageCount) messages"
        if summary.activeInMemory {
            return "Active · \(messageLabel)"
        }
        let compactCwd = ZDRAgentControlBar.compactWorkspacePath(summary.cwd)
        if !compactCwd.isEmpty && compactCwd != "~" {
            return "\(compactCwd) · \(messageLabel)"
        }
        return messageLabel
    }

    static func groupSessions(_ sessions: [ConversationSession], now: Date = Date()) -> [SessionGroup] {
        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: now)
        let sevenDaysAgo = calendar.date(byAdding: .day, value: -7, to: startOfToday) ?? startOfToday

        var pinned: [ConversationSession] = []
        var today: [ConversationSession] = []
        var yesterday: [ConversationSession] = []
        var previous7Days: [ConversationSession] = []
        var earlier: [ConversationSession] = []

        for session in sessions {
            if session.isPinned {
                pinned.append(session)
            } else if calendar.isDateInToday(session.updatedAt) {
                today.append(session)
            } else if calendar.isDateInYesterday(session.updatedAt) {
                yesterday.append(session)
            } else if session.updatedAt >= sevenDaysAgo {
                previous7Days.append(session)
            } else {
                earlier.append(session)
            }
        }

        var groups: [SessionGroup] = []
        if !pinned.isEmpty {
            groups.append(SessionGroup(id: "pinned", title: "Pinned", sessions: pinned))
        }
        if !today.isEmpty {
            groups.append(SessionGroup(id: "today", title: "Today", sessions: today))
        }
        if !yesterday.isEmpty {
            groups.append(SessionGroup(id: "yesterday", title: "Yesterday", sessions: yesterday))
        }
        if !previous7Days.isEmpty {
            groups.append(SessionGroup(id: "previous7", title: "Previous 7 days", sessions: previous7Days))
        }
        if !earlier.isEmpty {
            groups.append(SessionGroup(id: "earlier", title: "Earlier", sessions: earlier))
        }
        return groups
    }

    private var deduplicatedLocalSessions: [ConversationSession] {
        let remoteIDs: Set<String> = showsRemoteSessions
            ? Set(coordinator.remoteSessions.map(\.id))
            : []
        return Self.deduplicateLocalSessions(coordinator.sessions, excludingRemoteIDs: remoteIDs)
    }

    private var filteredSessions: [ConversationSession] {
        Self.filterSessions(deduplicatedLocalSessions, query: searchQuery)
    }

    private var groupedSessions: [SessionGroup] {
        Self.groupSessions(filteredSessions)
    }

    private var showsRemoteSessions: Bool {
        coordinator.activeTarget.isHarness && !coordinator.remoteSessions.isEmpty
    }

    private var filteredRemoteSessions: [SessionSummaryView] {
        guard showsRemoteSessions else { return [] }
        return Self.filterRemoteSessions(coordinator.remoteSessions, query: searchQuery)
    }

    var body: some View {
        let edgeWidth: CGFloat = contrast == .increased ? 1.0 : (1.0 / max(displayScale, 1.0))

        VStack(spacing: 0) {
            sidebarTopBar
                .simultaneousGesture(chromeCloseDragGesture)
            searchBar
                .simultaneousGesture(chromeCloseDragGesture)
            conversationListArea
            bottomAccountBar
                .simultaneousGesture(chromeCloseDragGesture)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ZDRColor.rail.ignoresSafeArea())
        .contentShape(Rectangle())
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(contrast == .increased ? ZDRColor.hairlineStrong : ZDRColor.hairline)
                .frame(width: edgeWidth)
                .ignoresSafeArea()
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sessions.sidebar")
        .confirmationDialog(
            "Erase all sessions on this device?",
            isPresented: $showBurnAllConfirmation,
            titleVisibility: .visible
        ) {
            Button("Burn all sessions", role: .destructive, action: performConfirmBurnAllSessions)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently erases all local conversation history and clears memory buffers.")
        }
        .confirmationDialog(
            "Delete conversation?",
            isPresented: Binding(
                get: { pendingDeleteSession != nil },
                set: { if !$0 { pendingDeleteSession = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeleteSession
        ) { session in
            deleteSessionDialogActions(for: session)
        } message: { session in
            Text("This permanently erases \"\(session.title)\" from this device.")
        }
        .confirmationDialog(
            "Delete conversation?",
            isPresented: Binding(
                get: { pendingDeleteRemoteSession != nil },
                set: { if !$0 { pendingDeleteRemoteSession = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeleteRemoteSession
        ) { remote in
            deleteRemoteSessionDialogActions(for: remote)
        } message: { remote in
            let title = remote.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Untitled session"
                : remote.title
            Text("This permanently removes \"\(title)\" from \(coordinator.targetDisplayName).")
        }
        .alert(
            "Rename conversation",
            isPresented: Binding(
                get: { renamingSession != nil },
                set: {
                    if !$0 {
                        renamingSession = nil
                        renameDraft = ""
                    }
                }
            ),
            presenting: renamingSession
        ) { session in
            renameSessionAlertActions(for: session)
        }
        .alert(
            "Rename remote session",
            isPresented: Binding(
                get: { renamingRemoteSession != nil },
                set: {
                    if !$0 {
                        renamingRemoteSession = nil
                        renameDraft = ""
                    }
                }
            ),
            presenting: renamingRemoteSession
        ) { remote in
            renameRemoteSessionAlertActions(for: remote)
        }
        .zdrSensoryFeedback(.impact(weight: .heavy, intensity: 0.78), trigger: burnHapticTick, enabled: hapticsEnabled)
        .zdrSensoryFeedback(.selection, trigger: selectionHapticTick, enabled: hapticsEnabled)
    }

    @ViewBuilder
    internal func deleteSessionDialogActions(for session: ConversationSession) -> some View {
        Button("Delete conversation", role: .destructive) {
            performConfirmDeleteSession(session)
        }
        Button("Cancel", role: .cancel, action: performCancelDeleteSession)
    }

    @ViewBuilder
    internal func deleteRemoteSessionDialogActions(for remote: SessionSummaryView) -> some View {
        Button("Delete conversation", role: .destructive) {
            performConfirmDeleteRemoteSession(remote)
        }
        Button("Cancel", role: .cancel, action: performCancelDeleteRemoteSession)
    }

    @ViewBuilder
    internal func renameSessionAlertActions(for session: ConversationSession) -> some View {
        TextField("Conversation title", text: $renameDraft)
        Button("Save") {
            performConfirmRenameSession(session)
        }
        Button("Cancel", role: .cancel, action: performCancelRenameSession)
    }

    @ViewBuilder
    internal func renameRemoteSessionAlertActions(for remote: SessionSummaryView) -> some View {
        TextField("Session title", text: $renameDraft)
        Button("Save") {
            performConfirmRenameRemoteSession(remote)
        }
        Button("Cancel", role: .cancel, action: performCancelRenameRemoteSession)
    }

    // MARK: - 1. Top Bar

    private var sidebarTopBar: some View {
        HStack(spacing: ZDRSpacing.xs) {
            ZDRWordmark(size: .compact)

            Spacer(minLength: ZDRSpacing.xs)

            Button {
                isSearchFocused = false
                selectionHapticTick += 1
                onNewSession()
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.body.weight(.medium))
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .zdrGlassChrome(in: Circle(), interactive: true)
            .accessibilityIdentifier("sessions.newChatButton")
            .accessibilityLabel(Text("New conversation"))
        }
        .padding(.horizontal, ZDRSpacing.md)
        .padding(.top, ZDRSpacing.xs)
        .padding(.bottom, ZDRSpacing.sm)
    }

    // MARK: - 2. Inline Search Bar Capsule

    private var searchBar: some View {
        HStack(spacing: ZDRSpacing.xs) {
            Image(systemName: "magnifyingglass")
                .font(.footnote.weight(.medium))
                .foregroundStyle(ZDRColor.inkTertiary)
                .accessibilityHidden(true)

            TextField("Search conversations", text: $searchQuery)
                .font(ZDRTypography.control)
                .foregroundStyle(ZDRColor.inkPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(coordinator.disableKeyboardLearning)
                .submitLabel(.search)
                .focused($isSearchFocused)
                .accessibilityIdentifier("sessions.searchField")

            if !searchQuery.isEmpty {
                Button {
                    selectionHapticTick += 1
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("sessions.clearSearchButton")
                .accessibilityLabel(Text("Clear search"))
            }
        }
        .padding(.leading, ZDRSpacing.sm)
        .padding(.trailing, searchQuery.isEmpty ? ZDRSpacing.sm : 0)
        .frame(minHeight: ZDRSpacing.minTouchTarget)
        .background(ZDRColor.surface, in: Capsule())
        .zdrHairlineBorder(in: Capsule())
        .padding(.horizontal, ZDRSpacing.md)
        .padding(.bottom, ZDRSpacing.sm)
    }

    // MARK: - 3. Native Grouped Conversation List with Swipe & Context Actions

    @ViewBuilder
    private var conversationListArea: some View {
        let groups = groupedSessions
        let remotes = filteredRemoteSessions

        if coordinator.sessions.isEmpty && !showsRemoteSessions {
            emptySessionsView
        } else if groups.isEmpty && remotes.isEmpty {
            emptySearchView
        } else {
            List {
                if !remotes.isEmpty {
                    Section {
                        ForEach(remotes) { summary in
                            remoteSessionRow(summary)
                                .listRowInsets(
                                    EdgeInsets(
                                        top: 2,
                                        leading: ZDRSpacing.sm,
                                        bottom: 2,
                                        trailing: ZDRSpacing.sm
                                    )
                                )
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        }
                    } header: {
                        Text("On \(coordinator.targetDisplayName)")
                            .font(ZDRTypography.micro.weight(.medium))
                            .foregroundStyle(ZDRColor.inkTertiary)
                            .textCase(nil)
                            .accessibilityIdentifier("sessions.group.remote")
                            .accessibilityAddTraits(.isHeader)
                    }
                }

                ForEach(groups) { group in
                    Section {
                        ForEach(group.sessions) { session in
                            sessionRow(session)
                                .listRowInsets(
                                    EdgeInsets(
                                        top: 2,
                                        leading: ZDRSpacing.sm,
                                        bottom: 2,
                                        trailing: ZDRSpacing.sm
                                    )
                                )
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        }
                    } header: {
                        Text(group.title)
                            .font(ZDRTypography.micro.weight(.medium))
                            .foregroundStyle(ZDRColor.inkTertiary)
                            .textCase(nil)
                            .accessibilityIdentifier("sessions.group.\(group.id)")
                            .accessibilityAddTraits(.isHeader)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .contentMargins(.bottom, ZDRSpacing.sm, for: .scrollContent)
            .zdrSoftScrollEdge()
            .background(Color.clear)
            .environment(\.defaultMinListHeaderHeight, 24)
        }
    }

    private func remoteSessionRow(_ summary: SessionSummaryView) -> some View {
        let isActive = summary.id == coordinator.activeHarnessSessionID
        let rowShape = RoundedRectangle(cornerRadius: ZDRRadius.tool, style: .continuous)
        let activeFill: Color = colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
        let subtitle = Self.remoteSessionSubtitle(for: summary)
        let title = summary.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Untitled session"
            : summary.title
        let iconName: String = if summary.hasPendingApproval {
            "hand.raised.fill"
        } else if summary.activeInMemory {
            "bolt.horizontal.circle.fill"
        } else {
            "terminal"
        }
        let iconColor: Color = if summary.hasPendingApproval {
            ZDRColor.warning
        } else if isActive {
            ZDRColor.positive
        } else {
            ZDRColor.inkSecondary
        }

        return Button { performSelectRemoteSession(summary) } label: {
            HStack(spacing: 10) {
                Image(systemName: iconName)
                    .font(.callout)
                    .foregroundStyle(iconColor)
                    .frame(width: 22, alignment: .center)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        if summary.isPinned {
                            Image(systemName: "pin.fill")
                                .font(.caption2)
                                .foregroundStyle(ZDRColor.brandAccentText)
                                .accessibilityHidden(true)
                        }
                        Text(title)
                            .font(.subheadline.weight(isActive ? .medium : .regular))
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .lineLimit(1)
                    }

                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(summary.hasPendingApproval ? ZDRColor.warning : ZDRColor.inkSecondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if summary.createdAtMs > 0 {
                    Text(
                        Self.compactRelativeTimestamp(
                            Date(timeIntervalSince1970: Double(summary.createdAtMs) / 1000.0)
                        )
                    )
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(isActive ? ZDRColor.inkSecondary : ZDRColor.inkTertiary)
                    .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(minHeight: 52)
            .background(
                isActive ? activeFill : Color.clear,
                in: rowShape
            )
            .overlay {
                if isActive && contrast == .increased {
                    rowShape.strokeBorder(ZDRColor.hairlineStrong, lineWidth: 1.0)
                }
            }
            .contentShape(rowShape)
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                selectionHapticTick += 1
                pendingDeleteRemoteSession = summary
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .contextMenu {
            Button {
                renameDraft = title
                renamingRemoteSession = summary
            } label: {
                Label("Rename", systemImage: "pencil")
            }

            Button(role: .destructive) {
                selectionHapticTick += 1
                pendingDeleteRemoteSession = summary
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .accessibilityIdentifier("sessions.remoteRow.\(summary.id)")
        .accessibilityLabel(Text("\(title), \(subtitle)"))
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }

    private func sessionRow(_ session: ConversationSession) -> some View {
        let isActive = session.id == coordinator.activeSessionID
        let iconName = sessionIconName(for: session)
        let preview = Self.rowPreviewSubtitle(for: session)
        let rowShape = RoundedRectangle(cornerRadius: ZDRRadius.tool, style: .continuous)
        let activeFill: Color = colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface

        return Button {
            isSearchFocused = false
            selectionHapticTick += 1
            onSelectSession(session)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: iconName)
                    .font(.callout)
                    .foregroundStyle(isActive ? ZDRColor.inkPrimary : ZDRColor.inkSecondary)
                    .frame(width: 22, alignment: .center)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        if session.isPinned {
                            Image(systemName: "pin.fill")
                                .font(.caption2)
                                .foregroundStyle(ZDRColor.brandAccentText)
                                .accessibilityHidden(true)
                        }
                        Text(session.title)
                            .font(.subheadline.weight(isActive ? .medium : .regular))
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .lineLimit(1)
                    }

                    Text(preview)
                        .font(.caption)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(Self.compactRelativeTimestamp(session.updatedAt))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(isActive ? ZDRColor.inkSecondary : ZDRColor.inkTertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(minHeight: 52)
            .background(
                isActive ? activeFill : Color.clear,
                in: rowShape
            )
            .overlay {
                if isActive && contrast == .increased {
                    rowShape.strokeBorder(ZDRColor.hairlineStrong, lineWidth: 1.0)
                }
            }
            .contentShape(rowShape)
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button { performTogglePinSession(session) } label: {
                Label(
                    session.isPinned ? "Unpin" : "Pin",
                    systemImage: session.isPinned ? "pin.slash" : "pin"
                )
            }
            .tint(ZDRColor.brandAccent)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) { performRequestDeleteSession(session) } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .contextMenu {
            sessionContextMenuContent(for: session)
        }
        .accessibilityIdentifier("sessions.row.\(session.id)")
        .accessibilityLabel(Text("\(session.isPinned ? "Pinned, " : "")\(session.title), \(preview)"))
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }

    @ViewBuilder
    internal func sessionContextMenuContent(for session: ConversationSession) -> some View {
        Button {
            performTogglePinSession(session)
        } label: {
            Label(
                session.isPinned ? "Unpin" : "Pin",
                systemImage: session.isPinned ? "pin.slash" : "pin"
            )
        }

        Button {
            performBeginRenameSession(session)
        } label: {
            Label("Rename", systemImage: "pencil")
        }

        ShareLink(
            item: ZDRSessionMarkdownTransferable(
                sessionID: session.id,
                sessionTitle: session.title,
                coordinator: coordinator
            ),
            preview: SharePreview(session.title)
        ) {
            Label("Share Markdown", systemImage: "square.and.arrow.up")
        }

        Button(role: .destructive) {
            performRequestDeleteSession(session)
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    static func iconName(
        for session: ConversationSession,
        pairedHarnesses: [PairedHarnessStatus]
    ) -> String {
        if isCloudSandboxSession(session) {
            return "cube.fill"
        }
        guard session.targetIsHarness else { return "cloud" }
        if let hid = session.harnessID,
           let harness = pairedHarnesses.first(where: { $0.id == hid }),
           harness.kind == .desktop {
            return "desktopcomputer"
        }
        return "terminal"
    }

    private func sessionIconName(for session: ConversationSession) -> String {
        Self.iconName(for: session, pairedHarnesses: coordinator.pairedHarnesses)
    }

    internal func performChromeCloseDragChanged(translation: CGSize) {
        guard translation.width < 0,
              abs(translation.width) > abs(translation.height) * 1.4 else {
            return
        }
        isSearchFocused = false
        onCloseDragChanged(translation.width)
    }

    internal func performChromeCloseDragEnded(translationX: CGFloat, predictedX: CGFloat) {
        onCloseDragEnded(translationX, predictedX)
    }

    private var chromeCloseDragGesture: some Gesture {
        DragGesture(minimumDistance: 16, coordinateSpace: .global)
            .onChanged { value in
                performChromeCloseDragChanged(translation: value.translation)
            }
            .onEnded { value in
                performChromeCloseDragEnded(
                    translationX: value.translation.width,
                    predictedX: value.predictedEndTranslation.width
                )
            }
    }

    private var emptySessionsView: some View {
        VStack(spacing: ZDRSpacing.sm) {
            Spacer()
            Image(systemName: "bubble.left")
                .font(.title2.weight(.light))
                .foregroundStyle(ZDRColor.inkTertiary)
                .accessibilityHidden(true)
            Text("No saved conversations")
                .font(ZDRTypography.listTitle)
                .foregroundStyle(ZDRColor.inkPrimary)
            Text("Conversations stay only on this device until you burn them.")
                .font(ZDRTypography.metadata)
                .foregroundStyle(ZDRColor.inkSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, ZDRSpacing.lg)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(chromeCloseDragGesture)
    }

    private var emptySearchView: some View {
        VStack(spacing: ZDRSpacing.sm) {
            Spacer()
            Image(systemName: "magnifyingglass")
                .font(.title3.weight(.light))
                .foregroundStyle(ZDRColor.inkTertiary)
                .accessibilityHidden(true)
            Text("No matching conversations")
                .font(ZDRTypography.control)
                .foregroundStyle(ZDRColor.inkPrimary)
            Button("Clear search", action: performClearSearch)
            .font(ZDRTypography.metadata.weight(.medium))
            .foregroundStyle(ZDRColor.inkSecondary)
            .frame(minHeight: ZDRSpacing.minTouchTarget)
            .buttonStyle(.plain)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 4. Grounded Pinned Bottom Account & Settings Bar

    private var accountPrimaryLabel: String {
        switch coordinator.cloudAuthState {
        case .signedIn(let email, _, _):
            return email
        case .authorizing:
            return "Signing in to ZDR.sh"
        case .signedOut:
            return "Sign in to ZDR.sh"
        }
    }

    private var accountSubtitleLabel: String {
        switch coordinator.cloudAuthState {
        case .signedIn:
            return "Zero retention active"
        case .authorizing:
            return "Waiting for confirmation"
        case .signedOut:
            return "Private on-device history"
        }
    }

    private var bottomAccountBar: some View {
        VStack(spacing: 0) {
            ZDRHairlineDivider()

            HStack(spacing: 6) {
                Button(action: performAccountRowTap) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(accountPrimaryLabel)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        HStack(spacing: 5) {
                            if coordinator.isCloudSignedIn {
                                Circle()
                                    .fill(ZDRColor.positive)
                                    .frame(width: 5, height: 5)
                                    .accessibilityHidden(true)
                            }
                            Text(accountSubtitleLabel)
                                .font(.caption)
                                .foregroundStyle(ZDRColor.inkSecondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: ZDRSpacing.minTouchTarget, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("sessions.accountRow")
                .accessibilityHint(
                    Text(coordinator.isCloudSignedIn ? "Double tap to open Account and usage." : "Double tap to sign in.")
                )

                if !coordinator.sessions.isEmpty {
                    Button(action: performRequestBurnAll) {
                        Image(systemName: "flame")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(ZDRColor.dangerText)
                            .frame(width: 36, height: 36)
                            .background(ZDRColor.dangerTint, in: Circle())
                            .zdrHairlineBorder(in: Circle(), color: ZDRColor.danger.opacity(0.28), strongColor: ZDRColor.danger)
                            .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("sessions.burnAllButton")
                    .accessibilityLabel(Text("Burn all sessions"))
                }

                if coordinator.isCloudSignedIn, onOpenAgent != nil {
                    Button(action: performOpenAgent) {
                        Image(systemName: "sparkles")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .frame(width: 36, height: 36)
                            .background(ZDRColor.surfaceElevated, in: Circle())
                            .zdrHairlineBorder(in: Circle())
                            .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("sessions.agentButton")
                    .accessibilityLabel(Text("Your agent"))
                }

                Button {
                    isSearchFocused = false
                    selectionHapticTick += 1
                    onOpenSettings()
                } label: {
                    Image(systemName: "gearshape")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .frame(width: 36, height: 36)
                        .background(ZDRColor.surfaceElevated, in: Circle())
                        .zdrHairlineBorder(in: Circle())
                        .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("sessions.settingsButton")
                .accessibilityLabel(Text("Settings"))
            }
            .padding(.leading, ZDRSpacing.md)
            .padding(.trailing, 10)
            .padding(.vertical, ZDRSpacing.xs)
        }
        .background(ZDRColor.rail)
    }

    // MARK: - Internal Action Helpers

    internal func performConfirmBurnAllSessions() {
        isSearchFocused = false
        searchQuery = ""
        renameDraft = ""
        burnHapticTick += 1
        Task {
            await coordinator.burnAllSessions()
            ZDRIntentRouter.wipeVolatileCaches()
            onClose()
        }
    }

    internal func performConfirmDeleteSession(_ session: ConversationSession) {
        pendingDeleteSession = nil
        burnHapticTick += 1
        Task {
            await coordinator.burnSession(id: session.id)
            ZDRIntentRouter.wipeVolatileCaches()
        }
    }

    internal func performCancelDeleteSession() {
        pendingDeleteSession = nil
    }

    internal func performConfirmDeleteRemoteSession(_ remote: SessionSummaryView) {
        pendingDeleteRemoteSession = nil
        burnHapticTick += 1
        Task {
            await coordinator.deleteRemoteSession(id: remote.id)
        }
    }

    internal func performCancelDeleteRemoteSession() {
        pendingDeleteRemoteSession = nil
    }

    internal func performConfirmRenameSession(_ session: ConversationSession) {
        let updated = renameDraft
        renamingSession = nil
        renameDraft = ""
        Task {
            await coordinator.renameSession(id: session.id, title: updated)
        }
    }

    internal func performCancelRenameSession() {
        renamingSession = nil
        renameDraft = ""
    }

    internal func performConfirmRenameRemoteSession(_ remote: SessionSummaryView) {
        let updated = renameDraft
        renamingRemoteSession = nil
        renameDraft = ""
        Task {
            await coordinator.renameRemoteSession(id: remote.id, title: updated)
        }
    }

    internal func performCancelRenameRemoteSession() {
        renamingRemoteSession = nil
        renameDraft = ""
    }

    internal func performSelectRemoteSession(_ summary: SessionSummaryView) {
        isSearchFocused = false
        selectionHapticTick += 1
        if let onSelectRemoteSession {
            onSelectRemoteSession(summary)
        } else {
            Task { await coordinator.openRemoteSession(summary) }
            onClose()
        }
    }

    internal func performTogglePinSession(_ session: ConversationSession) {
        selectionHapticTick += 1
        Task { await coordinator.togglePinSession(id: session.id) }
    }

    internal func performBeginRenameSession(_ session: ConversationSession) {
        renameDraft = session.title
        renamingSession = session
    }

    internal func performRequestDeleteSession(_ session: ConversationSession) {
        selectionHapticTick += 1
        pendingDeleteSession = session
    }

    internal func performClearSearch() {
        selectionHapticTick += 1
        searchQuery = ""
    }

    internal func performAccountRowTap() {
        isSearchFocused = false
        selectionHapticTick += 1
        if coordinator.isCloudSignedIn {
            if let onOpenAccount {
                onOpenAccount()
            } else {
                withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                    coordinator.activeSheet = .accountHub
                }
            }
        } else {
            onOpenSignIn()
        }
    }

    internal func performRequestBurnAll() {
        isSearchFocused = false
        selectionHapticTick += 1
        showBurnAllConfirmation = true
    }

    internal func performOpenAgent() {
        isSearchFocused = false
        selectionHapticTick += 1
        onOpenAgent?()
    }

    // MARK: - Compact Timestamp Formatting

    static func compactRelativeTimestamp(_ date: Date, now: Date = Date()) -> String {
        let elapsed = max(0, now.timeIntervalSince(date))
        if elapsed < 60 {
            return "Now"
        }
        let minutes = Int(elapsed / 60)
        if minutes < 60 {
            return "\(minutes)m"
        }
        let hours = Int(elapsed / 3600)
        if hours < 24 {
            return "\(hours)h"
        }
        let days = Int(elapsed / 86_400)
        if days < 7 {
            return "\(days)d"
        }
        let weeks = days / 7
        if weeks < 5 {
            return "\(weeks)w"
        }
        let months = max(1, days / 30)
        return "\(months)mo"
    }
}
