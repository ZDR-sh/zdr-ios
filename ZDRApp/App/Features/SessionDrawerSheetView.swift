import SwiftUI
import ZDRDesignSystem
import ZDRProtocol

/// Screen 5: Curated Full-Height Slide-Over Sessions Sidebar.
/// Integrates directly over `RootAgentView` with inline live search, time-grouped
/// handcrafted rows, swipe-to-burn, and a grounded pinned account & settings bar.
struct SessionSidebarView: View {
    @Bindable var coordinator: HarnessCoordinator
    let onClose: () -> Void
    let onSelectSession: (ConversationSession) -> Void
    let onNewSession: () -> Void
    let onOpenSettings: () -> Void
    let onOpenSignIn: () -> Void
    let onCloseDragChanged: (CGFloat) -> Void
    let onCloseDragEnded: (CGFloat, CGFloat) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @State private var searchQuery = ""
    @State private var openSwipeSessionID: String?
    @State private var showBurnAllConfirmation = false
    @State private var renamingSession: ConversationSession?
    @State private var renameDraft = ""
    @State private var burnHapticTick = 0
    @State private var selectionHapticTick = 0

    private struct SessionGroup: Identifiable {
        let id: String
        let title: String
        let sessions: [ConversationSession]
    }

    private var filteredSessions: [ConversationSession] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return coordinator.sessions }
        return coordinator.sessions.filter { session in
            if session.title.localizedCaseInsensitiveContains(trimmed) { return true }
            if session.targetName.localizedCaseInsensitiveContains(trimmed) { return true }
            return session.messages.contains { $0.text.localizedCaseInsensitiveContains(trimmed) }
        }
    }

    private var groupedSessions: [SessionGroup] {
        let calendar = Calendar.current
        let now = Date()
        let startOfToday = calendar.startOfDay(for: now)
        let sevenDaysAgo = calendar.date(byAdding: .day, value: -7, to: startOfToday) ?? startOfToday

        var today: [ConversationSession] = []
        var yesterday: [ConversationSession] = []
        var previous7Days: [ConversationSession] = []
        var earlier: [ConversationSession] = []

        for session in filteredSessions {
            if calendar.isDateInToday(session.updatedAt) {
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
            "Erase all sessions on this iPhone?",
            isPresented: $showBurnAllConfirmation,
            titleVisibility: .visible
        ) {
            Button("Burn all sessions", role: .destructive) {
                burnHapticTick += 1
                Task {
                    await coordinator.burnAllSessions()
                    onClose()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently erases all local conversation history and clears memory buffers.")
        }
        .alert(
            "Rename conversation",
            isPresented: Binding(
                get: { renamingSession != nil },
                set: { if !$0 { renamingSession = nil } }
            ),
            presenting: renamingSession
        ) { session in
            TextField("Conversation title", text: $renameDraft)
            Button("Save") {
                let updated = renameDraft
                renamingSession = nil
                Task {
                    await coordinator.renameSession(id: session.id, title: updated)
                }
            }
            Button("Cancel", role: .cancel) {
                renamingSession = nil
            }
        }
        .sensoryFeedback(trigger: burnHapticTick) {
            hapticsEnabled ? .impact(weight: .heavy, intensity: 0.78) : nil
        }
        .sensoryFeedback(trigger: selectionHapticTick) {
            hapticsEnabled ? .selection : nil
        }
    }

    // MARK: - 1. Top Bar

    private var sidebarTopBar: some View {
        HStack(spacing: ZDRSpacing.xs) {
            HStack(spacing: ZDRSpacing.xs) {
                ZDRWordmark(size: .compact)

                ZDRMicroBadge(
                    "Private",
                    systemImage: "lock.shield.fill",
                    tone: .positive
                )
            }

            Spacer(minLength: ZDRSpacing.xs)

            Button {
                selectionHapticTick += 1
                openSwipeSessionID = nil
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
                .accessibilityIdentifier("sessions.searchField")

            if !searchQuery.isEmpty {
                Button {
                    selectionHapticTick += 1
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear search"))
            }
        }
        .padding(.horizontal, ZDRSpacing.sm)
        .frame(minHeight: 40)
        .background(ZDRColor.surface, in: Capsule())
        .zdrHairlineBorder(in: Capsule())
        .padding(.horizontal, ZDRSpacing.md)
        .padding(.bottom, ZDRSpacing.sm)
    }

    // MARK: - 3. Curated Grouped Conversation List

    @ViewBuilder
    private var conversationListArea: some View {
        if coordinator.sessions.isEmpty {
            emptySessionsView
        } else if groupedSessions.isEmpty {
            emptySearchView
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: ZDRSpacing.md) {
                    ForEach(groupedSessions) { group in
                        VStack(alignment: .leading, spacing: ZDRSpacing.xxs) {
                            Text(group.title)
                                .font(ZDRTypography.micro.weight(.medium))
                                .foregroundStyle(ZDRColor.inkTertiary)
                                .padding(.horizontal, ZDRSpacing.xs)
                                .padding(.bottom, 2)
                                .accessibilityAddTraits(.isHeader)

                            VStack(spacing: 3) {
                                ForEach(group.sessions) { session in
                                    sessionRowContainer(session)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, ZDRSpacing.sm)
                .padding(.top, ZDRSpacing.xxs)
                .padding(.bottom, ZDRSpacing.md)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private func sessionRowContainer(_ session: ConversationSession) -> some View {
        let isActive = session.id == coordinator.activeSessionID
        let iconName = sessionIconName(for: session)
        let preview = session.previewSnippet.isEmpty ? session.targetName : session.previewSnippet

        return SwipeToBurnSessionRow(
            sessionID: session.id,
            openSwipeID: $openSwipeSessionID,
            reduceMotion: reduceMotion,
            onBurn: {
                burnHapticTick += 1
                Task { await coordinator.burnSession(id: session.id) }
            }
        ) {
            Button {
                if openSwipeSessionID != nil {
                    withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                        openSwipeSessionID = nil
                    }
                    return
                }
                selectionHapticTick += 1
                onSelectSession(session)
            } label: {
                let rowShape = RoundedRectangle(cornerRadius: ZDRRadius.tool, style: .continuous)
                let activeFill: Color = colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
                HStack(spacing: 10) {
                    Image(systemName: iconName)
                        .font(.callout)
                        .foregroundStyle(isActive ? ZDRColor.inkPrimary : ZDRColor.inkSecondary)
                        .frame(width: 22, alignment: .center)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.title)
                            .font(.subheadline.weight(isActive ? .medium : .regular))
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .lineLimit(1)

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
            .contextMenu {
                Button {
                    selectionHapticTick += 1
                    onSelectSession(session)
                } label: {
                    Label("Open", systemImage: "arrow.up.right.square")
                }

                Button {
                    renameDraft = session.title
                    renamingSession = session
                } label: {
                    Label("Rename", systemImage: "pencil")
                }

                Button(role: .destructive) {
                    burnHapticTick += 1
                    Task { await coordinator.burnSession(id: session.id) }
                } label: {
                    Label("Burn session", systemImage: "flame")
                }
            }
            .accessibilityLabel(Text("\(session.title), \(preview)"))
            .accessibilityAddTraits(isActive ? [.isSelected] : [])
        }
    }

    private func sessionIconName(for session: ConversationSession) -> String {
        guard session.targetIsHarness else { return "cloud" }
        if let hid = session.harnessID,
           let harness = coordinator.pairedHarnesses.first(where: { $0.id == hid }),
           harness.kind == .desktop {
            return "desktopcomputer"
        }
        return "terminal"
    }

    private var chromeCloseDragGesture: some Gesture {
        DragGesture(minimumDistance: 16, coordinateSpace: .global)
            .onChanged { value in
                guard value.translation.width < 0,
                      abs(value.translation.width) > abs(value.translation.height) * 1.4 else {
                    return
                }
                openSwipeSessionID = nil
                onCloseDragChanged(value.translation.width)
            }
            .onEnded { value in
                onCloseDragEnded(value.translation.width, value.predictedEndTranslation.width)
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
            Text("Conversations stay only on this iPhone until you burn them.")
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
            Button("Clear search") {
                selectionHapticTick += 1
                searchQuery = ""
            }
            .font(ZDRTypography.metadata.weight(.medium))
            .foregroundStyle(ZDRColor.inkSecondary)
            .frame(minHeight: ZDRSpacing.minTouchTarget)
            .buttonStyle(.plain)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 4. Grounded Pinned Bottom Account & Settings Bar

    private var accountAvatarSeed: String? {
        switch coordinator.cloudAuthState {
        case .signedIn(let email, let accountName, _):
            let trimmedName = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedName.isEmpty && trimmedName.lowercased() != "zdr.sh" {
                return trimmedName
            }
            return email
        case .signedOut, .authorizing:
            return nil
        }
    }

    private var accountPrimaryLabel: String {
        switch coordinator.cloudAuthState {
        case .signedIn(let email, _, _):
            return email
        case .authorizing:
            return "Signing in to zdr.sh"
        case .signedOut:
            return "Sign in to zdr.sh"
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

            HStack(spacing: 4) {
                Button {
                    selectionHapticTick += 1
                    openSwipeSessionID = nil
                    if coordinator.isCloudSignedIn {
                        onOpenSettings()
                    } else {
                        onOpenSignIn()
                    }
                } label: {
                    HStack(spacing: 10) {
                        ZDRMonogramAvatar(text: accountAvatarSeed, size: 34)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(accountPrimaryLabel)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(ZDRColor.inkPrimary)
                                .lineLimit(1)
                                .truncationMode(.middle)

                            HStack(spacing: 4) {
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
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: ZDRSpacing.minTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("sessions.accountRow")

                if !coordinator.sessions.isEmpty {
                    Button {
                        selectionHapticTick += 1
                        openSwipeSessionID = nil
                        showBurnAllConfirmation = true
                    } label: {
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

                Button {
                    selectionHapticTick += 1
                    openSwipeSessionID = nil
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
            .padding(.leading, 14)
            .padding(.trailing, 10)
            .padding(.vertical, ZDRSpacing.xs)
        }
        .background(ZDRColor.rail)
    }

    // MARK: - Compact Timestamp Formatting

    private static func compactRelativeTimestamp(_ date: Date) -> String {
        let elapsed = max(0, Date().timeIntervalSince(date))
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

// MARK: - Lightweight Swipe-Left-to-Burn Row Container

private struct SwipeToBurnSessionRow<Content: View>: View {
    let sessionID: String
    @Binding var openSwipeID: String?
    let reduceMotion: Bool
    let onBurn: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var dragOffset: CGFloat = 0

    private let revealWidth: CGFloat = 76

    private var isRevealed: Bool {
        openSwipeID == sessionID
    }

    private var effectiveOffset: CGFloat {
        let base: CGFloat = isRevealed ? -revealWidth : 0
        return min(0, max(-revealWidth * 1.45, base + dragOffset))
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ZDRRadius.tool, style: .continuous)
        ZStack(alignment: .trailing) {
            if effectiveOffset < -2 {
                Button(role: .destructive) {
                    withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                        openSwipeID = nil
                        dragOffset = 0
                    }
                    onBurn()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "flame.fill")
                            .font(.caption.weight(.semibold))
                        Text("Burn")
                            .font(ZDRTypography.micro.weight(.semibold))
                    }
                    .foregroundStyle(ZDRColor.primaryActionInk)
                    .frame(width: max(revealWidth - 6, abs(effectiveOffset) - 6))
                    .frame(maxHeight: .infinity)
                    .background(ZDRColor.danger, in: shape)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Burn session"))
            }

            content()
                .offset(x: effectiveOffset)
                .highPriorityGesture(
                    DragGesture(minimumDistance: 18)
                        .onChanged { value in
                            guard abs(value.translation.width) > abs(value.translation.height) * 1.35 else {
                                return
                            }
                            if !isRevealed && value.translation.width > 0 {
                                return
                            }
                            dragOffset = value.translation.width
                        }
                        .onEnded { value in
                            let finalOffset = (isRevealed ? -revealWidth : 0) + value.translation.width
                            withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                                dragOffset = 0
                                if finalOffset < -revealWidth * 0.55 {
                                    openSwipeID = sessionID
                                } else if isRevealed {
                                    openSwipeID = nil
                                }
                            }
                        }
                )
        }
        .clipped()
    }
}
