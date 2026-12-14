import SwiftUI

// MARK: - Pure In-Conversation Find Engine

/// Searchable message snapshot projected into `ZDRConversationFindMatcher`.
public struct ZDRSearchableMessage: Equatable, Sendable {
    public let id: String
    public let text: String
    public let reasoning: String?
    public let toolText: String?

    public init(
        id: String,
        text: String,
        reasoning: String? = nil,
        toolText: String? = nil
    ) {
        self.id = id
        self.text = text
        self.reasoning = reasoning
        self.toolText = toolText
    }
}

/// Deterministic, zero-allocation-friendly in-conversation match locator.
public enum ZDRConversationFindMatcher: Sendable {
    public static func matchingMessageIDs(
        query: String,
        in messages: [ZDRSearchableMessage]
    ) -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var matches: [String] = []
        matches.reserveCapacity(min(messages.count, 16))
        for message in messages {
            if message.text.localizedCaseInsensitiveContains(trimmed) {
                matches.append(message.id)
            } else if let reasoning = message.reasoning,
                      reasoning.localizedCaseInsensitiveContains(trimmed) {
                matches.append(message.id)
            } else if let toolText = message.toolText,
                      toolText.localizedCaseInsensitiveContains(trimmed) {
                matches.append(message.id)
            }
        }
        return matches
    }
}

/// Value-type navigation state for stepping through in-conversation search matches.
public struct ZDRConversationFindState: Equatable, Sendable {
    public var isPresented: Bool = false
    public var query: String = ""
    public var matchedMessageIDs: [String] = []
    public var currentMatchIndex: Int = 0

    public init(
        isPresented: Bool = false,
        query: String = "",
        matchedMessageIDs: [String] = [],
        currentMatchIndex: Int = 0
    ) {
        self.isPresented = isPresented
        self.query = query
        self.matchedMessageIDs = matchedMessageIDs
        self.currentMatchIndex = currentMatchIndex
    }

    public var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var hasQuery: Bool {
        !trimmedQuery.isEmpty
    }

    public var activeMatchMessageID: String? {
        guard !matchedMessageIDs.isEmpty,
              matchedMessageIDs.indices.contains(currentMatchIndex) else {
            return nil
        }
        return matchedMessageIDs[currentMatchIndex]
    }

    public var matchCounterLabel: String? {
        guard hasQuery else { return nil }
        if matchedMessageIDs.isEmpty {
            return "0 of 0"
        }
        return "\(currentMatchIndex + 1) of \(matchedMessageIDs.count)"
    }

    public mutating func open(initialQuery: String = "", in messages: [ZDRSearchableMessage]) {
        isPresented = true
        if !initialQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            query = initialQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        recomputeMatches(in: messages, preferLatest: true)
    }

    public mutating func closeAndWipe() {
        isPresented = false
        query = ""
        matchedMessageIDs = []
        currentMatchIndex = 0
    }

    public mutating func updateQuery(_ newQuery: String, in messages: [ZDRSearchableMessage]) {
        query = newQuery
        recomputeMatches(in: messages, preferLatest: true)
    }

    public mutating func recomputeMatches(
        in messages: [ZDRSearchableMessage],
        preferLatest: Bool = false
    ) {
        let previousActiveID = activeMatchMessageID
        let updated = ZDRConversationFindMatcher.matchingMessageIDs(query: query, in: messages)
        matchedMessageIDs = updated
        guard !updated.isEmpty else {
            currentMatchIndex = 0
            return
        }
        if let previousActiveID, let preservedIndex = updated.firstIndex(of: previousActiveID) {
            currentMatchIndex = preservedIndex
        } else {
            currentMatchIndex = preferLatest ? (updated.count - 1) : 0
        }
    }

    @discardableResult
    public mutating func stepPrevious() -> String? {
        guard !matchedMessageIDs.isEmpty else { return nil }
        currentMatchIndex = (currentMatchIndex - 1 + matchedMessageIDs.count) % matchedMessageIDs.count
        return activeMatchMessageID
    }

    @discardableResult
    public mutating func stepNext() -> String? {
        guard !matchedMessageIDs.isEmpty else { return nil }
        currentMatchIndex = (currentMatchIndex + 1) % matchedMessageIDs.count
        return activeMatchMessageID
    }
}

// MARK: - Floating Liquid Glass In-Conversation Find Bar

/// Compact, zero-clutter Liquid Glass find capsule displayed beneath the top bar
/// exclusively while searching within the active conversation.
public struct ZDRConversationFindBar: View {
    @Binding public var query: String
    public let matchCounterLabel: String?
    public let hasMatches: Bool
    public let disableKeyboardLearning: Bool
    public let isFocused: FocusState<Bool>.Binding
    public let onPrevious: () -> Void
    public let onNext: () -> Void
    public let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled
    @State private var selectionTick = 0

