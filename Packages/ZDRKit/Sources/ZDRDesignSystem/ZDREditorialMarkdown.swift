import Foundation
import SwiftUI

/// Borderless, editorial assistant prose renderer directly on `ZDRColor.canvas`.
///
/// Supports headings (max `.semibold`), paragraphs, nested bullet/numbered lists,
/// checklists, refined editorial blockquotes, horizontally scrollable Markdown
/// tables, native display & inline Math/LaTeX typography, horizontal rules,
/// bold/italic/strikethrough, crisp inline code pills, O(1) cached block & syntax
/// highlighting across 12 language families, 120 Hz ProMotion token streaming
/// reveal, and safe `https://`-only link interception.
public struct EditorialMarkdownView: View, Equatable {
    public let markdown: String
    public let isStreaming: Bool
    public let streamID: String?
    public let onCopyCode: ((String) -> Void)?
    public let onOpenSafeURL: ((URL) -> Void)?

    public init(
        markdown: String,
        isStreaming: Bool = false,
        streamID: String? = nil,
        onCopyCode: ((String) -> Void)? = nil,
        onOpenSafeURL: ((URL) -> Void)? = nil
    ) {
        self.markdown = markdown
        self.isStreaming = isStreaming
        self.streamID = streamID
        self.onCopyCode = onCopyCode
        self.onOpenSafeURL = onOpenSafeURL
    }

    public nonisolated static func == (lhs: EditorialMarkdownView, rhs: EditorialMarkdownView) -> Bool {
        lhs.markdown == rhs.markdown
            && lhs.isStreaming == rhs.isStreaming
            && lhs.streamID == rhs.streamID
    }

    public var body: some View {
        let (blocks, hasOpenCodeFence): ([MarkdownBlock], Bool) = isStreaming
            ? ZDRMarkdownCache.shared.streamingBlocks(for: markdown, streamID: streamID)
            : (ZDRMarkdownCache.shared.blocks(for: markdown), false)
        let trailingBlockID = Self.streamingBlockID(for: blocks, isStreaming: isStreaming)

        VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
            ForEach(blocks) { block in
                let isTrailingStreaming = block.id == trailingBlockID
                MarkdownBlockRow(
                    block: block,
                    isStreamingBlock: isTrailingStreaming,
                    deferSyntaxHighlighting: isTrailingStreaming && hasOpenCodeFence,
                    streamID: streamID,
                    onCopyCode: onCopyCode
                )
                .equatable()
            }
        }
        .frame(maxWidth: ZDRSpacing.proseMaxWidth, alignment: .leading)
        .transaction { transaction in
            if isStreaming {
                transaction.animation = nil
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            Self.handleOpenURL(url, onOpenSafeURL: onOpenSafeURL)
        })
    }

    internal nonisolated static func handleOpenURL(
        _ url: URL,
        onOpenSafeURL: ((URL) -> Void)?
    ) -> OpenURLAction.Result {
        guard Self.isSafeExternalURL(url) else {
            return .discarded
        }
        if let onOpenSafeURL {
            onOpenSafeURL(url)
            return .handled
        }
        return .discarded
    }

    /// Maximum inline segment size parsed for rich Markdown/math spans before falling back
    /// to plain `AttributedString` so huge adversarial lines never stall the main thread.
    public nonisolated static let maxInlineParsedBytes: Int = 16_384

    /// Returns the sole block ID eligible for live 120 Hz streaming reveal (always the
    /// trailing block), ensuring all settled preceding blocks render as static plain `Text`
    /// with zero `CADisplayLink` or `TextRenderer` overhead.
    public nonisolated static func streamingBlockID(
        for blocks: [MarkdownBlock],
        isStreaming: Bool
    ) -> Int? {
        guard isStreaming else { return nil }
        return blocks.last?.id
    }

    /// Returns whether a list item at `itemIndex` inside a block should actively animate.
    public nonisolated static func isStreamingListItem(
        isStreamingBlock: Bool,
        itemIndex: Int,
        totalItems: Int
    ) -> Bool {
        isStreamingBlock && totalItems > 0 && itemIndex == totalItems - 1
    }

    public nonisolated static func parseInlineAttributed(_ raw: String, baseFont: Font = ZDRTypography.prose) -> AttributedString {
        guard !raw.isEmpty else { return AttributedString() }
        guard raw.utf8.count <= maxInlineParsedBytes else {
            return AttributedString(raw)
        }
        let segments = ZDRMathFormatter.splitInlineMath(raw)
        if segments.count == 1, case let .prose(onlyProse) = segments[0] {
            return parseMarkdownInlineSegment(onlyProse, baseFont: baseFont)
        }

        var combined = AttributedString()
        for segment in segments {
            switch segment {
            case let .prose(text):
                combined.append(parseMarkdownInlineSegment(text, baseFont: baseFont))
            case let .math(tex):
                var mathAttr = AttributedString(ZDRMathFormatter.format(tex))
                mathAttr.font = .system(.body, design: .serif).italic()
                mathAttr.foregroundColor = ZDRColor.inkPrimary
                combined.append(mathAttr)
            }
        }
        return combined
    }

    private nonisolated static func parseMarkdownInlineSegment(_ raw: String, baseFont: Font) -> AttributedString {
        guard !raw.isEmpty else { return AttributedString() }
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard var attributed = try? AttributedString(markdown: raw, options: options) else {
            return AttributedString(raw)
        }

        for run in attributed.runs {
            if let presentation = run.inlinePresentationIntent {
                if presentation.contains(.code) {
                    attributed[run.range].font = ZDRTypography.inlineCode
                    attributed[run.range].backgroundColor = ZDRColor.surfaceElevated
                    attributed[run.range].foregroundColor = ZDRColor.inkPrimary
                } else {
                    let isStrong = presentation.contains(.stronglyEmphasized)
                    let isEmphasized = presentation.contains(.emphasized)
                    if isStrong && isEmphasized {
                        attributed[run.range].font = baseFont.weight(.semibold).italic()
                        attributed[run.range].inlinePresentationIntent = presentation.subtracting([.stronglyEmphasized, .emphasized])
                    } else if isStrong {
                        attributed[run.range].font = baseFont.weight(.semibold)
                        attributed[run.range].inlinePresentationIntent = presentation.subtracting(.stronglyEmphasized)
                    } else if isEmphasized {
                        attributed[run.range].font = baseFont.italic()
                    }
                }
                if presentation.contains(.strikethrough) {
                    attributed[run.range].strikethroughStyle = .single
                    attributed[run.range].foregroundColor = ZDRColor.inkSecondary
                }
            }

            if let link = run.link {
                if Self.isSafeExternalURL(link) {
                    attributed[run.range].underlineStyle = .single
                    attributed[run.range].foregroundColor = ZDRColor.inkPrimary
                } else {
                    // Strip unsafe schemes (javascript:, file:, http:, custom)
                    attributed[run.range].link = nil
                }
            }
        }
        return attributed
    }

    public nonisolated static func isSafeExternalURL(_ url: URL) -> Bool {
        let raw = url.absoluteString
        guard !raw.isEmpty, raw.utf8.count <= 2048 else {
            return false
        }
        let candidates = [raw, raw.removingPercentEncoding].compactMap { $0 }
        for candidate in candidates {
            for scalar in candidate.unicodeScalars {
                let v = scalar.value
                if v <= 0x1F || (v >= 0x7F && v <= 0x9F) { return false }
                if v == 0x061C || (0x200B...0x200F).contains(v) || v == 0xFEFF { return false }
                if (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v) { return false }
                if (0xE0000...0xE007F).contains(v) { return false }
            }
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.user == nil,
              components.password == nil,
              let host = components.host,
              !host.isEmpty else {
            return false
        }
        return true
    }
}

// MARK: - Equatable Block Row (Skips Diffing Settled Blocks)

/// Isolates each Markdown block behind `Equatable` so SwiftUI completely skips body
/// evaluation for every settled preceding block while only the trailing block streams.
private struct MarkdownBlockRow: View, Equatable {
    let block: MarkdownBlock
    let isStreamingBlock: Bool
    let deferSyntaxHighlighting: Bool
    let streamID: String?
    let onCopyCode: ((String) -> Void)?

    @ScaledMetric(relativeTo: .body) private var bulletSize: CGFloat = 5

    nonisolated static func == (lhs: MarkdownBlockRow, rhs: MarkdownBlockRow) -> Bool {
        lhs.block == rhs.block
            && lhs.isStreamingBlock == rhs.isStreamingBlock
            && lhs.deferSyntaxHighlighting == rhs.deferSyntaxHighlighting
            && lhs.streamID == rhs.streamID
    }

    var body: some View {
        blockContent
            .transaction { transaction in
                if isStreamingBlock {
                    transaction.animation = nil
                }
            }
    }

    @ViewBuilder
    private var blockContent: some View {
        switch block.kind {
        case let .heading(level, text):
            let isPrimary = level <= 2
            let headingFont = isPrimary ? ZDRTypography.assistantHeading1 : ZDRTypography.assistantHeading2
            let fontKey = isPrimary ? "heading1" : "heading2"
            let attributed = ZDRMarkdownCache.shared.inlineAttributed(
                text,
                baseFontKey: fontKey,
                baseFont: headingFont,
                cacheResult: !isStreamingBlock,
                streamID: streamID
            )
            inlineBlockText(attributed, isStreaming: isStreamingBlock)
                .font(headingFont)
                .foregroundStyle(ZDRColor.inkPrimary)
                .padding(.top, ZDRSpacing.sm)
                .padding(.bottom, 0)
                .accessibilityAddTraits(.isHeader)

        case let .paragraph(text):
            let attributed = ZDRMarkdownCache.shared.inlineAttributed(
                text,
                baseFontKey: "prose",
                baseFont: ZDRTypography.prose,
                cacheResult: !isStreamingBlock,
                streamID: streamID
            )
            inlineBlockText(attributed, isStreaming: isStreamingBlock)
                .font(ZDRTypography.prose)
                .lineSpacing(4)
                .foregroundStyle(ZDRColor.inkPrimary)
                .fixedSize(horizontal: false, vertical: true)

        case let .unorderedList(items):
            VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    let isItemStreaming = EditorialMarkdownView.isStreamingListItem(
                        isStreamingBlock: isStreamingBlock,
                        itemIndex: index,
                        totalItems: items.count
                    )
                    let attributed = ZDRMarkdownCache.shared.inlineAttributed(
                        item.text,
                        baseFontKey: "prose",
                        baseFont: ZDRTypography.prose,
                        cacheResult: !isItemStreaming,
                        streamID: streamID
                    )
                    HStack(alignment: .firstTextBaseline, spacing: ZDRSpacing.xs) {
                        unorderedBulletMarker(depth: item.depth)
                            .accessibilityHidden(true)

                        inlineBlockText(attributed, isStreaming: isItemStreaming)
                            .font(ZDRTypography.prose)
                            .lineSpacing(4)
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(item.depth) * ZDRSpacing.md)
                }
            }

        case let .orderedList(items):
            VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    let isItemStreaming = EditorialMarkdownView.isStreamingListItem(
                        isStreamingBlock: isStreamingBlock,
                        itemIndex: index,
                        totalItems: items.count
                    )
                    let attributed = ZDRMarkdownCache.shared.inlineAttributed(
                        item.text,
                        baseFontKey: "prose",
                        baseFont: ZDRTypography.prose,
                        cacheResult: !isItemStreaming,
                        streamID: streamID
                    )
                    HStack(alignment: .firstTextBaseline, spacing: ZDRSpacing.xs) {
                        Text("\(item.ordinal).")
                            .font(ZDRTypography.metadata.monospacedDigit())
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .frame(minWidth: 18, alignment: .trailing)

                        inlineBlockText(attributed, isStreaming: isItemStreaming)
                            .font(ZDRTypography.prose)
                            .lineSpacing(4)
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(item.depth) * ZDRSpacing.md)
                }
            }

        case let .checklist(items):
            VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    let isItemStreaming = EditorialMarkdownView.isStreamingListItem(
                        isStreamingBlock: isStreamingBlock,
                        itemIndex: index,
                        totalItems: items.count
                    )
                    let attributed = ZDRMarkdownCache.shared.inlineAttributed(
                        item.text,
                        baseFontKey: "prose",
                        baseFont: ZDRTypography.prose,
                        cacheResult: !isItemStreaming,
                        streamID: streamID
                    )
                    HStack(alignment: .firstTextBaseline, spacing: ZDRSpacing.xs) {
                        Image(systemName: item.isChecked ? "checkmark.circle.fill" : "circle")
                            .font(.subheadline)
                            .foregroundStyle(item.isChecked ? ZDRColor.positive : ZDRColor.inkTertiary)
                            .accessibilityLabel(Text(item.isChecked ? "Completed" : "Not completed"))

                        inlineBlockText(attributed, isStreaming: isItemStreaming)
                            .font(ZDRTypography.prose)
                            .lineSpacing(4)
                            .foregroundStyle(item.isChecked ? ZDRColor.inkSecondary : ZDRColor.inkPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(item.depth) * ZDRSpacing.md)
                }
            }

        case let .blockquote(text):
            let attributed = ZDRMarkdownCache.shared.inlineAttributed(
                text,
                baseFontKey: "prose",
                baseFont: ZDRTypography.prose,
                cacheResult: !isStreamingBlock,
                streamID: streamID
            )
            inlineBlockText(attributed, isStreaming: isStreamingBlock)
                .font(ZDRTypography.prose)
                .italic()
                .lineSpacing(4)
                .foregroundStyle(ZDRColor.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, ZDRSpacing.sm + 2)
                .padding(.vertical, 2)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(ZDRColor.hairlineStrong.opacity(0.65))
                        .frame(width: 2)
                        .padding(.vertical, 3)
                        .accessibilityHidden(true)
                }
                .padding(.leading, ZDRSpacing.xxs)

        case let .mathBlock(tex):
            MathFormulaCard(tex: tex, onCopy: onCopyCode)

        case let .table(table):
            MarkdownTableView(table: table)

        case let .codeBlock(language, code):
            CodeBlockWell(
                language: language,
                code: code,
                deferSyntaxHighlighting: deferSyntaxHighlighting,
                onCopy: onCopyCode
            )

        case .horizontalRule:
            ZDRHairlineDivider()
                .padding(.vertical, ZDRSpacing.xxs)
        }
    }

    @ViewBuilder
    private func inlineBlockText(_ attributed: AttributedString, isStreaming: Bool) -> some View {
        if isStreaming {
            StreamingTextRevealView(
                attributedText: attributed,
                isStreaming: true
            )
        } else {
            Text(attributed)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func unorderedBulletMarker(depth: Int) -> some View {
        if depth == 0 {
            Circle()
                .fill(ZDRColor.inkTertiary)
                .frame(width: bulletSize, height: bulletSize)
                .offset(y: -bulletSize * 0.4)
        } else if depth == 1 {
            Circle()
                .strokeBorder(ZDRColor.inkTertiary, lineWidth: 1.1)
                .frame(width: bulletSize, height: bulletSize)
                .offset(y: -bulletSize * 0.4)
        } else {
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(ZDRColor.inkTertiary.opacity(0.85))
                .frame(width: max(4, bulletSize - 0.5), height: max(4, bulletSize - 0.5))
                .offset(y: -bulletSize * 0.4)
        }
    }
}

// MARK: - Compact Allocation-Free Text Cache Key

/// Compact `NSCache` key avoiding full-text string interpolation/copying on cache hits.
///
/// Stores a precomputed 64-bit FNV-1a hash, UTF-8 byte count, variant bitfield, optional
/// secondary tag (e.g. font/language identifier), and copy-on-write Swift `String` reference.
/// `isEqual` short-circuits on hash, count, variant, and secondary tag before comparing `text`.
public final class ZDRTextCacheKey: NSObject, @unchecked Sendable {
    public let contentHash: UInt64
    public let utf8Count: Int
    public let variant: Int
    public let secondaryTag: String
    public let text: String
    private let cachedHash: Int

    public init(text: String, variant: Int = 0, secondaryTag: String = "") {
        let h = Self.fnv1a64(text)
        self.contentHash = h
        self.utf8Count = text.utf8.count
        self.variant = variant
        self.secondaryTag = secondaryTag
        self.text = text

        var mixed = h
        mixed ^= UInt64(bitPattern: Int64(variant)) &* 0x9E37_79B9_7F4A_7C15
        mixed ^= UInt64(bitPattern: Int64(text.utf8.count)) &* 0xBF58_476D_1CE4_E5B9
        if !secondaryTag.isEmpty {
            mixed ^= Self.fnv1a64(secondaryTag) &* 0x94D0_49BB_1331_11EB
        }
        self.cachedHash = Int(truncatingIfNeeded: mixed)
        super.init()
    }

    public override var hash: Int {
        cachedHash
    }

    public override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? ZDRTextCacheKey else { return false }
        if self === other { return true }
        return contentHash == other.contentHash
            && utf8Count == other.utf8Count
            && variant == other.variant
            && secondaryTag == other.secondaryTag
            && text == other.text
    }

    public static func fnv1a64(_ string: String) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return hash
    }
}

// MARK: - Thread-Safe O(1) Markdown, Diff & Syntax Highlighting Cache

/// Thread-safe `NSCache`-backed memoizer for parsed Markdown block arrays,
/// inline `AttributedString` prose/headings/list items, parsed unified diffs, and
/// syntax-highlighted code trees.
///
/// Streaming markdown uses a separate volatile incremental slot (never inserting
/// transient prefixes into shared `NSCache`) so settled historical messages are
/// never evicted during 120 Hz streaming, and `clearAll()` wipes every cache and
/// volatile slot instantaneously on Burn.
public final class ZDRMarkdownCache: @unchecked Sendable {
    public static let shared = ZDRMarkdownCache()

    /// Maximum concurrent volatile streaming caches retained before LRU eviction.
    public static let maxConcurrentStreamingSlots: Int = 4
    private static let defaultStreamID: String = "default"

    private final class Box<Value>: NSObject {
        let value: Value
        init(_ value: Value) {
            self.value = value
        }
    }

    private struct VolatileStreamingState {
        var settledPrefix: String
        var settledUTF8Count: Int
        var settledBlocks: [MarkdownBlock]
        var lastFullMarkdown: String
        var lastFullUTF8Count: Int
        var lastFullBlocks: [MarkdownBlock]
        var lastHasOpenCodeFence: Bool
        var lastAccessSequence: UInt64
    }

    private struct VolatileInlineSlot {
        var raw: String
        var baseFontKey: String
        var attributed: AttributedString
        var lastAccessSequence: UInt64
    }

    private let blockCache = NSCache<ZDRTextCacheKey, Box<[MarkdownBlock]>>()
    private let inlineCache = NSCache<ZDRTextCacheKey, Box<AttributedString>>()
    private let highlightCache = NSCache<ZDRTextCacheKey, Box<AttributedString>>()
    private let linesCache = NSCache<ZDRTextCacheKey, Box<[AttributedString]>>()
    private let diffCache = NSCache<ZDRTextCacheKey, Box<ParsedDiff>>()

    private let volatileLock = NSLock()
    private var streamingStates: [String: VolatileStreamingState] = [:]
    private var volatileInlineSlots: [String: VolatileInlineSlot] = [:]
    private var streamingAccessClock: UInt64 = 0
    private var streamingIncrementalReuseCount: Int = 0
    private var streamingDeltaSettleCount: Int = 0
    private var streamingFullPrefixParseCount: Int = 0

    public init(countLimit: Int = 256, totalCostLimit: Int = 8 * 1024 * 1024) {
        blockCache.countLimit = countLimit
        blockCache.totalCostLimit = totalCostLimit
        inlineCache.countLimit = max(countLimit * 4, 512)
        inlineCache.totalCostLimit = totalCostLimit
        highlightCache.countLimit = countLimit
        highlightCache.totalCostLimit = totalCostLimit
        linesCache.countLimit = countLimit
        linesCache.totalCostLimit = totalCostLimit
        diffCache.countLimit = max(64, countLimit / 2)
        diffCache.totalCostLimit = totalCostLimit
    }

    private static func normalizedStreamID(_ streamID: String?) -> String {
        guard let streamID, !streamID.isEmpty else { return defaultStreamID }
        return streamID
    }

    private func evictStreamingLRUIfNeeded(keeping activeKey: String) {
        while streamingStates.count > Self.maxConcurrentStreamingSlots {
            guard let victim = streamingStates
                .filter({ $0.key != activeKey })
                .min(by: { $0.value.lastAccessSequence < $1.value.lastAccessSequence })?.key
            else {
                break
            }
            streamingStates.removeValue(forKey: victim)
        }
    }

    private func evictInlineLRUIfNeeded(keeping activeKey: String) {
        while volatileInlineSlots.count > Self.maxConcurrentStreamingSlots {
            guard let victim = volatileInlineSlots
                .filter({ $0.key != activeKey })
                .min(by: { $0.value.lastAccessSequence < $1.value.lastAccessSequence })?.key
            else {
                break
            }
            volatileInlineSlots.removeValue(forKey: victim)
        }
    }

    public func blocks(for markdown: String) -> [MarkdownBlock] {
        guard markdown.utf8.count <= EditorialMarkdownParser.maxParsedBytes else {
            return EditorialMarkdownParser.parse(markdown)
        }
        let key = blockCacheKey(for: markdown)
        if let cached = blockCache.object(forKey: key) {
            return cached.value
        }
        let parsed = EditorialMarkdownParser.parse(markdown)
        blockCache.setObject(Box(parsed), forKey: key, cost: max(1, markdown.utf8.count))
        return parsed
    }

    public func cachedBlocks(for markdown: String) -> [MarkdownBlock]? {
        guard markdown.utf8.count <= EditorialMarkdownParser.maxParsedBytes else {
            return nil
        }
        return blockCache.object(forKey: blockCacheKey(for: markdown))?.value
    }

    /// Incrementally parses live streaming markdown in O(1) amortized time per token without
    /// inserting transient prefixes into the shared `blockCache`, keeping settled historical
    /// messages resident in RAM. Only the unscanned suffix after the last settled block boundary
    /// is scanned, and newly settled blocks are parsed incrementally and appended to cached blocks.
    /// Keyed per `streamID` (bounded LRU of 4 slots) so concurrent streams never evict each other.
    public func streamingBlocks(
        for markdown: String,
        streamID: String? = nil
    ) -> (blocks: [MarkdownBlock], hasOpenCodeFence: Bool) {
        guard !markdown.isEmpty else {
            return ([], false)
        }

        let resolvedStreamID = Self.normalizedStreamID(streamID)
        let markdownUTF8Count = markdown.utf8.count

        volatileLock.lock()
        if var existing = streamingStates[resolvedStreamID],
           existing.lastFullUTF8Count == markdownUTF8Count,
           existing.lastFullMarkdown == markdown
        {
            streamingAccessClock &+= 1
            existing.lastAccessSequence = streamingAccessClock
            streamingStates[resolvedStreamID] = existing
            let result = (existing.lastFullBlocks, existing.lastHasOpenCodeFence)
            volatileLock.unlock()
            return result
        }
        let existingState = streamingStates[resolvedStreamID]
        let cachedPrefix = existingState?.settledPrefix ?? ""
        let cachedSettledUTF8Count = existingState?.settledUTF8Count ?? 0
        let cachedPrefixBlocks = existingState?.settledBlocks ?? []
        volatileLock.unlock()

        if markdownUTF8Count > EditorialMarkdownParser.maxParsedBytes {
            let fallback = EditorialMarkdownParser.parse(markdown)
            volatileLock.lock()
            streamingAccessClock &+= 1
            streamingStates[resolvedStreamID] = VolatileStreamingState(
                settledPrefix: "",
                settledUTF8Count: 0,
                settledBlocks: [],
                lastFullMarkdown: markdown,
                lastFullUTF8Count: markdownUTF8Count,
                lastFullBlocks: fallback,
                lastHasOpenCodeFence: false,
                lastAccessSequence: streamingAccessClock
            )
            evictStreamingLRUIfNeeded(keeping: resolvedStreamID)
            volatileLock.unlock()
            return (fallback, false)
        }

        let canReusePrefix = cachedSettledUTF8Count > 0
            && Self.hasExactUTF8Prefix(
                markdown,
                prefix: cachedPrefix,
                prefixUTF8Count: cachedSettledUTF8Count
            )

        let newSettledPrefix: String
        let newSettledUTF8Count: Int
        let prefixBlocks: [MarkdownBlock]
        let activeTail: String
        let hasOpenCodeFence: Bool
        let didReusePrefix: Bool
        let didDeltaSettle: Bool
        let didFullPrefixParse: Bool

        if canReusePrefix {
            let settledEnd = markdown.utf8.index(markdown.utf8.startIndex, offsetBy: cachedSettledUTF8Count)
            let deltaSplit = EditorialMarkdownParser.splitForStreaming(markdown[settledEnd...])
            didReusePrefix = true
            didFullPrefixParse = false

            if deltaSplit.settledPrefix.isEmpty {
                newSettledPrefix = cachedPrefix
                newSettledUTF8Count = cachedSettledUTF8Count
                prefixBlocks = cachedPrefixBlocks
                didDeltaSettle = false
            } else {
                let deltaBlocks = EditorialMarkdownParser.parse(deltaSplit.settledPrefix)
                var updated = cachedPrefixBlocks
                updated.reserveCapacity(cachedPrefixBlocks.count + deltaBlocks.count)
                let baseID = cachedPrefixBlocks.count
                for (offset, block) in deltaBlocks.enumerated() {
                    updated.append(MarkdownBlock(id: baseID + offset, kind: block.kind))
                }
                prefixBlocks = updated
                newSettledUTF8Count = cachedSettledUTF8Count + deltaSplit.settledPrefix.utf8.count
                let newSettledEnd = markdown.utf8.index(markdown.utf8.startIndex, offsetBy: newSettledUTF8Count)
                newSettledPrefix = String(markdown[markdown.startIndex..<newSettledEnd])
                didDeltaSettle = true
            }
            activeTail = deltaSplit.activeTail
            hasOpenCodeFence = deltaSplit.hasOpenCodeFence
        } else {
            let split = EditorialMarkdownParser.splitForStreaming(markdown)
            newSettledPrefix = split.settledPrefix
            newSettledUTF8Count = split.settledPrefix.utf8.count
            didReusePrefix = false
            didDeltaSettle = false
            if split.settledPrefix.isEmpty {
                prefixBlocks = []
                didFullPrefixParse = false
            } else {
                prefixBlocks = EditorialMarkdownParser.parse(split.settledPrefix)
                didFullPrefixParse = true
            }
            activeTail = split.activeTail
            hasOpenCodeFence = split.hasOpenCodeFence
        }

        let tailBlocks: [MarkdownBlock]
        if activeTail.isEmpty {
            tailBlocks = []
        } else {
            let parsedTail = EditorialMarkdownParser.parse(activeTail)
            let baseID = prefixBlocks.count
            tailBlocks = parsedTail.enumerated().map { offset, block in
                MarkdownBlock(id: baseID + offset, kind: block.kind)
            }
        }

        var combined: [MarkdownBlock] = []
        combined.reserveCapacity(prefixBlocks.count + tailBlocks.count)
        combined.append(contentsOf: prefixBlocks)
        combined.append(contentsOf: tailBlocks)

        volatileLock.lock()
        streamingAccessClock &+= 1
        if didReusePrefix { streamingIncrementalReuseCount += 1 }
        if didDeltaSettle { streamingDeltaSettleCount += 1 }
        if didFullPrefixParse { streamingFullPrefixParseCount += 1 }
        streamingStates[resolvedStreamID] = VolatileStreamingState(
            settledPrefix: newSettledPrefix,
            settledUTF8Count: newSettledUTF8Count,
            settledBlocks: prefixBlocks,
            lastFullMarkdown: markdown,
            lastFullUTF8Count: markdownUTF8Count,
            lastFullBlocks: combined,
            lastHasOpenCodeFence: hasOpenCodeFence,
            lastAccessSequence: streamingAccessClock
        )
        evictStreamingLRUIfNeeded(keeping: resolvedStreamID)
        volatileLock.unlock()

        return (combined, hasOpenCodeFence)
    }

    internal static func hasExactUTF8Prefix(
        _ source: String,
        prefix: String,
        prefixUTF8Count: Int
    ) -> Bool {
        guard prefixUTF8Count > 0 else { return true }
        guard source.utf8.count >= prefixUTF8Count else { return false }
        var srcCopy = source
        var pfxCopy = prefix
        return srcCopy.withUTF8 { srcBuf in
            pfxCopy.withUTF8 { pfxBuf in
                srcBuf.count >= prefixUTF8Count
                    && pfxBuf.count == prefixUTF8Count
                    && memcmp(srcBuf.baseAddress!, pfxBuf.baseAddress!, prefixUTF8Count) == 0
            }
        }
    }

    public func inlineAttributed(
        _ raw: String,
        baseFontKey: String,
        baseFont: Font = ZDRTypography.prose,
        cacheResult: Bool = true,
        streamID: String? = nil
    ) -> AttributedString {
        guard !raw.isEmpty else { return AttributedString() }
        if !cacheResult {
            let resolvedStreamID = Self.normalizedStreamID(streamID)
            volatileLock.lock()
            if var slot = volatileInlineSlots[resolvedStreamID],
               slot.baseFontKey == baseFontKey,
               slot.raw == raw
            {
                streamingAccessClock &+= 1
                slot.lastAccessSequence = streamingAccessClock
                volatileInlineSlots[resolvedStreamID] = slot
                let hit = slot.attributed
                volatileLock.unlock()
                return hit
            }
            volatileLock.unlock()

            let parsed = EditorialMarkdownView.parseInlineAttributed(raw, baseFont: baseFont)
            volatileLock.lock()
            streamingAccessClock &+= 1
            volatileInlineSlots[resolvedStreamID] = VolatileInlineSlot(
                raw: raw,
                baseFontKey: baseFontKey,
                attributed: parsed,
                lastAccessSequence: streamingAccessClock
            )
            evictInlineLRUIfNeeded(keeping: resolvedStreamID)
            volatileLock.unlock()
            return parsed
        }

        let key = inlineCacheKey(raw: raw, baseFontKey: baseFontKey)
        if let cached = inlineCache.object(forKey: key) {
            return cached.value
        }
        let parsed = EditorialMarkdownView.parseInlineAttributed(raw, baseFont: baseFont)
        inlineCache.setObject(Box(parsed), forKey: key, cost: max(1, raw.utf8.count * 2))
        return parsed
    }

    public func cachedInlineAttributed(
        _ raw: String,
        baseFontKey: String
    ) -> AttributedString? {
        guard !raw.isEmpty else { return nil }
        return inlineCache.object(forKey: inlineCacheKey(raw: raw, baseFontKey: baseFontKey))?.value
    }

    public func highlightedCode(
        _ code: String,
        language: String?,
        colorScheme: ColorScheme = .dark,
        isHighContrast: Bool = false
    ) -> AttributedString {
        _ = (colorScheme, isHighContrast)
        let key = syntaxCacheKey(code: code, language: language)
        if let cached = highlightCache.object(forKey: key) {
            return cached.value
        }
        let highlighted = CodeSyntaxHighlighter.highlight(code: code, language: language)
        highlightCache.setObject(Box(highlighted), forKey: key, cost: max(1, code.utf8.count * 2))
        return highlighted
    }