    public init(
        query: Binding<String>,
        matchCounterLabel: String?,
        hasMatches: Bool,
        disableKeyboardLearning: Bool = true,
        isFocused: FocusState<Bool>.Binding,
        onPrevious: @escaping () -> Void,
        onNext: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self._query = query
        self.matchCounterLabel = matchCounterLabel
        self.hasMatches = hasMatches
        self.disableKeyboardLearning = disableKeyboardLearning
        self.isFocused = isFocused
        self.onPrevious = onPrevious
        self.onNext = onNext
        self.onClose = onClose
    }

    public var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                let shape = RoundedRectangle(cornerRadius: ZDRRadius.card, style: .continuous)
                VStack(alignment: .leading, spacing: ZDRSpacing.xxs) {
                    HStack(spacing: ZDRSpacing.xs) {
                        searchIcon
                        searchField
                    }
                    .padding(.top, ZDRSpacing.xs)
                    .padding(.leading, ZDRSpacing.md)
                    .padding(.trailing, query.isEmpty ? ZDRSpacing.md : ZDRSpacing.xxs)

                    HStack(spacing: ZDRSpacing.xs) {
                        counterView
                        Spacer(minLength: 0)
                        actionButtons
                    }
                    .padding(.leading, ZDRSpacing.md)
                    .padding(.trailing, ZDRSpacing.xxs)
                    .padding(.bottom, ZDRSpacing.xxs)
                }
                .background {
                    shape
                        .fill(ZDRColor.canvas)
                        .overlay {
                            shape.fill(ZDRColor.surfaceElevated)
                        }
                }
                .zdrHairlineBorder(in: shape, color: ZDRColor.hairlineStrong, strongColor: ZDRColor.hairlineStrong)
            } else {
                HStack(spacing: ZDRSpacing.xs) {
                    searchIcon
                    searchField
                    counterView
                    actionButtons
                }
                .padding(.leading, ZDRSpacing.md)
                .padding(.trailing, ZDRSpacing.xxs)
                .frame(minHeight: ZDRSpacing.minTouchTarget)
                .background {
                    Capsule()
                        .fill(ZDRColor.canvas)
                        .overlay {
                            Capsule()
                                .fill(ZDRColor.surfaceElevated)
                        }
                }
                .zdrHairlineBorder(in: Capsule(), color: ZDRColor.hairlineStrong, strongColor: ZDRColor.hairlineStrong)
            }
        }
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.36 : 0.12),
            radius: 14,
            x: 0,
            y: 4
        )
        .zdrSensoryFeedback(.selection, trigger: selectionTick, enabled: hapticsEnabled)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("canvas.findBar")
    }

    private var searchIcon: some View {
        Image(systemName: "magnifyingglass")
            .font(.footnote.weight(.medium))
            .foregroundStyle(ZDRColor.inkTertiary)
            .accessibilityHidden(true)
    }

    private var searchField: some View {
        HStack(spacing: 0) {
            TextField("Find in conversation", text: $query)
                .font(ZDRTypography.control)
                .foregroundStyle(ZDRColor.inkPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(disableKeyboardLearning)
                .submitLabel(.search)
                .focused(isFocused)
                .onSubmit(performSubmit)
                .accessibilityIdentifier("canvas.findTextField")

            if !query.isEmpty {
                Button(action: performClearQuery) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("findBar.clearQueryButton")
                .accessibilityLabel(Text("Clear search text"))
            }
        }
    }

    @ViewBuilder
    private var counterView: some View {
        if let matchCounterLabel {
            Text(matchCounterLabel)
                .font(ZDRTypography.micro.monospacedDigit())
                .foregroundStyle(hasMatches ? ZDRColor.inkSecondary : ZDRColor.inkTertiary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("canvas.findCounterLabel")
        }
    }

    private var actionButtons: some View {
        HStack(spacing: 0) {
            Button(action: performPrevious) {
                Image(systemName: "chevron.up")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(hasMatches ? ZDRColor.inkPrimary : ZDRColor.inkTertiary)
                    .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!hasMatches)
            .accessibilityIdentifier("canvas.findPreviousButton")
            .accessibilityLabel(Text("Previous match"))

            Button(action: performNext) {
                Image(systemName: "chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(hasMatches ? ZDRColor.inkPrimary : ZDRColor.inkTertiary)
                    .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!hasMatches)
            .accessibilityIdentifier("canvas.findNextButton")
            .accessibilityLabel(Text("Next match"))

            Button(action: performClose) {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("canvas.findCloseButton")
            .accessibilityLabel(Text("Close find"))
        }
    }

    internal func performSubmit() {
        if hasMatches {
            selectionTick += 1
            onNext()
        }
    }

    internal func performClearQuery() {
        selectionTick += 1
        query = ""
        isFocused.wrappedValue = true
    }

    internal func performPrevious() {
        selectionTick += 1
        onPrevious()
    }

    internal func performNext() {
        selectionTick += 1
        onNext()
    }

    internal func performClose() {
        selectionTick += 1
        onClose()
    }
}