    public func cachedHighlightedCode(
        _ code: String,
        language: String?,
        colorScheme: ColorScheme = .dark,
        isHighContrast: Bool = false
    ) -> AttributedString? {
        _ = (colorScheme, isHighContrast)
        let key = syntaxCacheKey(code: code, language: language)
        return highlightCache.object(forKey: key)?.value
    }

    public func highlightedLines(
        _ code: String,
        language: String?,
        colorScheme: ColorScheme = .dark,
        isHighContrast: Bool = false
    ) -> [AttributedString] {
        _ = (colorScheme, isHighContrast)
        let key = syntaxCacheKey(code: code, language: language)
        if let cached = linesCache.object(forKey: key) {
            return cached.value
        }
        let full = highlightedCode(code, language: language)
        let lines = CodeSyntaxHighlighter.splitLines(full)
        linesCache.setObject(Box(lines), forKey: key, cost: max(1, code.utf8.count * 2))
        return lines
    }

    public func cachedHighlightedLines(
        _ code: String,
        language: String?,
        colorScheme: ColorScheme = .dark,
        isHighContrast: Bool = false
    ) -> [AttributedString]? {
        _ = (colorScheme, isHighContrast)
        let key = syntaxCacheKey(code: code, language: language)
        return linesCache.object(forKey: key)?.value
    }

    /// Parses and memoizes a unified diff so multi-file diff sheets open without re-parsing on every pass.
    public func parsedDiff(for unifiedDiff: String) -> ParsedDiff {
        guard !unifiedDiff.isEmpty else {
            return ParsedDiff(lines: [], addedCount: 0, removedCount: 0)
        }
        guard unifiedDiff.utf8.count <= EditorialMarkdownParser.maxParsedBytes else {
            return UnifiedDiffParser.parse(unifiedDiff)
        }
        let key = diffCacheKey(for: unifiedDiff)
        if let cached = diffCache.object(forKey: key) {
            return cached.value
        }
        let parsed = UnifiedDiffParser.parse(unifiedDiff)
        diffCache.setObject(Box(parsed), forKey: key, cost: max(1, unifiedDiff.utf8.count * 2))
        return parsed
    }

    public func cachedParsedDiff(for unifiedDiff: String) -> ParsedDiff? {
        guard !unifiedDiff.isEmpty, unifiedDiff.utf8.count <= EditorialMarkdownParser.maxParsedBytes else {
            return nil
        }
        return diffCache.object(forKey: diffCacheKey(for: unifiedDiff))?.value
    }

    public func clearAll() {
        blockCache.removeAllObjects()
        inlineCache.removeAllObjects()
        highlightCache.removeAllObjects()
        linesCache.removeAllObjects()
        diffCache.removeAllObjects()

        volatileLock.lock()
        streamingStates.removeAll()
        volatileInlineSlots.removeAll()
        streamingAccessClock = 0
        streamingIncrementalReuseCount = 0
        streamingDeltaSettleCount = 0
        streamingFullPrefixParseCount = 0
        volatileLock.unlock()
    }

    internal var incrementalPrefixReuseCount: Int {
        volatileLock.lock()
        defer { volatileLock.unlock() }
        return streamingIncrementalReuseCount
    }

    internal var incrementalDeltaSettleCount: Int {
        volatileLock.lock()
        defer { volatileLock.unlock() }
        return streamingDeltaSettleCount
    }

    internal var fullPrefixParseCount: Int {
        volatileLock.lock()
        defer { volatileLock.unlock() }
        return streamingFullPrefixParseCount
    }

    internal var hasVolatileStreamingState: Bool {
        volatileLock.lock()
        defer { volatileLock.unlock() }
        return !streamingStates.isEmpty || !volatileInlineSlots.isEmpty
    }

    internal var activeStreamingSlotCount: Int {
        volatileLock.lock()
        defer { volatileLock.unlock() }
        return streamingStates.count
    }

    internal func cachedStreamingPrefix(forStreamID streamID: String? = nil) -> String? {
        let resolvedStreamID = Self.normalizedStreamID(streamID)
        volatileLock.lock()
        defer { volatileLock.unlock() }
        return streamingStates[resolvedStreamID]?.settledPrefix
    }

    internal func cachedStreamingMarkdown(forStreamID streamID: String? = nil) -> String? {
        let resolvedStreamID = Self.normalizedStreamID(streamID)
        volatileLock.lock()
        defer { volatileLock.unlock() }
        return streamingStates[resolvedStreamID]?.lastFullMarkdown
    }

    private func blockCacheKey(for markdown: String) -> ZDRTextCacheKey {
        ZDRTextCacheKey(text: markdown, variant: 0)
    }

    private func diffCacheKey(for unifiedDiff: String) -> ZDRTextCacheKey {
        ZDRTextCacheKey(text: unifiedDiff, variant: 1)
    }

    private func inlineCacheKey(raw: String, baseFontKey: String) -> ZDRTextCacheKey {
        let variant: Int = switch baseFontKey {
        case "prose": 1
        case "heading1": 2
        case "heading2": 3
        case "tableHeader": 4
        case "tableCell": 5
        default: 6
        }
        return ZDRTextCacheKey(text: raw, variant: variant, secondaryTag: baseFontKey)
    }

    /// `CodeSyntaxHighlighter` emits adaptive dynamic `ZDRColor` tokens that resolve
    /// light, dark, and high-contrast variants natively at draw time, so caching strictly
    /// by `(code, normalizedLanguage)` eliminates 4x redundant cache entries.
    private func syntaxCacheKey(
        code: String,
        language: String?
    ) -> ZDRTextCacheKey {
        let lang = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return ZDRTextCacheKey(text: code, variant: 0, secondaryTag: lang)
    }
}

// MARK: - Native Editorial Display Math Formula Card

/// Serene recessed serif editorial formula card for display math (`$$...$$` / `\[...\]`).
public struct MathFormulaCard: View {
    public let tex: String
    public let onCopy: ((String) -> Void)?

    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled
    @State private var copyFeedback: ZDRTransientFeedbackState

    public init(tex: String, onCopy: ((String) -> Void)? = nil) {
        self.init(tex: tex, copyFeedback: ZDRTransientFeedbackState(), onCopy: onCopy)
    }

    internal init(tex: String, copyFeedback: ZDRTransientFeedbackState, onCopy: ((String) -> Void)? = nil) {
        self.tex = tex
        self._copyFeedback = State(initialValue: copyFeedback)
        self.onCopy = onCopy
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: ZDRRadius.tool, style: .continuous)
        let formatted = ZDRMathFormatter.format(tex)

        HStack(alignment: .center, spacing: ZDRSpacing.xs) {
            ScrollView(.horizontal, showsIndicators: false) {
                Text(formatted)
                    .font(.system(.title3, design: .serif).italic())
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .lineSpacing(5)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.vertical, ZDRSpacing.md)
                    .padding(.leading, ZDRSpacing.md)
                    .padding(.trailing, ZDRSpacing.xs)
                    .textSelection(.enabled)
            }
            .scrollEdgeEffectStyle(.soft, for: .horizontal)

            Button(action: performCopyTeX) {
                Image(systemName: copyFeedback.isActive ? "checkmark" : "doc.on.doc")
                    .font(.caption.weight(.medium))
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(copyFeedback.isActive ? ZDRColor.positive : ZDRColor.inkTertiary)
                    .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, ZDRSpacing.xxs)
            .accessibilityLabel(Text(copyFeedback.isActive ? "Copied TeX" : "Copy TeX"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ZDRColor.surface, in: shape)
        .clipShape(shape)
        .zdrHairlineBorder(in: shape)
        .sensoryFeedback(trigger: copyFeedback.isActive) {
            (hapticsEnabled && copyFeedback.isActive) ? .selection : nil
        }
        .onDisappear {
            copyFeedback.cancel()
        }
    }

    internal func performCopyTeX() {
        copyFeedback.trigger { onCopy?(tex) }
    }
}

// MARK: - Native LaTeX / Math Typography Formatter

/// Pure Swift mathematical typography engine converting LaTeX expressions into crisp
/// Unicode notation with zero WebView overhead. Safely ignores currency amounts (`$100`).
public enum ZDRMathFormatter: Sendable {
    public enum InlineSegment: Equatable, Sendable {
        case prose(String)
        case math(String)
    }

    private static func scalarString(_ value: UInt32) -> String {
        guard let scalar = UnicodeScalar(value) else { return "" }
        return String(scalar)
    }

    private static let symbolMap: [String: String] = [
        // Lowercase Greek
        "alpha": scalarString(0x03B1),
        "beta": scalarString(0x03B2),
        "gamma": scalarString(0x03B3),
        "delta": scalarString(0x03B4),
        "epsilon": scalarString(0x03B5),
        "varepsilon": scalarString(0x03B5),
        "zeta": scalarString(0x03B6),
        "eta": scalarString(0x03B7),
        "theta": scalarString(0x03B8),
        "vartheta": scalarString(0x03D1),
        "iota": scalarString(0x03B9),
        "kappa": scalarString(0x03BA),
        "lambda": scalarString(0x03BB),
        "mu": scalarString(0x03BC),
        "nu": scalarString(0x03BD),
        "xi": scalarString(0x03BE),
        "pi": scalarString(0x03C0),
        "rho": scalarString(0x03C1),
        "sigma": scalarString(0x03C3),
        "tau": scalarString(0x03C4),
        "upsilon": scalarString(0x03C5),
        "phi": scalarString(0x03C6),
        "varphi": scalarString(0x03D5),
        "chi": scalarString(0x03C7),
        "psi": scalarString(0x03C8),
        "omega": scalarString(0x03C9),
        // Uppercase Greek
        "Gamma": scalarString(0x0393),
        "Delta": scalarString(0x0394),
        "Theta": scalarString(0x0398),
        "Lambda": scalarString(0x039B),
        "Xi": scalarString(0x039E),
        "Pi": scalarString(0x03A0),
        "Sigma": scalarString(0x03A3),
        "Phi": scalarString(0x03A6),
        "Psi": scalarString(0x03A8),
        "Omega": scalarString(0x03A9),
        // Calculus, logic & relational operators
        "infty": scalarString(0x221E),
        "times": scalarString(0x00D7),
        "cdot": scalarString(0x00B7),
        "pm": scalarString(0x00B1),
        "mp": scalarString(0x2213),
        "div": scalarString(0x00F7),
        "leq": scalarString(0x2264),
        "le": scalarString(0x2264),
        "geq": scalarString(0x2265),
        "ge": scalarString(0x2265),
        "neq": scalarString(0x2260),
        "ne": scalarString(0x2260),
        "approx": scalarString(0x2248),
        "equiv": scalarString(0x2261),
        "sim": scalarString(0x223C),
        "propto": scalarString(0x221D),
        "in": scalarString(0x2208),
        "notin": scalarString(0x2209),
        "subset": scalarString(0x2282),
        "subseteq": scalarString(0x2286),
        "supset": scalarString(0x2283),
        "cup": scalarString(0x222A),
        "cap": scalarString(0x2229),
        "emptyset": scalarString(0x2205),
        "forall": scalarString(0x2200),
        "exists": scalarString(0x2203),
        "nabla": scalarString(0x2207),
        "partial": scalarString(0x2202),
        "sum": scalarString(0x2211),
        "prod": scalarString(0x220F),
        "int": scalarString(0x222B),
        "oint": scalarString(0x222E),
        "sqrt": scalarString(0x221A),
        "degree": scalarString(0x00B0),
        "ldots": scalarString(0x2026),
        "dots": scalarString(0x2026),
        "cdots": scalarString(0x22EF),
        // Arrows built via UnicodeScalar integer values for strict compliance
        "to": scalarString(0x2192),
        "rightarrow": scalarString(0x2192),
        "leftarrow": scalarString(0x2190),
        "leftrightarrow": scalarString(0x2194),
        "Rightarrow": scalarString(0x21D2),
        "Leftarrow": scalarString(0x21D0),
        "Leftrightarrow": scalarString(0x21D4),
        "mapsto": scalarString(0x21A6)
    ]

    private static let plainMathFunctions: Set<String> = [
        "sin", "cos", "tan", "cot", "sec", "csc",
        "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh",
        "log", "ln", "exp", "lim", "max", "min", "sup", "inf",
        "det", "arg", "mod", "gcd", "lcm"
    ]

    private static let superscriptMap: [Character: Character] = [
        "0": "\u{2070}", "1": "\u{00B9}", "2": "\u{00B2}", "3": "\u{00B3}",
        "4": "\u{2074}", "5": "\u{2075}", "6": "\u{2076}", "7": "\u{2077}",
        "8": "\u{2078}", "9": "\u{2079}", "+": "\u{207A}", "-": "\u{207B}",
        "=": "\u{207C}", "(": "\u{207D}", ")": "\u{207E}", "n": "\u{207F}",
        "i": "\u{2071}", "a": "\u{1D43}", "b": "\u{1D47}", "c": "\u{1D9C}",
        "d": "\u{1D48}", "e": "\u{1D49}", "f": "\u{1DA0}", "g": "\u{1D4D}",
        "h": "\u{02B0}", "j": "\u{02B2}", "k": "\u{1D4F}", "l": "\u{02E1}",
        "m": "\u{1D50}", "o": "\u{1D52}", "p": "\u{1D56}", "r": "\u{02B3}",
        "s": "\u{02E2}", "t": "\u{1D57}", "u": "\u{1D58}", "v": "\u{1D5B}",
        "w": "\u{02B7}", "x": "\u{02E3}", "y": "\u{02B8}", "z": "\u{1DBB}"
    ]

    private static let subscriptMap: [Character: Character] = [
        "0": "\u{2080}", "1": "\u{2081}", "2": "\u{2082}", "3": "\u{2083}",
        "4": "\u{2084}", "5": "\u{2085}", "6": "\u{2086}", "7": "\u{2087}",
        "8": "\u{2088}", "9": "\u{2089}", "+": "\u{208A}", "-": "\u{208B}",
        "=": "\u{208C}", "(": "\u{208D}", ")": "\u{208E}", "a": "\u{2090}",
        "e": "\u{2091}", "h": "\u{2095}", "i": "\u{1D62}", "j": "\u{2C7C}",
        "k": "\u{2096}", "l": "\u{2097}", "m": "\u{2098}", "n": "\u{2099}",
        "o": "\u{2092}", "p": "\u{209A}", "r": "\u{1D63}", "s": "\u{209B}",
        "t": "\u{209C}", "u": "\u{1D64}", "v": "\u{1D65}", "x": "\u{2093}"
    ]

    /// Splits inline prose and `$...$` math spans while safely ignoring currency (`$100`)
    /// and leaving inline backtick code spans untouched.
    public static func splitInlineMath(_ input: String) -> [InlineSegment] {
        guard input.contains("$") else {
            return [.prose(input)]
        }

        var segments: [InlineSegment] = []
        var proseBuffer = ""
        let end = input.endIndex
        var idx = input.startIndex

        func flushProse() {
            if !proseBuffer.isEmpty {
                segments.append(.prose(proseBuffer))
                proseBuffer = ""
            }
        }

        while idx < end {
            let ch = input[idx]

            // Preserve inline code spans verbatim (including nested backticks like ``a `b` c``)
            if ch == "`" {
                let start = idx
                var tickCount = 0
                while idx < end && input[idx] == "`" {
                    tickCount += 1
                    idx = input.index(after: idx)
                }
                while idx < end {
                    if input[idx] == "`" {
                        var closeCount = 0
                        while idx < end && input[idx] == "`" {
                            closeCount += 1
                            idx = input.index(after: idx)
                        }
                        if closeCount == tickCount {
                            break
                        }
                    } else {
                        idx = input.index(after: idx)
                    }
                }
                proseBuffer.append(contentsOf: input[start..<idx])
                continue
            }

            // Escaped dollar `\$`
            if ch == "\\" {
                let next = input.index(after: idx)
                if next < end && input[next] == "$" {
                    proseBuffer.append("$")
                    idx = input.index(after: next)
                    continue
                }
                proseBuffer.append(ch)
                idx = next
                continue
            }

            if ch == "$" {
                let afterOpen = input.index(after: idx)
                // Skip display math `$$` verbatim (consume both `$` characters together)
                if afterOpen < end && input[afterOpen] == "$" {
                    proseBuffer.append("$$")
                    idx = input.index(after: afterOpen)
                    continue
                }
                // Reject mid-identifier `$` (e.g. `foo$bar$`)
                let precededByIdentifier: Bool
                if idx > input.startIndex {
                    let before = input[input.index(before: idx)]
                    precededByIdentifier = before.isLetter || before.isNumber || before == "_"
                } else {
                    precededByIdentifier = false
                }
                // Ignore trailing `$`, mid-word `$`, or `$ ` (space after open)
                if !precededByIdentifier && afterOpen < end && !input[afterOpen].isWhitespace {
                    if let (mathContent, nextAfterClose) = matchInlineMath(in: input, from: afterOpen) {
                        flushProse()
                        segments.append(.math(mathContent))
                        idx = nextAfterClose
                        continue
                    }
                }
            }

            proseBuffer.append(ch)
            idx = input.index(after: idx)
        }

        flushProse()
        return segments.isEmpty ? [.prose(input)] : segments
    }

    private static func matchInlineMath(in input: String, from contentStart: String.Index) -> (String, String.Index)? {
        let end = input.endIndex
        var cursor = contentStart

        while cursor < end {
            let ch = input[cursor]
            if ch == "\n" { return nil }
            if ch == "\\" {
                let next = input.index(after: cursor)
                cursor = next < end ? input.index(after: next) : end
                continue
            }
            if ch == "$" {
                guard cursor > contentStart else { return nil }
                let prev = input[input.index(before: cursor)]
                guard !prev.isWhitespace && prev != "(" && prev != "[" else { return nil }
                let afterClose = input.index(after: cursor)
                // Reject currency ranges (`$50-$100`) and shell variable pairs (`$HOME/$PATH`, `${HOME}/${PATH}`)
                if afterClose < end {
                    let next = input[afterClose]
                    if next.isNumber || next.isLetter || next == "_" || next == "{" {
                        return nil
                    }
                }
                let candidate = String(input[contentStart..<cursor])
                guard isLikelyMathExpression(candidate) else {
                    return nil
                }
                return (candidate, afterClose)
            }
            cursor = input.index(after: cursor)
        }
        return nil
    }

    private static func isLikelyMathExpression(_ candidate: String) -> Bool {
        let trimmed = candidate.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }

        // Pure numeric / currency amounts like `$100` or `$1,200.50` are not math
        let isPureNumeric = trimmed.allSatisfy { $0.isNumber || $0 == "," || $0 == "." }
        if isPureNumeric { return false }

        // Currency shorthand like `$50k`, `$100M`, `$2.5B`
        if let first = trimmed.first, first.isNumber,
           let last = trimmed.last, "kKmMbB".contains(last),
           trimmed.count >= 2
        {
            let prefix = trimmed.dropLast()
            if prefix.allSatisfy({ $0.isNumber || $0 == "," || $0 == "." }) {
                return false
            }
        }

        // Currency sentence fragment starting with digits followed by space and words (`50 and `, `10 per `)
        if let first = trimmed.first, first.isNumber {
            let hasMathIndicator = trimmed.contains("\\")
                || trimmed.contains("=")
                || trimmed.contains("+")
                || trimmed.contains("^")
                || trimmed.contains("_")
                || trimmed.contains("<")
                || trimmed.contains(">")
                || trimmed.contains("*")
                || trimmed.contains("/")
            let hasSpace = trimmed.contains(" ")
            if hasSpace && !hasMathIndicator {
                return false
            }
        }
        return true
    }

    /// Formats a LaTeX math string into clean Unicode mathematical typography.
    public static func format(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let formatted = formatChunk(trimmed)
        return collapseExtraSpaces(formatted)
    }

    private static func formatChunk(_ input: String) -> String {
        var out = ""
        let end = input.endIndex
        var idx = input.startIndex

        while idx < end {
            let ch = input[idx]

            // LaTeX command: `\...`
            if ch == "\\" {
                let afterSlash = input.index(after: idx)
                guard afterSlash < end else {
                    idx = afterSlash
                    continue
                }
                let nextCh = input[afterSlash]

                // Escaped punctuation / spacing commands
                if !nextCh.isLetter {
                    switch nextCh {
                    case ",", ";", ":", "!", " ":
                        out.append(" ")
                    case "\\":
                        out.append("\n")
                    default:
                        out.append(nextCh)
                    }
                    idx = input.index(after: afterSlash)
                    continue
                }

                // Read command name
                var nameEnd = afterSlash
                while nameEnd < end && input[nameEnd].isLetter {
                    nameEnd = input.index(after: nameEnd)
                }
                let command = String(input[afterSlash..<nameEnd])
                idx = nameEnd

                switch command {
                case "frac", "dfrac", "tfrac":
                    let (num, afterNum) = readGroupOrToken(in: input, from: idx)
                    let (den, afterDen) = readGroupOrToken(in: input, from: afterNum)
                    idx = afterDen
                    let fmtNum = formatChunk(num).trimmingCharacters(in: .whitespaces)
                    let fmtDen = formatChunk(den).trimmingCharacters(in: .whitespaces)
                    let wrappedNum = needsGrouping(fmtNum) ? "(\(fmtNum))" : fmtNum
                    let wrappedDen = needsGrouping(fmtDen) ? "(\(fmtDen))" : fmtDen
                    out.append("\(wrappedNum)/\(wrappedDen)")

                case "sqrt":
                    let (arg, afterArg) = readGroupOrToken(in: input, from: idx)
                    idx = afterArg
                    let fmtArg = formatChunk(arg).trimmingCharacters(in: .whitespaces)
                    let root = scalarString(0x221A)
                    if fmtArg.count <= 2 && !fmtArg.contains(" ") {
                        out.append("\(root)\(fmtArg)")
                    } else {
                        out.append("\(root)(\(fmtArg))")
                    }

                case "text", "mathrm", "mathbf", "mathit", "mathsf", "mathtt", "operatorname":
                    let (arg, afterArg) = readGroupOrToken(in: input, from: idx)
                    idx = afterArg
                    out.append(arg)

                case "left", "right", "big", "Big", "bigg", "Bigg":
                    // Consume delimiter sizing hints transparently
                    continue

                case "quad", "qquad":
                    out.append("  ")

                default:
                    if let mapped = symbolMap[command] {
                        out.append(mapped)
                    } else if plainMathFunctions.contains(command) {
                        out.append(command)
                    } else {
                        out.append(command)
                    }
                }
                continue
            }

            // Superscript `^{...}` or `^x`
            if ch == "^" {
                let afterCaret = input.index(after: idx)
                let (content, nextIdx) = readGroupOrToken(in: input, from: afterCaret)
                idx = nextIdx
                let formatted = formatChunk(content).trimmingCharacters(in: .whitespaces)
                out.append(applyScript(formatted, map: superscriptMap, fallbackPrefix: "^"))
                continue
            }

            // Subscript `_{...}` or `_x`
            if ch == "_" {
                let afterUnderscore = input.index(after: idx)
                let (content, nextIdx) = readGroupOrToken(in: input, from: afterUnderscore)
                idx = nextIdx
                let formatted = formatChunk(content).trimmingCharacters(in: .whitespaces)
                out.append(applyScript(formatted, map: subscriptMap, fallbackPrefix: "_"))
                continue
            }

            // Grouping braces `{...}`
            if ch == "{" {
                let (content, nextIdx) = readGroupOrToken(in: input, from: idx)
                idx = nextIdx
                out.append(formatChunk(content))
                continue
            }

            if ch == "}" {
                idx = input.index(after: idx)
                continue
            }

            out.append(ch)
            idx = input.index(after: idx)
        }

        return out
    }

    private static func readGroupOrToken(in input: String, from start: String.Index) -> (String, String.Index) {
        let end = input.endIndex
        var cursor = start
        while cursor < end && input[cursor].isWhitespace {
            cursor = input.index(after: cursor)
        }
        guard cursor < end else { return ("", end) }

        if input[cursor] == "{" {
            var depth = 1
            let contentStart = input.index(after: cursor)
            cursor = contentStart
            while cursor < end && depth > 0 {
                let c = input[cursor]
                if c == "\\" {
                    let after = input.index(after: cursor)
                    cursor = after < end ? input.index(after: after) : end
                    continue
                }
                if c == "{" { depth += 1 }
                else if c == "}" { depth -= 1 }
                if depth == 0 {
                    return (String(input[contentStart..<cursor]), input.index(after: cursor))
                }
                cursor = input.index(after: cursor)
            }
            return (String(input[contentStart..<end]), end)
        }

        if input[cursor] == "\\" {
            var cmdEnd = input.index(after: cursor)
            while cmdEnd < end && input[cmdEnd].isLetter {
                cmdEnd = input.index(after: cmdEnd)
            }
            return (String(input[cursor..<cmdEnd]), cmdEnd)
        }

        let next = input.index(after: cursor)
        return (String(input[cursor..<next]), next)
    }

    private static func applyScript(
        _ content: String,
        map: [Character: Character],
        fallbackPrefix: String
    ) -> String {
        guard !content.isEmpty else { return "" }
        var converted = ""
        converted.reserveCapacity(content.count)
        for ch in content {
            if let mapped = map[ch] {
                converted.append(mapped)
            } else {
                return content.count == 1 ? "\(fallbackPrefix)\(content)" : "\(fallbackPrefix)(\(content))"
            }
        }
        return converted
    }

    private static func needsGrouping(_ expr: String) -> Bool {
        guard expr.count > 1 else { return false }
        return expr.contains(" ") || expr.contains("+") || expr.contains("-")
    }

    private static func collapseExtraSpaces(_ input: String) -> String {
        input
            .components(separatedBy: "\n")
            .map { line in
                line.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
            }
            .joined(separator: "\n")
    }
}

// MARK: - Editorial Markdown Table

private struct MarkdownTableView: View {
    let table: MarkdownTable

    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast

    private var hairlineWidth: CGFloat {
        contrast == .increased ? 1.0 : (1.0 / max(displayScale, 1.0))
    }

    private var hairlineColor: Color {
        contrast == .increased ? ZDRColor.hairlineStrong : ZDRColor.hairline
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ZDRRadius.tool, style: .continuous)
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                // Header row
                GridRow {
                    ForEach(Array(table.headers.enumerated()), id: \.offset) { colIndex, header in
                        if colIndex > 0 {
                            Rectangle()
                                .fill(hairlineColor)
                                .frame(width: hairlineWidth)
                                .gridCellUnsizedAxes(.vertical)
                                .accessibilityHidden(true)
                        }
                        let colAlign = table.alignment(at: colIndex)
                        Text(
                            ZDRMarkdownCache.shared.inlineAttributed(
                                header,
                                baseFontKey: "tableHeader",
                                baseFont: ZDRTypography.metadata.weight(.semibold)
                            )
                        )
                            .font(ZDRTypography.metadata.weight(.semibold))
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .multilineTextAlignment(colAlign.textAlignment)
                            .frame(minWidth: 72, maxWidth: 260, alignment: colAlign.frameAlignment)
                            .padding(.horizontal, ZDRSpacing.sm)
                            .padding(.vertical, 9)
                            .textSelection(.enabled)
                    }
                }
                .background(ZDRColor.surfaceElevated)

                // Body rows
                ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                    ZDRHairlineDivider()

                    GridRow {
                        ForEach(0..<table.headers.count, id: \.self) { colIndex in
                            if colIndex > 0 {
                                Rectangle()
                                    .fill(hairlineColor)
                                    .frame(width: hairlineWidth)
                                    .gridCellUnsizedAxes(.vertical)
                                    .accessibilityHidden(true)
                            }
                            let cell = colIndex < row.count ? row[colIndex] : ""
                            let colAlign = table.alignment(at: colIndex)
                            Text(
                                ZDRMarkdownCache.shared.inlineAttributed(
                                    cell,
                                    baseFontKey: "tableCell",
                                    baseFont: ZDRTypography.metadata
                                )
                            )
                                .font(ZDRTypography.metadata)
                                .lineSpacing(3)
                                .foregroundStyle(ZDRColor.inkPrimary)
                                .multilineTextAlignment(colAlign.textAlignment)
                                .frame(minWidth: 72, maxWidth: 260, alignment: colAlign.frameAlignment)
                                .padding(.horizontal, ZDRSpacing.sm)
                                .padding(.vertical, ZDRSpacing.xs)
                                .textSelection(.enabled)
                        }
                    }
                    .background(ZDRColor.surface)
                }
            }
        }
        .scrollEdgeEffectStyle(.soft, for: .horizontal)
        .background(ZDRColor.surface, in: shape)
        .clipShape(shape)
        .zdrHairlineBorder(in: shape)
    }
}

// MARK: - Flagship Code Block Well (Opaque Layer 1 Content)

public struct CodeBlockWell: View {
    public let language: String?
    public let code: String
    public let isFullScreen: Bool
    public let deferSyntaxHighlighting: Bool
    public let onCopy: ((String) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled
    @ScaledMetric(relativeTo: .caption2) private var gutterDigitWidth: CGFloat = 8

    @State private var copyFeedback: ZDRTransientFeedbackState
    @State private var userWrapOverride: Bool?
    @State private var isShowingFullScreen: Bool

    private var effectiveIsWrapped: Bool {
        userWrapOverride ?? dynamicTypeSize.isAccessibilitySize
    }

    public init(
        language: String? = nil,
        code: String,
        isFullScreen: Bool = false,
        deferSyntaxHighlighting: Bool = false,
        onCopy: ((String) -> Void)? = nil
    ) {
        self.init(
            language: language,
            code: code,
            isFullScreen: isFullScreen,
            deferSyntaxHighlighting: deferSyntaxHighlighting,
            copyFeedback: ZDRTransientFeedbackState(),
            initiallyShowingFullScreen: false,
            onCopy: onCopy
        )
    }

    internal init(
        language: String? = nil,
        code: String,
        isFullScreen: Bool = false,
        deferSyntaxHighlighting: Bool = false,
        copyFeedback: ZDRTransientFeedbackState,
        initiallyShowingFullScreen: Bool = false,
        onCopy: ((String) -> Void)? = nil
    ) {
        self.language = language
        self.code = code
        self.isFullScreen = isFullScreen
        self.deferSyntaxHighlighting = deferSyntaxHighlighting
        self._copyFeedback = State(initialValue: copyFeedback)
        self._isShowingFullScreen = State(initialValue: initiallyShowingFullScreen)
        self.onCopy = onCopy
    }

    public nonisolated static func countLines(in code: String) -> Int {
        var count = 1
        for byte in code.utf8 where byte == 0x0A {
            count += 1
        }
        return count
    }

    private var languageMetadata: CodeLanguageMetadata {
        CodeLanguageMetadata.resolve(language)
    }

    public var body: some View {
        let lineCount = Self.countLines(in: code)
        let showGutter = lineCount >= 4
        let shape = RoundedRectangle(cornerRadius: ZDRRadius.tool, style: .continuous)

        VStack(alignment: .leading, spacing: 0) {
            headerBar(lineCount: lineCount)

            ZDRHairlineDivider()

            codeBody(lineCount: lineCount, showGutter: showGutter)
        }
        .background(ZDRColor.codeWell, in: shape)
        .clipShape(shape)
        .zdrHairlineBorder(in: shape)
        .sensoryFeedback(trigger: copyFeedback.isActive) {
            (hapticsEnabled && copyFeedback.isActive) ? .selection : nil
        }
        .zdrSensoryFeedback(.selection, trigger: effectiveIsWrapped, enabled: hapticsEnabled)
        .sheet(isPresented: $isShowingFullScreen) {
            FullScreenCodeViewerSheet(
                language: language,
                code: code,
                initialWrapped: effectiveIsWrapped,
                onCopy: onCopy
            )
        }
        .onDisappear {
            copyFeedback.cancel()
        }
    }

    private func headerBar(lineCount: Int) -> some View {
        let meta = languageMetadata
        return HStack(spacing: ZDRSpacing.xs) {
            HStack(spacing: 6) {
                Image(systemName: meta.symbolName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .accessibilityHidden(true)

                Text(meta.displayName)
                    .font(ZDRTypography.micro.weight(.semibold))
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .lineLimit(1)

                if !dynamicTypeSize.isAccessibilitySize {
                    Text(lineCount == 1 ? "1 line" : "\(lineCount) lines")
                        .font(ZDRTypography.micro.monospacedDigit())
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: ZDRSpacing.xxs)

            HStack(spacing: 0) {
                Button(action: performToggleWrap) {
                    Image(systemName: "arrow.turn.down.left")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(effectiveIsWrapped ? ZDRColor.inkPrimary : ZDRColor.inkSecondary)
                        .frame(width: 28, height: 28)
                        .background(
                            effectiveIsWrapped ? ZDRColor.surfaceElevated : Color.clear,
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                        .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(effectiveIsWrapped ? "Disable line wrap" : "Wrap long lines"))
                .accessibilityValue(Text(effectiveIsWrapped ? "On" : "Off"))

                if !isFullScreen {
                    Button(action: performExpandFullScreen) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Expand code"))
                }

                Button(action: performCopyCode) {
                    HStack(spacing: 4) {
                        Image(systemName: copyFeedback.isActive ? "checkmark" : "doc.on.doc")
                            .font(.caption.weight(.medium))
                            .contentTransition(.symbolEffect(.replace))
                        if dynamicTypeSize < .xxxLarge {
                            Text(copyFeedback.isActive ? "Copied" : "Copy")
                                .font(ZDRTypography.micro.weight(.medium))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .foregroundStyle(copyFeedback.isActive ? ZDRColor.positive : ZDRColor.inkSecondary)
                    .padding(.horizontal, ZDRSpacing.xs)
                    .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(copyFeedback.isActive ? "Copied code" : "Copy code"))
            }
        }
        .padding(.leading, ZDRSpacing.sm)
        .padding(.trailing, ZDRSpacing.xxs)
        .background(ZDRColor.surface)
    }

    @ViewBuilder
    private func codeBody(lineCount: Int, showGutter: Bool) -> some View {
        let digitCount = max(2, String(lineCount).count)
        let gutterWidth = CGFloat(digitCount) * gutterDigitWidth + 8

        if deferSyntaxHighlighting {
            streamingPlainCodeBody
        } else if effectiveIsWrapped {
            let lines = ZDRMarkdownCache.shared.highlightedLines(code, language: language)
            codeLinesStack(lines: lines, showGutter: showGutter, gutterWidth: gutterWidth)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(ZDRSpacing.sm)
        } else if showGutter {
            let lines = ZDRMarkdownCache.shared.highlightedLines(code, language: language)
            if lines.count > Self.eagerStackLineLimit {
                ScrollView([.horizontal, .vertical], showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        codeLineRows(lines: lines, showGutter: true, gutterWidth: gutterWidth, wrap: false)
                    }
                    .padding(.vertical, ZDRSpacing.sm)
                    .padding(.horizontal, ZDRSpacing.sm)
                }
                .scrollEdgeEffectStyle(.soft, for: .horizontal)
                .frame(maxHeight: isFullScreen ? nil : Self.largeUnwrappedViewportHeight)
            } else {
                ScrollView(.horizontal, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 3) {
                        codeLineRows(lines: lines, showGutter: true, gutterWidth: gutterWidth, wrap: false)
                    }
                    .padding(.vertical, ZDRSpacing.sm)
                    .padding(.horizontal, ZDRSpacing.sm)
                }
                .scrollEdgeEffectStyle(.soft, for: .horizontal)
            }
        } else {
            let highlighted = ZDRMarkdownCache.shared.highlightedCode(code, language: language)
            ScrollView(.horizontal, showsIndicators: true) {
                Text(highlighted)
                    .font(ZDRTypography.codeBlock)
                    .lineSpacing(3)
                    .fixedSize(horizontal: true, vertical: false)
                    .textSelection(.enabled)
                    .padding(.vertical, ZDRSpacing.sm)
                    .padding(.horizontal, ZDRSpacing.sm)
            }
            .scrollEdgeEffectStyle(.soft, for: .horizontal)
        }
    }

    /// Lightweight single-`Text` streaming code body rendered while an open code fence
    /// is actively receiving tokens, avoiding O(L) per-token line splitting and row diffing.
    @ViewBuilder
    private var streamingPlainCodeBody: some View {
        let displayCode = code.isEmpty ? " " : code
        if effectiveIsWrapped {
            Text(displayCode)
                .font(ZDRTypography.codeBlock)
                .lineSpacing(3)
                .foregroundStyle(ZDRColor.inkPrimary)
                .allowsTightening(false)
                .typesettingLanguage(.explicit(Locale.Language(identifier: "zxx")))
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.disabled)
                .padding(ZDRSpacing.sm)
        } else {
            ScrollView(.horizontal, showsIndicators: true) {
                Text(displayCode)
                    .font(ZDRTypography.codeBlock)
                    .lineSpacing(3)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .allowsTightening(false)
                    .fixedSize(horizontal: true, vertical: true)
                    .textSelection(.disabled)
                    .padding(.vertical, ZDRSpacing.sm)
                    .padding(.horizontal, ZDRSpacing.sm)
            }
            .scrollEdgeEffectStyle(.soft, for: .horizontal)
        }
    }

    /// Maximum line count rendered eagerly in a regular `VStack` before deferring to
    /// virtualized `LazyVStack` (wrapped mode or 2D `ScrollView([.horizontal, .vertical])`
    /// in unwrapped mode).
    public nonisolated static let eagerStackLineLimit: Int = 80

    /// Maximum inline viewport height for large settled unwrapped code blocks
    /// (`lines.count > eagerStackLineLimit`) so 2D `ScrollView([.horizontal, .vertical])`
    /// proposes a finite height and truly virtualizes `LazyVStack` rows.
    public nonisolated static let largeUnwrappedViewportHeight: CGFloat = 460

    @ViewBuilder
    private func codeLinesStack(
        lines: [AttributedString],
        showGutter: Bool,
        gutterWidth: CGFloat
    ) -> some View {
        if lines.count > Self.eagerStackLineLimit {
            LazyVStack(alignment: .leading, spacing: 3) {
                codeLineRows(lines: lines, showGutter: showGutter, gutterWidth: gutterWidth, wrap: true)
            }
        } else {
            VStack(alignment: .leading, spacing: 3) {
                codeLineRows(lines: lines, showGutter: showGutter, gutterWidth: gutterWidth, wrap: true)
            }
        }
    }

    @ViewBuilder
    private func codeLineRows(
        lines: [AttributedString],
        showGutter: Bool,
        gutterWidth: CGFloat,
        wrap: Bool
    ) -> some View {
        ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
            HStack(alignment: .firstTextBaseline, spacing: ZDRSpacing.sm) {
                if showGutter {
                    Text("\(index + 1)")
                        .font(ZDRTypography.micro.monospacedDigit())
                        .foregroundStyle(ZDRColor.inkTertiary.opacity(0.65))
                        .lineLimit(1)
                        .frame(width: gutterWidth, alignment: .trailing)
                        .accessibilityHidden(true)
                }

                if wrap {
                    let indentConfig = Self.wrappedIndentConfig(
                        isAccessibilitySize: dynamicTypeSize.isAccessibilitySize,
                        gutterDigitWidth: gutterDigitWidth
                    )
                    let wrapped = Self.extractWrappedIndentation(line, maxColumns: indentConfig.maxColumns)
                    Text(wrapped.trimmed)
                        .font(ZDRTypography.codeBlock)
                        .lineSpacing(3)
                        .allowsTightening(false)
                        .typesettingLanguage(.explicit(Locale.Language(identifier: "zxx")))
                        .multilineTextAlignment(.leading)
                        .padding(.leading, CGFloat(wrapped.indentColumns) * indentConfig.columnWidth)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                } else {
                    Text(line.characters.isEmpty ? AttributedString(" ") : line)
                        .font(ZDRTypography.codeBlock)
                        .lineSpacing(3)
                        .allowsTightening(false)
                        .fixedSize(horizontal: true, vertical: true)
                        .textSelection(.enabled)
                }
            }
        }
    }

    /// Computes the maximum visual indentation columns and per-column step width for
    /// wrapped code lines, keeping deeply indented code readable at Accessibility sizes.
    public nonisolated static func wrappedIndentConfig(
        isAccessibilitySize: Bool,
        gutterDigitWidth: CGFloat
    ) -> (maxColumns: Int, columnWidth: CGFloat) {
        if isAccessibilitySize {
            return (6, min(gutterDigitWidth * 0.65, 11))
        }
        return (8, gutterDigitWidth)
    }

    /// Extracts leading spaces and tabs (4 columns per tab) into a capped column count
    /// while slicing leading whitespace out of the displayed `AttributedString` ONLY.
    ///
    /// Rendering the trimmed `Text` with `.padding(.leading, ...)` guarantees CoreText
    /// never breaks immediately after leading indentation and leaves an orphan blank line
    /// beside the line-number gutter on narrow Accessibility Dynamic Type widths.
    /// Also disables linguistic hyphenation on the display string; raw copied `code` is untouched.
    public nonisolated static func extractWrappedIndentation(
        _ line: AttributedString,
        maxColumns: Int = 8
    ) -> (indentColumns: Int, trimmed: AttributedString) {
        let safeCap = max(0, maxColumns)
        let chars = line.characters
        guard !chars.isEmpty else {
            return (0, disablingHyphenation(in: AttributedString(" ")))
        }

        var firstNonIndent = chars.startIndex
        var columns = 0
        while firstNonIndent < chars.endIndex {
            let ch = chars[firstNonIndent]
            if ch == " " {
                columns += 1
                firstNonIndent = chars.index(after: firstNonIndent)
            } else if ch == "\t" {
                columns += 4
                firstNonIndent = chars.index(after: firstNonIndent)
            } else {
                break
            }
        }

        guard firstNonIndent < chars.endIndex else {
            return (0, disablingHyphenation(in: AttributedString(" ")))
        }

        let trimmed = firstNonIndent > chars.startIndex
            ? AttributedString(line[firstNonIndent..<chars.endIndex])
            : line
        return (min(columns, safeCap), disablingHyphenation(in: trimmed))
    }

    /// Disables automatic linguistic hyphenation on a display code line by marking it
    /// with ISO 639-2 `"zxx"` (no linguistic content), so long wrapped code identifiers
    /// never gain misleading literal `-` characters at accessibility text sizes.
    public nonisolated static func disablingHyphenation(in line: AttributedString) -> AttributedString {
        var result = line
        result.languageIdentifier = "zxx"
        return result
    }

    internal func performToggleWrap() {
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            userWrapOverride = !effectiveIsWrapped
        }
    }

    internal func performExpandFullScreen() {
        isShowingFullScreen = true
    }

    internal func performCopyCode() {
        copyFeedback.trigger { onCopy?(code) }
    }
}

// MARK: - Full-Screen Code Viewer Sheet

public struct FullScreenCodeViewerSheet: View {
    public let language: String?
    public let code: String
    public let onCopy: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled
    @ScaledMetric(relativeTo: .caption2) private var gutterDigitWidth: CGFloat = 8

    @State private var isWrapped: Bool
    @State private var copyFeedback: ZDRTransientFeedbackState

    public init(
        language: String?,
        code: String,
        initialWrapped: Bool,
        onCopy: ((String) -> Void)? = nil
    ) {
        self.init(
            language: language,
            code: code,
            initialWrapped: initialWrapped,
            copyFeedback: ZDRTransientFeedbackState(),
            onCopy: onCopy
        )
    }

    internal init(
        language: String?,
        code: String,
        initialWrapped: Bool,
        copyFeedback: ZDRTransientFeedbackState,
        onCopy: ((String) -> Void)? = nil
    ) {
        self.language = language
        self.code = code
        self.onCopy = onCopy
        self._isWrapped = State(initialValue: initialWrapped)
        self._copyFeedback = State(initialValue: copyFeedback)
    }

    private var meta: CodeLanguageMetadata {
        CodeLanguageMetadata.resolve(language)
    }

    public var body: some View {
        let lines = ZDRMarkdownCache.shared.highlightedLines(code, language: language)
        let digitCount = max(2, String(lines.count).count)
        let gutterWidth = CGFloat(digitCount) * gutterDigitWidth + 10

        NavigationStack {
            Group {
                if isWrapped {
                    ScrollView(.vertical, showsIndicators: true) {
                        linesView(lines: lines, gutterWidth: gutterWidth, wrap: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(ZDRSpacing.md)
                    }
                } else {
                    ScrollView([.horizontal, .vertical], showsIndicators: true) {
                        linesView(lines: lines, gutterWidth: gutterWidth, wrap: false)
                            .padding(ZDRSpacing.md)
                    }
                    .scrollEdgeEffectStyle(.soft, for: .horizontal)
                }
            }
            .background(ZDRColor.codeWell)
            .navigationTitle("\(meta.displayName) · \(lines.count == 1 ? "1 line" : "\(lines.count) lines")")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button(action: performToggleWrap) {
                        Image(systemName: "arrow.turn.down.left")
                            .foregroundStyle(isWrapped ? ZDRColor.inkPrimary : ZDRColor.inkSecondary)
                    }
                    .accessibilityLabel(Text(isWrapped ? "Disable line wrap" : "Wrap long lines"))

                    Button(action: performCopyCode) {
                        Image(systemName: copyFeedback.isActive ? "checkmark" : "doc.on.doc")
                            .contentTransition(.symbolEffect(.replace))
                            .foregroundStyle(copyFeedback.isActive ? ZDRColor.positive : ZDRColor.inkPrimary)
                    }
                    .accessibilityLabel(Text(copyFeedback.isActive ? "Copied code" : "Copy code"))
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: performDismiss) {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(Text("Close"))
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .sensoryFeedback(trigger: copyFeedback.isActive) {
            (hapticsEnabled && copyFeedback.isActive) ? .selection : nil
        }
        .onDisappear {
            copyFeedback.cancel()
        }
    }

    private func linesView(lines: [AttributedString], gutterWidth: CGFloat, wrap: Bool) -> some View {
        LazyVStack(alignment: .leading, spacing: 4) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                HStack(alignment: .firstTextBaseline, spacing: ZDRSpacing.sm) {
                    Text("\(index + 1)")
                        .font(ZDRTypography.micro.monospacedDigit())
                        .foregroundStyle(ZDRColor.inkTertiary.opacity(0.65))
                        .frame(width: gutterWidth, alignment: .trailing)
                        .accessibilityHidden(true)

                    if wrap {
                        let indentConfig = CodeBlockWell.wrappedIndentConfig(
                            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize,
                            gutterDigitWidth: gutterDigitWidth
                        )
                        let wrapped = CodeBlockWell.extractWrappedIndentation(line, maxColumns: indentConfig.maxColumns)
                        Text(wrapped.trimmed)
                            .font(ZDRTypography.codeBlock)
                            .lineSpacing(3)
                            .allowsTightening(false)
                            .typesettingLanguage(.explicit(Locale.Language(identifier: "zxx")))
                            .multilineTextAlignment(.leading)
                            .padding(.leading, CGFloat(wrapped.indentColumns) * indentConfig.columnWidth)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    } else {
                        let displayLine = line.characters.isEmpty ? AttributedString(" ") : line
                        Text(displayLine)
                            .font(ZDRTypography.codeBlock)
                            .lineSpacing(3)
                            .allowsTightening(false)
                            .fixedSize(horizontal: true, vertical: true)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    internal func performToggleWrap() {
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            isWrapped.toggle()
        }
    }

    internal func performCopyCode() {
        copyFeedback.trigger { onCopy?(code) }
    }

    internal func performDismiss() {
        dismiss()
    }
}

// MARK: - Language Formatting & Symbols

public struct CodeLanguageMetadata: Equatable, Sendable {
    public let displayName: String
    public let symbolName: String

    public init(displayName: String, symbolName: String) {
        self.displayName = displayName
        self.symbolName = symbolName
    }

    public static func resolve(_ raw: String?) -> CodeLanguageMetadata {
        let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch key {
        case "swift":
            return CodeLanguageMetadata(displayName: "Swift", symbolName: "swift")
        case "rs", "rust":
            return CodeLanguageMetadata(displayName: "Rust", symbolName: "chevron.left.forwardslash.chevron.right")
        case "py", "python":
            return CodeLanguageMetadata(displayName: "Python", symbolName: "chevron.left.forwardslash.chevron.right")
        case "ts", "typescript", "tsx":
            return CodeLanguageMetadata(displayName: "TypeScript", symbolName: "chevron.left.forwardslash.chevron.right")
        case "js", "javascript", "jsx":
            return CodeLanguageMetadata(displayName: "JavaScript", symbolName: "chevron.left.forwardslash.chevron.right")
        case "json", "jsonc":
            return CodeLanguageMetadata(displayName: "JSON", symbolName: "curlybraces")
        case "yaml", "yml":
            return CodeLanguageMetadata(displayName: "YAML", symbolName: "curlybraces")
        case "toml":
            return CodeLanguageMetadata(displayName: "TOML", symbolName: "curlybraces")
        case "xml", "plist":
            return CodeLanguageMetadata(displayName: "XML", symbolName: "curlybraces")
        case "sh", "shell":
            return CodeLanguageMetadata(displayName: "Shell", symbolName: "terminal")
        case "bash":
            return CodeLanguageMetadata(displayName: "Bash", symbolName: "terminal")
        case "zsh":
            return CodeLanguageMetadata(displayName: "Zsh", symbolName: "terminal")
        case "go", "golang":
            return CodeLanguageMetadata(displayName: "Go", symbolName: "chevron.left.forwardslash.chevron.right")
        case "c", "h":
            return CodeLanguageMetadata(displayName: "C", symbolName: "chevron.left.forwardslash.chevron.right")
        case "cpp", "c++", "cc", "cxx", "hpp":
            return CodeLanguageMetadata(displayName: "C++", symbolName: "chevron.left.forwardslash.chevron.right")
        case "objc", "objective-c":
            return CodeLanguageMetadata(displayName: "Objective-C", symbolName: "chevron.left.forwardslash.chevron.right")
        case "kt", "kotlin":
            return CodeLanguageMetadata(displayName: "Kotlin", symbolName: "chevron.left.forwardslash.chevron.right")
        case "java":
            return CodeLanguageMetadata(displayName: "Java", symbolName: "chevron.left.forwardslash.chevron.right")
        case "rb", "ruby":
            return CodeLanguageMetadata(displayName: "Ruby", symbolName: "chevron.left.forwardslash.chevron.right")
        case "sql":
            return CodeLanguageMetadata(displayName: "SQL", symbolName: "cylinder")
        case "html", "htm":
            return CodeLanguageMetadata(displayName: "HTML", symbolName: "chevron.left.forwardslash.chevron.right")
        case "css", "scss":
            return CodeLanguageMetadata(displayName: "CSS", symbolName: "chevron.left.forwardslash.chevron.right")
        case "md", "markdown":
            return CodeLanguageMetadata(displayName: "Markdown", symbolName: "doc.plaintext")
        case "diff", "patch":
            return CodeLanguageMetadata(displayName: "Diff", symbolName: "doc.plaintext")
        case "dockerfile":
            return CodeLanguageMetadata(displayName: "Dockerfile", symbolName: "terminal")
        case "makefile":
            return CodeLanguageMetadata(displayName: "Makefile", symbolName: "terminal")
        case "txt", "text", "plaintext":
            return CodeLanguageMetadata(displayName: "Plain Text", symbolName: "doc.plaintext")
        case "":
            return CodeLanguageMetadata(displayName: "Code", symbolName: "doc.plaintext")
        default:
            let titled = key.prefix(1).uppercased() + key.dropFirst()
            return CodeLanguageMetadata(displayName: titled, symbolName: "chevron.left.forwardslash.chevron.right")
        }
    }
}

// MARK: - Calm Monochrome-First Syntax Highlighter (12 Language Families)

/// Lightweight, deterministic syntax highlighter covering Swift, Rust, Python,
/// TypeScript/JavaScript, Go, Bash/Shell, JSON, SQL, YAML, C/C++, and HTML/CSS.
public enum CodeSyntaxHighlighter: Sendable {
    public static let maxHighlightBytes = 24_576

    private static let hashCommentLanguages: Set<String> = [
        "py", "python", "sh", "bash", "zsh", "shell", "yaml", "yml", "toml", "rb", "ruby", "dockerfile", "makefile"
    ]
    private static let shellLanguages: Set<String> = ["sh", "bash", "zsh", "shell"]
    private static let rustLanguages: Set<String> = ["rs", "rust"]
    private static let sqlLanguages: Set<String> = ["sql"]
    private static let yamlLanguages: Set<String> = ["yaml", "yml"]
    private static let jsonLanguages: Set<String> = ["json", "jsonc"]
    private static let cFamilyLanguages: Set<String> = ["c", "h", "cpp", "c++", "cc", "cxx", "hpp", "objc", "objective-c"]
    private static let markupLanguages: Set<String> = ["html", "htm", "xml", "plist"]
    private static let cssLanguages: Set<String> = ["css", "scss"]

    private static let knownAcronymTypes: Set<String> = [
        "URL", "UUID", "ID", "UI", "OS", "IO", "HTTP", "JSON", "UTF8", "SQL", "CG", "NS", "CI", "CV", "HTML", "CSS"
    ]

    private static let keywords: Set<String> = [
        // Swift, Rust, Python, TypeScript/JS, Go, C/C++, Shell, YAML
        "actor", "and", "any", "as", "assert", "async", "auto", "await",
        "bool", "break", "case", "catch", "chan", "char", "class", "const", "constexpr",
        "continue", "crate", "default", "def", "defer", "deinit", "del", "delete", "do",
        "done", "double", "dyn", "echo", "elif", "else", "enum", "esac", "except",
        "exit", "explicit", "export", "extends", "extern", "fallthrough", "false", "False",
        "fi", "final", "finally", "float", "fn", "for", "friend", "from", "func", "function",
        "global", "go", "guard", "if", "impl", "implements", "import", "in", "init",
        "inline", "inout", "int", "interface", "internal", "is", "keyof", "lambda", "let",
        "local", "long", "loop", "map", "match", "mod", "move", "mut", "mutable",
        "namespace", "new", "nil", "no", "noexcept", "none", "None", "nonisolated",
        "nonlocal", "not", "null", "nullptr", "open", "operator", "or", "override",
        "package", "pass", "private", "protected", "protocol", "pub", "public", "raise",
        "range", "readonly", "ref", "repeat", "return", "select", "self", "Self", "set",
        "shift", "short", "signed", "sizeof", "some", "static", "struct", "super", "switch",
        "template", "then", "throw", "throws", "trait", "trap", "true", "True", "try",
        "type", "typealias", "typedef", "typename", "typeof", "undefined", "union",
        "unsafe", "unset", "unsigned", "use", "using", "var", "virtual", "void",
        "volatile", "where", "while", "with", "yes", "yield"
    ]

    private static let sqlKeywordsUpper: Set<String> = [
        "SELECT", "FROM", "WHERE", "JOIN", "LEFT", "RIGHT", "INNER", "OUTER", "FULL",
        "ON", "AS", "GROUP", "ORDER", "BY", "HAVING", "LIMIT", "OFFSET", "INSERT",
        "INTO", "VALUES", "UPDATE", "SET", "DELETE", "CREATE", "ALTER", "DROP",
        "TABLE", "INDEX", "VIEW", "AND", "OR", "NOT", "IN", "IS", "NULL", "DISTINCT",
        "COUNT", "SUM", "AVG", "CASE", "WHEN", "THEN", "ELSE", "END", "PRIMARY",
        "KEY", "FOREIGN", "REFERENCES", "UNION", "ALL", "ASC", "DESC", "WITH"
    ]

    private struct HighlightedTextBuilder {
        let source: String
        var cursor: String.Index
        var result: AttributedString
        let defaultAttributes: AttributeContainer

        init(source: String) {
            self.source = source
            self.cursor = source.startIndex
            self.result = AttributedString()
            var attrs = AttributeContainer()
            attrs.foregroundColor = ZDRColor.inkPrimary
            self.defaultAttributes = attrs
        }

        mutating func emit(_ color: Color, start: String.Index, end: String.Index) {
            guard start >= cursor, start < end else { return }
            if start > cursor {
                result.append(AttributedString(source[cursor..<start], attributes: defaultAttributes))
            }
            var attrs = AttributeContainer()
            attrs.foregroundColor = color
            result.append(AttributedString(source[start..<end], attributes: attrs))
            cursor = end
        }

        mutating func finish() -> AttributedString {
            if cursor < source.endIndex {
                result.append(AttributedString(source[cursor..<source.endIndex], attributes: defaultAttributes))
                cursor = source.endIndex
            }
            return result
        }
    }

    /// Splits raw source into plain `ZDRColor.inkPrimary` attributed lines without running
    /// the syntax lexer (used while an open code fence is actively streaming).
    public static func plainLines(code: String) -> [AttributedString] {
        var attrs = AttributeContainer()
        attrs.foregroundColor = ZDRColor.inkPrimary
        var lines: [AttributedString] = []
        let utf8 = code.utf8
        var lineStart = utf8.startIndex
        var cursor = utf8.startIndex
        while cursor < utf8.endIndex {
            if utf8[cursor] == 0x0A {
                lines.append(AttributedString(code[lineStart..<cursor], attributes: attrs))
                lineStart = utf8.index(after: cursor)
            }
            cursor = utf8.index(after: cursor)
        }
        lines.append(AttributedString(code[lineStart..<utf8.endIndex], attributes: attrs))
        return lines
    }

    public static func highlightLines(code: String, language: String?) -> [AttributedString] {
        splitLines(highlight(code: code, language: language))
    }

    public static func splitLines(_ full: AttributedString) -> [AttributedString] {
        var lines: [AttributedString] = []
        var lineStart = full.startIndex
        let chars = full.characters

        var cursor = chars.startIndex
        while cursor < chars.endIndex {
            if chars[cursor] == "\n" {
                lines.append(AttributedString(full[lineStart..<cursor]))
                lineStart = chars.index(after: cursor)
            }
            cursor = chars.index(after: cursor)
        }
        lines.append(AttributedString(full[lineStart..<chars.endIndex]))
        return lines
    }

    public static func highlight(code: String, language: String?) -> AttributedString {
        guard !code.isEmpty, code.utf8.count <= maxHighlightBytes else {
            var plain = AttributedString(code)
            plain.foregroundColor = ZDRColor.inkPrimary
            return plain
        }

        let normalizedLang = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if markupLanguages.contains(normalizedLang) {
            return highlightMarkup(code: code)
        }
        if cssLanguages.contains(normalizedLang) {
            return highlightCSS(code: code)
        }

        let allowHashComment = hashCommentLanguages.contains(normalizedLang)
        let allowSQL = sqlLanguages.contains(normalizedLang)
        let isShell = shellLanguages.contains(normalizedLang)
        let isRust = rustLanguages.contains(normalizedLang)
        let isYAML = yamlLanguages.contains(normalizedLang)
        let isJSON = jsonLanguages.contains(normalizedLang)
        let isCFamily = cFamilyLanguages.contains(normalizedLang)
        let allowSlashComment = !allowHashComment && !allowSQL

        var builder = HighlightedTextBuilder(source: code)
        let end = code.endIndex
        var index = code.startIndex

        while index < end {
            let ch = code[index]
            let nextIdx = code.index(after: index)

            // Line comments: // ...
            if allowSlashComment && ch == "/" && nextIdx < end && code[nextIdx] == "/" {
                let start = index
                index = code.index(after: nextIdx)
                while index < end && code[index] != "\n" {
                    index = code.index(after: index)
                }
                builder.emit(ZDRColor.codeComment, start: start, end: index)
                continue
            }

            // Block comments: /* ... */
            if (allowSlashComment || allowSQL) && ch == "/" && nextIdx < end && code[nextIdx] == "*" {
                let start = index
                index = code.index(after: nextIdx)
                while index < end {
                    let after = code.index(after: index)
                    if code[index] == "*" && after < end && code[after] == "/" {
                        index = code.index(after: after)
                        break
                    }
                    index = after
                }
                builder.emit(ZDRColor.codeComment, start: start, end: index)
                continue
            }

            // SQL comments: -- ...
            if allowSQL && ch == "-" && nextIdx < end && code[nextIdx] == "-" {
                let start = index
                index = code.index(after: nextIdx)
                while index < end && code[index] != "\n" {
                    index = code.index(after: index)
                }
                builder.emit(ZDRColor.codeComment, start: start, end: index)
                continue
            }

            // C/C++ preprocessor directives: #include, #define, #ifdef, #pragma
            if isCFamily && ch == "#" && (index == code.startIndex || code[code.index(before: index)] == "\n" || isLineStartWhitespace(in: code, before: index)) {
                let start = index
                index = nextIdx
                while index < end && code[index] == " " {
                    index = code.index(after: index)
                }
                while index < end && isIdentifierPart(code[index]) {
                    index = code.index(after: index)
                }
                builder.emit(ZDRColor.codeAttribute, start: start, end: index)
                continue
            }

            // Rust attributes: #[...] or #![...]
            if !allowHashComment && ch == "#" && nextIdx < end {
                let second = code[nextIdx]
                let afterSecond = code.index(after: nextIdx)
                let isRustAttr = second == "[" || (second == "!" && afterSecond < end && code[afterSecond] == "[")
                if isRustAttr {
                    let start = index
                    index = second == "[" ? afterSecond : code.index(after: afterSecond)
                    var depth = 1
                    while index < end && depth > 0 {
                        if code[index] == "[" { depth += 1 }
                        else if code[index] == "]" { depth -= 1 }
                        else if code[index] == "\n" { break }
                        index = code.index(after: index)
                    }
                    builder.emit(ZDRColor.codeAttribute, start: start, end: index)
                    continue
                }
            }

            // Hash comments: # ... (Python, Shell, YAML, TOML, Ruby)
            if allowHashComment && ch == "#" {
                let start = index
                index = nextIdx
                while index < end && code[index] != "\n" {
                    index = code.index(after: index)
                }
                builder.emit(ZDRColor.codeComment, start: start, end: index)
                continue
            }

            // Shell variables: $VAR or ${VAR}
            if isShell && ch == "$" && nextIdx < end {
                let start = index
                if code[nextIdx] == "{" {
                    index = code.index(after: nextIdx)
                    while index < end && code[index] != "}" && code[index] != "\n" {
                        index = code.index(after: index)
                    }
                    if index < end && code[index] == "}" {
                        index = code.index(after: index)
                    }
                    builder.emit(ZDRColor.codeAttribute, start: start, end: index)
                    continue
                } else if isIdentifierStart(code[nextIdx]) {
                    index = nextIdx
                    while index < end && isIdentifierPart(code[index]) {
                        index = code.index(after: index)
                    }
                    builder.emit(ZDRColor.codeAttribute, start: start, end: index)
                    continue
                }
            }

            // Attributes / Decorators: @MainActor, @Observable, @dataclass
            if ch == "@" && nextIdx < end && isIdentifierStart(code[nextIdx]) {
                let start = index
                index = nextIdx
                while index < end && isIdentifierPart(code[index]) {
                    index = code.index(after: index)
                }
                builder.emit(ZDRColor.codeAttribute, start: start, end: index)
                continue
            }

            // Rust lifetimes: 'a, 'static (do not confuse with single-quoted char literals)
            if isRust && ch == "'" && nextIdx < end && isIdentifierStart(code[nextIdx]) {
                var probe = nextIdx
                while probe < end && isIdentifierPart(code[probe]) {
                    probe = code.index(after: probe)
                }
                if probe == end || code[probe] != "'" {
                    builder.emit(ZDRColor.codeAttribute, start: index, end: probe)
                    index = probe
                    continue
                }
            }

            // Triple-quoted strings: """...""" or '''...'''
            if (ch == "\"" || ch == "'") && nextIdx < end && code[nextIdx] == ch {
                let third = code.index(after: nextIdx)
                if third < end && code[third] == ch {
                    let quote = ch
                    let start = index
                    index = code.index(after: third)
                    while index < end {
                        if code[index] == quote {
                            let b = code.index(after: index)
                            if b < end && code[b] == quote {
                                let c = code.index(after: b)
                                if c < end && code[c] == quote {
                                    index = code.index(after: c)
                                    break
                                }
                            }
                        }
                        index = code.index(after: index)
                    }
                    builder.emit(ZDRColor.codeString, start: start, end: index)
                    continue
                }
            }

            // Strings: "...", '...', `...`
            if ch == "\"" || ch == "'" || ch == "`" {
                let quote = ch
                let start = index
                index = nextIdx
                while index < end {
                    let current = code[index]
                    let after = code.index(after: index)
                    if current == "\\" && after < end {
                        index = code.index(after: after)
                        continue
                    }
                    if current == quote {
                        index = after
                        break
                    }
                    if current == "\n" && quote != "`" {
                        break
                    }
                    index = after
                }
                if isJSON && quote == "\"" && isFollowedByColon(in: code, from: index) {
                    builder.emit(ZDRColor.codeAttribute, start: start, end: index)
                } else {
                    builder.emit(ZDRColor.codeString, start: start, end: index)
                }
                continue
            }

            // Numeric literals (integers, decimals, hex, binary, octal)
            if ch.isNumber && (index == code.startIndex || !isIdentifierPart(code[code.index(before: index)])) {
                let start = index
                index = nextIdx
                if ch == "0" && index < end && (code[index] == "x" || code[index] == "X") {
                    index = code.index(after: index)
                    while index < end && (code[index].isHexDigit || code[index] == "_") {
                        index = code.index(after: index)
                    }
                } else if ch == "0" && index < end && (code[index] == "b" || code[index] == "B" || code[index] == "o" || code[index] == "O") {
                    index = code.index(after: index)
                    while index < end && (code[index].isNumber || code[index] == "_") {
                        index = code.index(after: index)
                    }
                } else {
                    while index < end && (code[index].isNumber || code[index] == "." || code[index] == "_") {
                        index = code.index(after: index)
                    }
                }
                builder.emit(ZDRColor.codeNumber, start: start, end: index)
                continue
            }

            // Identifiers, YAML keys, Keywords, Types, and Function Calls
            if isIdentifierStart(ch) {
                let start = index
                index = nextIdx
                while index < end && (isIdentifierPart(code[index]) || (isYAML && code[index] == "-")) {
                    index = code.index(after: index)
                }
                let word = String(code[start..<index])
                if isYAML && index < end && code[index] == ":" {
                    builder.emit(ZDRColor.codeAttribute, start: start, end: index)
                } else if allowSQL && sqlKeywordsUpper.contains(word.uppercased()) {
                    builder.emit(ZDRColor.codeKeyword, start: start, end: index)
                } else if keywords.contains(word) {
                    builder.emit(ZDRColor.codeKeyword, start: start, end: index)
                } else if isRust && index < end && code[index] == "!" {
                    let afterBang = code.index(after: index)
                    builder.emit(ZDRColor.codeFunction, start: start, end: afterBang)
                    index = afterBang
                } else if isTypeIdentifier(word) {
                    builder.emit(ZDRColor.codeType, start: start, end: index)
                } else if index < end && code[index] == "(" {
                    builder.emit(ZDRColor.codeFunction, start: start, end: index)
                }
                continue
            }

            index = nextIdx
        }

        return builder.finish()
    }

    private static func highlightMarkup(code: String) -> AttributedString {
        var builder = HighlightedTextBuilder(source: code)
        let end = code.endIndex
        var index = code.startIndex

        while index < end {
            if code[index] == "<" {
                let afterLt = code.index(after: index)
                // HTML comment <!-- ... -->
                if code[index...].hasPrefix("<!--") {
                    let start = index
                    if let closeRange = code[afterLt...].range(of: "-->") {
                        index = closeRange.upperBound
                    } else {
                        index = end
                    }
                    builder.emit(ZDRColor.codeComment, start: start, end: index)
                    continue
                }

                // Tag name
                var cursor = afterLt
                if cursor < end && (code[cursor] == "/" || code[cursor] == "!" || code[cursor] == "?") {
                    cursor = code.index(after: cursor)
                }
                let nameStart = cursor
                while cursor < end && (code[cursor].isLetter || code[cursor].isNumber || code[cursor] == "-" || code[cursor] == ":") {
                    cursor = code.index(after: cursor)
                }
                builder.emit(ZDRColor.codeKeyword, start: nameStart, end: cursor)

                // Attributes inside tag
                while cursor < end && code[cursor] != ">" {
                    let ch = code[cursor]
                    if ch == "\"" || ch == "'" {
                        let quote = ch
                        let strStart = cursor
                        cursor = code.index(after: cursor)
                        while cursor < end && code[cursor] != quote {
                            cursor = code.index(after: cursor)
                        }
                        if cursor < end { cursor = code.index(after: cursor) }
                        builder.emit(ZDRColor.codeString, start: strStart, end: cursor)
                    } else if isIdentifierStart(ch) {
                        let attrStart = cursor
                        while cursor < end && (isIdentifierPart(code[cursor]) || code[cursor] == "-" || code[cursor] == ":") {
                            cursor = code.index(after: cursor)
                        }
                        builder.emit(ZDRColor.codeAttribute, start: attrStart, end: cursor)
                    } else {
                        cursor = code.index(after: cursor)
                    }
                }
                index = cursor < end ? code.index(after: cursor) : end
                continue
            }
            index = code.index(after: index)
        }
        return builder.finish()
    }

    private static func highlightCSS(code: String) -> AttributedString {
        var builder = HighlightedTextBuilder(source: code)
        let end = code.endIndex
        var index = code.startIndex

        while index < end {
            let ch = code[index]
            let nextIdx = code.index(after: index)

            if ch == "/" && nextIdx < end && code[nextIdx] == "*" {
                let start = index
                index = code.index(after: nextIdx)
                while index < end {
                    let after = code.index(after: index)
                    if code[index] == "*" && after < end && code[after] == "/" {
                        index = code.index(after: after)
                        break
                    }
                    index = after
                }
                builder.emit(ZDRColor.codeComment, start: start, end: index)
                continue
            }

            if ch == "@" && nextIdx < end && isIdentifierStart(code[nextIdx]) {
                let start = index
                index = nextIdx
                while index < end && (isIdentifierPart(code[index]) || code[index] == "-") {
                    index = code.index(after: index)
                }
                builder.emit(ZDRColor.codeAttribute, start: start, end: index)
                continue
            }

            if ch == "\"" || ch == "'" {
                let quote = ch
                let start = index
                index = nextIdx
                while index < end && code[index] != quote && code[index] != "\n" {
                    index = code.index(after: index)
                }
                if index < end && code[index] == quote { index = code.index(after: index) }
                builder.emit(ZDRColor.codeString, start: start, end: index)
                continue
            }

            if ch == "#" && nextIdx < end && code[nextIdx].isHexDigit {
                let start = index
                index = nextIdx
                while index < end && code[index].isHexDigit {
                    index = code.index(after: index)
                }
                builder.emit(ZDRColor.codeNumber, start: start, end: index)
                continue
            }

            if ch.isNumber {
                let start = index
                index = nextIdx
                while index < end && (code[index].isNumber || code[index] == "." || code[index].isLetter || code[index] == "%") {
                    index = code.index(after: index)
                }
                builder.emit(ZDRColor.codeNumber, start: start, end: index)
                continue
            }

            if isIdentifierStart(ch) || ch == "-" {
                let start = index
                index = nextIdx
                while index < end && (isIdentifierPart(code[index]) || code[index] == "-") {
                    index = code.index(after: index)
                }
                if isFollowedByColon(in: code, from: index) {
                    builder.emit(ZDRColor.codeType, start: start, end: index)
                } else if index < end && code[index] == "(" {
                    builder.emit(ZDRColor.codeFunction, start: start, end: index)
                }
                continue
            }

            index = nextIdx
        }
        return builder.finish()
    }

    private static func isFollowedByColon(in code: String, from start: String.Index) -> Bool {
        var cursor = start
        while cursor < code.endIndex && code[cursor] == " " {
            cursor = code.index(after: cursor)
        }
        return cursor < code.endIndex && code[cursor] == ":"
    }

    private static func isLineStartWhitespace(in code: String, before index: String.Index) -> Bool {
        var cursor = index
        while cursor > code.startIndex {
            cursor = code.index(before: cursor)
            let ch = code[cursor]
            if ch == "\n" { return true }
            if ch != " " && ch != "\t" { return false }
        }
        return true
    }

    private static func isIdentifierStart(_ ch: Character) -> Bool {
        ch == "_" || ch.isLetter
    }

    private static func isIdentifierPart(_ ch: Character) -> Bool {
        ch == "_" || ch.isLetter || ch.isNumber
    }

    private static func isTypeIdentifier(_ word: String) -> Bool {
        guard let first = word.first, first.isUppercase else { return false }
        if knownAcronymTypes.contains(word) { return true }
        return word.count >= 2 && word.contains(where: \.isLowercase)
    }
}

// MARK: - Lightweight Streaming-Safe Markdown Block Parser

public struct MarkdownListItem: Equatable, Sendable {
    public let depth: Int
    public let ordinal: Int
    public let text: String

    public init(depth: Int = 0, ordinal: Int = 1, text: String) {
        self.depth = depth
        self.ordinal = ordinal
        self.text = text
    }
}

public struct MarkdownChecklistItem: Equatable, Sendable {
    public let depth: Int
    public let isChecked: Bool
    public let text: String

    public init(depth: Int = 0, isChecked: Bool, text: String) {
        self.depth = depth
        self.isChecked = isChecked
        self.text = text
    }
}

public enum MarkdownColumnAlignment: Equatable, Sendable {
    case leading
    case center
    case trailing

    var textAlignment: TextAlignment {
        switch self {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    var frameAlignment: Alignment {
        switch self {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
}

public struct MarkdownTable: Equatable, Sendable {
    public let headers: [String]
    public let alignments: [MarkdownColumnAlignment]
    public let rows: [[String]]

    public init(headers: [String], alignments: [MarkdownColumnAlignment], rows: [[String]]) {
        self.headers = headers
        self.alignments = alignments
        self.rows = rows
    }

    public func alignment(at index: Int) -> MarkdownColumnAlignment {
        guard index >= 0, index < alignments.count else { return .leading }
        return alignments[index]
    }
}

public struct MarkdownBlock: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case heading(level: Int, text: String)
        case paragraph(String)
        case unorderedList([MarkdownListItem])
        case orderedList([MarkdownListItem])
        case checklist([MarkdownChecklistItem])
        case blockquote(String)
        case mathBlock(String)
        case table(MarkdownTable)
        case codeBlock(language: String?, code: String)
        case horizontalRule
    }

    public let id: Int
    public let kind: Kind

    public init(id: Int, kind: Kind) {
        self.id = id
        self.kind = kind
    }
}

public struct StreamingMarkdownSplit: Equatable, Sendable {
    public let settledPrefix: String
    public let activeTail: String
    public let hasOpenCodeFence: Bool

    public init(settledPrefix: String, activeTail: String, hasOpenCodeFence: Bool) {
        self.settledPrefix = settledPrefix
        self.activeTail = activeTail
        self.hasOpenCodeFence = hasOpenCodeFence
    }
}

public enum EditorialMarkdownParser: Sendable {
    /// Maximum UTF-8 byte length eligible for full Markdown structural parsing before
    /// switching to the linear O(n) bounded paragraph fallback so huge inputs never stall UI.
    public static let maxParsedBytes: Int = 100_000
    public static let maxFallbackChunkBytes: Int = 4_096
    public static let maxFallbackBlocks: Int = 256
    public static let maxTableColumns: Int = 32

    /// Splits a streaming Markdown document at the last settled blank-line block boundary
    /// outside any open fenced code block or multi-line display math block.
    ///
    /// Also reports whether the trailing block currently has an unclosed code fence so
    /// the renderer can defer expensive syntax highlighting until the fence closes.
    public static func splitForStreaming(_ source: String) -> StreamingMarkdownSplit {
        splitForStreaming(source[...])
    }

    /// Zero-copy `Substring` overload scanning only the unscanned active suffix during
    /// incremental streaming. Only settles blank-line boundaries terminated by a complete
    /// line break so trailing whitespace or split CRLF chunks never settle prematurely.
    public static func splitForStreaming(_ source: Substring) -> StreamingMarkdownSplit {
        guard !source.isEmpty else {
            return StreamingMarkdownSplit(settledPrefix: "", activeTail: "", hasOpenCodeFence: false)
        }

        let utf8 = source.utf8
        var cursor = utf8.startIndex
        let end = utf8.endIndex
        var openFence: (char: Character, length: Int)?
        var openMathDelimiter: String?
        var lastSettledEnd = utf8.startIndex

        while cursor < end {
            let lineStart = cursor
            while cursor < end && utf8[cursor] != 0x0A && utf8[cursor] != 0x0D {
                cursor = utf8.index(after: cursor)
            }
            let lineEnd = cursor
            var nextLineStart = cursor
            var hasCompleteLineBreak = false
            if nextLineStart < end {
                let firstBreak = utf8[nextLineStart]
                nextLineStart = utf8.index(after: nextLineStart)
                if firstBreak == 0x0D, nextLineStart < end, utf8[nextLineStart] == 0x0A {
                    nextLineStart = utf8.index(after: nextLineStart)
                    hasCompleteLineBreak = true
                } else {
                    hasCompleteLineBreak = !(firstBreak == 0x0D && nextLineStart == end)
                }
            }
            cursor = nextLineStart

            let trimmed = source[lineStart..<lineEnd].trimmingCharacters(in: .whitespaces)

            if let fence = openFence {
                if isFenceClosing(trimmed, char: fence.char, minLength: fence.length) {
                    openFence = nil
                }
                continue
            }

            if let mathClose = openMathDelimiter {
                if trimmed == mathClose || trimmed.contains(mathClose) {
                    openMathDelimiter = nil
                }
                continue
            }

            if trimmed.isEmpty {
                if hasCompleteLineBreak {
                    lastSettledEnd = nextLineStart
                }
                continue
            }

            if let fence = parseFenceOpening(trimmed) {
                openFence = (fence.char, fence.length)
                continue
            }

            if trimmed.hasPrefix("$$") {
                let afterOpen = trimmed.dropFirst(2)
                if afterOpen.isEmpty || !afterOpen.contains("$$") {
                    openMathDelimiter = "$$"
                }
                continue
            }

            if trimmed.hasPrefix("\\[") {
                let afterOpen = trimmed.dropFirst(2)
                if afterOpen.isEmpty || !afterOpen.contains("\\]") {
                    openMathDelimiter = "\\]"
                }
                continue
            }
        }

        let settledPrefix = lastSettledEnd > utf8.startIndex ? String(source[utf8.startIndex..<lastSettledEnd]) : ""
        let activeTail = lastSettledEnd < end ? String(source[lastSettledEnd..<end]) : ""
        return StreamingMarkdownSplit(
            settledPrefix: settledPrefix,
            activeTail: activeTail,
            hasOpenCodeFence: openFence != nil
        )
    }

    public static func parse(_ source: String) -> [MarkdownBlock] {
        guard !source.isEmpty else { return [] }
        if source.utf8.count > maxParsedBytes {
            return parseBoundedFallback(source)
        }

        let normalized = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var blocks: [MarkdownBlock] = []
        var index = 0
        var nextID = 0

        func append(_ kind: MarkdownBlock.Kind) {
            blocks.append(MarkdownBlock(id: nextID, kind: kind))
            nextID += 1
        }

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                index += 1
                continue
            }

            // Fenced code block (supports ``` / ~~~ of any length >= 3; gracefully closes on EOF while streaming)
            if let fence = parseFenceOpening(trimmed) {
                index += 1
                var codeLines: [String] = []
                while index < lines.count {
                    let current = lines[index]
                    if isFenceClosing(current.trimmingCharacters(in: .whitespaces), char: fence.char, minLength: fence.length) {
                        index += 1
                        break
                    }
                    codeLines.append(current)
                    index += 1
                }
                append(.codeBlock(language: fence.language, code: codeLines.joined(separator: "\n")))
                continue
            }

            // Display math block: $$ ... $$ or \[ ... \]
            if let (tex, nextIndex) = parseDisplayMathBlock(lines: lines, startingAt: index) {
                if !tex.isEmpty {
                    append(.mathBlock(tex))
                }
                index = nextIndex
                continue
            }

            // Heading (# .. ######)
            if let (level, text) = parseHeading(trimmed) {
                append(.heading(level: level, text: text))
                index += 1
                continue
            }

            // Horizontal rule (---, ***, ___)
            if isHorizontalRule(trimmed) {
                append(.horizontalRule)
                index += 1
                continue
            }

            // Markdown pipe table (header + separator + rows)
            if index + 1 < lines.count,
               let (headers, alignments) = parseTableHeaderAndSeparator(
                   headerLine: trimmed,
                   separatorLine: lines[index + 1].trimmingCharacters(in: .whitespaces)
               )
            {
                index += 2
                var rows: [[String]] = []
                while index < lines.count {
                    let rowTrimmed = lines[index].trimmingCharacters(in: .whitespaces)
                    guard !rowTrimmed.isEmpty, rowTrimmed.contains("|") else { break }
                    let rawCells = splitPipeRow(rowTrimmed)
                    guard !rawCells.isEmpty else { break }
                    var normalizedRow = Array(rawCells.prefix(headers.count))
                    if normalizedRow.count < headers.count {
                        normalizedRow.append(contentsOf: repeatElement("", count: headers.count - normalizedRow.count))
                    }
                    rows.append(normalizedRow)
                    index += 1
                }
                append(.table(MarkdownTable(headers: headers, alignments: alignments, rows: rows)))
                continue
            }

            // Blockquote
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while index < lines.count {
                    let q = lines[index].trimmingCharacters(in: .whitespaces)
                    guard q.hasPrefix(">") else { break }
                    let stripped = q.dropFirst().trimmingCharacters(in: .whitespaces)
                    quoteLines.append(stripped)
                    index += 1
                }
                let quoteText = quoteLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !quoteText.isEmpty {
                    append(.blockquote(quoteText))
                }
                continue
            }

            // Checklist (- [x] / - [ ]) with nested indentation
            if parseChecklistItem(line) != nil {
                var items: [MarkdownChecklistItem] = []
                while index < lines.count {
                    guard let item = parseChecklistItem(lines[index]) else { break }
                    items.append(item)
                    index += 1
                }
                append(.checklist(items))
                continue
            }

            // Unordered list with nested indentation
            if parseUnorderedListItem(line) != nil {
                var items: [MarkdownListItem] = []
                while index < lines.count {
                    let current = lines[index]
                    if parseChecklistItem(current) != nil { break }
                    guard let item = parseUnorderedListItem(current) else { break }
                    items.append(item)
                    index += 1
                }
                append(.unorderedList(items))
                continue
            }

            // Ordered list with nested indentation & per-depth numbering
            if parseOrderedListItem(line) != nil {
                var items: [MarkdownListItem] = []
                var countersByDepth: [Int: Int] = [:]
                while index < lines.count {
                    guard let (depth, text) = parseOrderedListItem(lines[index]) else { break }
                    let nextOrdinal = (countersByDepth[depth] ?? 0) + 1
                    countersByDepth[depth] = nextOrdinal
                    // Reset deeper sub-list counters whenever parent advances
                    for existingDepth in countersByDepth.keys where existingDepth > depth {
                        countersByDepth.removeValue(forKey: existingDepth)
                    }
                    items.append(MarkdownListItem(depth: depth, ordinal: nextOrdinal, text: text))
                    index += 1
                }
                append(.orderedList(items))
                continue
            }

            // Paragraph
            var paragraphLines: [String] = []
            while index < lines.count {
                let current = lines[index]
                let t = current.trimmingCharacters(in: .whitespaces)
                if t.isEmpty
                    || parseFenceOpening(t) != nil
                    || startsDisplayMath(t)
                    || parseHeading(t) != nil
                    || isHorizontalRule(t)
                    || t.hasPrefix(">")
                    || parseChecklistItem(current) != nil
                    || parseUnorderedListItem(current) != nil
                    || parseOrderedListItem(current) != nil
                    || (index + 1 < lines.count && parseTableHeaderAndSeparator(headerLine: t, separatorLine: lines[index + 1].trimmingCharacters(in: .whitespaces)) != nil)
                {
                    break
                }
                paragraphLines.append(current)
                index += 1
            }
            if !paragraphLines.isEmpty {
                append(.paragraph(paragraphLines.joined(separator: "\n")))
            } else {
                // Defense-in-depth: guarantee forward progress on any unrecognized construct
                index += 1
            }
        }

        return blocks
    }

    private static func parseBoundedFallback(_ source: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var nextID = 0
        var chunkStart = source.startIndex
        var chunkBytes = 0
        var lastNewline: String.Index?
        let end = source.endIndex
        var cursor = source.startIndex

        while cursor < end && blocks.count < maxFallbackBlocks {
            let ch = source[cursor]
            let charBytes = ch.utf8.count
            if ch == "\n" {
                lastNewline = cursor
            }
            if chunkBytes + charBytes > maxFallbackChunkBytes && cursor > chunkStart {
                let splitPoint = lastNewline.map { source.index(after: $0) } ?? cursor
                let text = String(source[chunkStart..<splitPoint]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    blocks.append(MarkdownBlock(id: nextID, kind: .paragraph(text)))
                    nextID += 1
                }
                chunkStart = splitPoint
                cursor = splitPoint
                chunkBytes = 0
                lastNewline = nil
                continue
            }
            chunkBytes += charBytes
            cursor = source.index(after: cursor)
        }

        if chunkStart < end && blocks.count < maxFallbackBlocks {
            let tail = String(source[chunkStart..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty {
                blocks.append(MarkdownBlock(id: nextID, kind: .paragraph(tail)))
            }
        }
        return blocks
    }

    private static func parseFenceOpening(_ trimmed: String) -> (char: Character, length: Int, language: String?)? {
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        var count = 0
        var cursor = trimmed.startIndex
        while cursor < trimmed.endIndex && trimmed[cursor] == first {
            count += 1
            cursor = trimmed.index(after: cursor)
        }
        guard count >= 3 else { return nil }
        let info = String(trimmed[cursor...]).trimmingCharacters(in: .whitespaces)
        // CommonMark: backtick fence info strings cannot contain backticks (prevents inline ```code``` false match)
        if first == "`" && info.contains("`") {
            return nil
        }
        let languageToken = info.split(whereSeparator: \.isWhitespace).first.map(String.init)
        return (first, count, (languageToken?.isEmpty == false) ? languageToken : nil)
    }

    private static func isFenceClosing(_ trimmed: String, char: Character, minLength: Int) -> Bool {
        var count = 0
        var cursor = trimmed.startIndex
        while cursor < trimmed.endIndex && trimmed[cursor] == char {
            count += 1
            cursor = trimmed.index(after: cursor)
        }
        guard count >= minLength else { return false }
        return trimmed[cursor...].allSatisfy(\.isWhitespace)
    }

    private static func startsDisplayMath(_ trimmed: String) -> Bool {
        trimmed.hasPrefix("$$") || trimmed.hasPrefix("\\[")
    }

    private static func parseDisplayMathBlock(lines: [String], startingAt startIndex: Int) -> (String, Int)? {
        let trimmed = lines[startIndex].trimmingCharacters(in: .whitespaces)
        let openDelimiter: String
        let closeDelimiter: String
        if trimmed.hasPrefix("$$") {
            openDelimiter = "$$"
            closeDelimiter = "$$"
        } else if trimmed.hasPrefix("\\[") {
            openDelimiter = "\\["
            closeDelimiter = "\\]"
        } else {
            return nil
        }

        let afterOpen = String(trimmed.dropFirst(openDelimiter.count))
        // Single-line display math: `$$ E = mc^2 $$` or `\[ E = mc^2 \]`
        if !afterOpen.isEmpty, let closeRange = afterOpen.range(of: closeDelimiter) {
            let content = String(afterOpen[..<closeRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            return (content, startIndex + 1)
        }

        // Multi-line display math (streaming-safe if closing delimiter hasn't arrived yet)
        var mathLines: [String] = []
        let firstLineTail = afterOpen.trimmingCharacters(in: .whitespaces)
        if !firstLineTail.isEmpty {
            mathLines.append(firstLineTail)
        }
        var cursor = startIndex + 1
        while cursor < lines.count {
            let currentTrimmed = lines[cursor].trimmingCharacters(in: .whitespaces)
            if currentTrimmed == closeDelimiter {
                cursor += 1
                break
            }
            if let closeRange = currentTrimmed.range(of: closeDelimiter) {
                let prefix = String(currentTrimmed[..<closeRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                if !prefix.isEmpty {
                    mathLines.append(prefix)
                }
                cursor += 1
                break
            }
            mathLines.append(lines[cursor])
            cursor += 1
        }
        return (mathLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), cursor)
    }

    private static func indentationDepth(_ rawLine: String) -> Int {
        var spaces = 0
        for ch in rawLine {
            if ch == " " {
                spaces += 1
            } else if ch == "\t" {
                spaces += 2
            } else {
                break
            }
        }
        return min(spaces / 2, 4)
    }

    private static func parseHeading(_ line: String) -> (Int, String)? {
        var hashes = 0
        for ch in line {
            if ch == "#" { hashes += 1 } else { break }
        }
        guard (1...6).contains(hashes) else { return nil }
        let remainder = line.dropFirst(hashes)
        guard remainder.first == " " else { return nil }
        return (hashes, remainder.trimmingCharacters(in: .whitespaces))
    }

    private static func isHorizontalRule(_ line: String) -> Bool {
        let stripped = line.filter { !$0.isWhitespace }
        guard stripped.count >= 3, let first = stripped.first else { return false }
        return (first == "-" || first == "*" || first == "_") && stripped.allSatisfy { $0 == first }
    }

    private static func parseChecklistItem(_ rawLine: String) -> MarkdownChecklistItem? {
        let depth = indentationDepth(rawLine)
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        guard let stripped = stripUnorderedListPrefix(trimmed) else { return nil }
        if stripped == "[x]" || stripped == "[X]" {
            return MarkdownChecklistItem(depth: depth, isChecked: true, text: "")
        }
        if stripped == "[ ]" {
            return MarkdownChecklistItem(depth: depth, isChecked: false, text: "")
        }
        if stripped.hasPrefix("[x] ") || stripped.hasPrefix("[X] ") {
            return MarkdownChecklistItem(
                depth: depth,
                isChecked: true,
                text: String(stripped.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            )
        }
        if stripped.hasPrefix("[ ] ") {
            return MarkdownChecklistItem(
                depth: depth,
                isChecked: false,
                text: String(stripped.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            )
        }
        return nil
    }

    private static func parseUnorderedListItem(_ rawLine: String) -> MarkdownListItem? {
        let depth = indentationDepth(rawLine)
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        guard let text = stripUnorderedListPrefix(trimmed) else { return nil }
        return MarkdownListItem(depth: depth, ordinal: 0, text: text)
    }

    private static func stripUnorderedListPrefix(_ line: String) -> String? {
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") || line.hasPrefix("• ") {
            return String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    private static func parseOrderedListItem(_ rawLine: String) -> (Int, String)? {
        let depth = indentationDepth(rawLine)
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        guard let text = stripOrderedListPrefix(trimmed) else { return nil }
        return (depth, text)
    }

    private static func stripOrderedListPrefix(_ line: String) -> String? {
        guard let dotIdx = line.firstIndex(of: ".") else { return nil }
        let prefix = line[..<dotIdx]
        guard !prefix.isEmpty, prefix.allSatisfy(\.isNumber) else { return nil }
        let afterDot = line.index(after: dotIdx)
        guard afterDot < line.endIndex, line[afterDot] == " " else { return nil }
        return String(line[line.index(after: afterDot)...]).trimmingCharacters(in: .whitespaces)
    }

    private static func parseTableHeaderAndSeparator(
        headerLine: String,
        separatorLine: String
    ) -> ([String], [MarkdownColumnAlignment])? {
        guard headerLine.contains("|"), separatorLine.contains("|") else { return nil }
        let headers = splitPipeRow(headerLine)
        let separators = splitPipeRow(separatorLine)
        guard !headers.isEmpty,
              headers.count <= maxTableColumns,
              headers.count == separators.count,
              headers.contains(where: { !$0.isEmpty }) else {
            return nil
        }

        var alignments: [MarkdownColumnAlignment] = []
        alignments.reserveCapacity(separators.count)

        for cell in separators {
            let trimmed = cell.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            let startsColon = trimmed.hasPrefix(":")
            let endsColon = trimmed.hasSuffix(":")
            var middle = trimmed[...]
            if startsColon { middle = middle.dropFirst() }
            if endsColon && !middle.isEmpty { middle = middle.dropLast() }
            guard !middle.isEmpty, middle.allSatisfy({ $0 == "-" }) else { return nil }
            if startsColon && endsColon {
                alignments.append(.center)
            } else if endsColon {
                alignments.append(.trailing)
            } else {
                alignments.append(.leading)
            }
        }
        return (headers, alignments)
    }

    private static func splitPipeRow(_ line: String) -> [String] {
        var working = line.trimmingCharacters(in: .whitespaces)
        if working.hasPrefix("|") {
            working = String(working.dropFirst())
        }
        if working.hasSuffix("|") && !working.hasSuffix("\\|") {
            working = String(working.dropLast())
        }
        var cells: [String] = []
        var current = ""
        let end = working.endIndex
        var cursor = working.startIndex
        while cursor < end {
            let ch = working[cursor]
            if ch == "\\" {
                let next = working.index(after: cursor)
                if next < end && working[next] == "|" {
                    current.append("|")
                    cursor = working.index(after: next)
                    continue
                }
            }
            if ch == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
            cursor = working.index(after: cursor)
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }
}
