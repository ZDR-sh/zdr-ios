import SwiftUI

/// Borderless, editorial assistant prose renderer directly on `ZDRColor.canvas`.
///
/// Supports headings (max `.semibold`), paragraphs, bullet/numbered lists,
/// interactive-style checklists, refined editorial blockquotes, horizontally
/// scrollable Markdown tables, bold/italic/strikethrough, crisp inline code pills,
/// flagship code blocks in recessed `ZDRColor.codeWell`, smooth token streaming
/// reveal, and safe `https://`-only link interception.
public struct EditorialMarkdownView: View {
    public let markdown: String
    public let isStreaming: Bool
    public let onCopyCode: ((String) -> Void)?
    public let onOpenSafeURL: ((URL) -> Void)?

    @ScaledMetric(relativeTo: .body) private var bulletSize: CGFloat = 5

    public init(
        markdown: String,
        isStreaming: Bool = false,
        onCopyCode: ((String) -> Void)? = nil,
        onOpenSafeURL: ((URL) -> Void)? = nil
    ) {
        self.markdown = markdown
        self.isStreaming = isStreaming
        self.onCopyCode = onCopyCode
        self.onOpenSafeURL = onOpenSafeURL
    }

    public var body: some View {
        let blocks = MarkdownBlockParser.parse(markdown)
        VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
            ForEach(blocks) { block in
                blockView(block)
            }
        }
        .frame(maxWidth: ZDRSpacing.proseMaxWidth, alignment: .leading)
        .environment(\.openURL, OpenURLAction { url in
            guard Self.isSafeExternalURL(url) else {
                return .discarded
            }
            if let onOpenSafeURL {
                onOpenSafeURL(url)
                return .handled
            }
            return .discarded
        })
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block.kind {
        case let .heading(level, text):
            let headingFont = level <= 2 ? ZDRTypography.assistantHeading1 : ZDRTypography.assistantHeading2
            StreamingTextRevealView(
                attributedText: Self.parseInlineAttributed(text, baseFont: headingFont),
                isStreaming: isStreaming
            )
            .font(headingFont)
            .foregroundStyle(ZDRColor.inkPrimary)
            .padding(.top, ZDRSpacing.sm)
            .padding(.bottom, 0)
            .textSelection(.enabled)
            .accessibilityAddTraits(.isHeader)

        case let .paragraph(text):
            StreamingTextRevealView(
                attributedText: Self.parseInlineAttributed(text, baseFont: ZDRTypography.prose),
                isStreaming: isStreaming
            )
            .font(ZDRTypography.prose)
            .lineSpacing(4)
            .foregroundStyle(ZDRColor.inkPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)

        case let .unorderedList(items):
            VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: ZDRSpacing.xs) {
                        Circle()
                            .fill(ZDRColor.inkTertiary)
                            .frame(width: bulletSize, height: bulletSize)
                            .offset(y: -bulletSize * 0.4)
                            .accessibilityHidden(true)

                        StreamingTextRevealView(
                            attributedText: Self.parseInlineAttributed(item, baseFont: ZDRTypography.prose),
                            isStreaming: isStreaming
                        )
                        .font(ZDRTypography.prose)
                        .lineSpacing(4)
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    }
                }
            }

        case let .orderedList(items):
            VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .firstTextBaseline, spacing: ZDRSpacing.xs) {
                        Text("\(index + 1).")
                            .font(ZDRTypography.metadata.monospacedDigit())
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .frame(minWidth: 18, alignment: .trailing)

                        StreamingTextRevealView(
                            attributedText: Self.parseInlineAttributed(item, baseFont: ZDRTypography.prose),
                            isStreaming: isStreaming
                        )
                        .font(ZDRTypography.prose)
                        .lineSpacing(4)
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    }
                }
            }

        case let .checklist(items):
            VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: ZDRSpacing.xs) {
                        Image(systemName: item.isChecked ? "checkmark.circle.fill" : "circle")
                            .font(.subheadline)
                            .foregroundStyle(item.isChecked ? ZDRColor.positive : ZDRColor.inkTertiary)
                            .accessibilityLabel(Text(item.isChecked ? "Completed" : "Not completed"))

                        StreamingTextRevealView(
                            attributedText: Self.parseInlineAttributed(item.text, baseFont: ZDRTypography.prose),
                            isStreaming: isStreaming
                        )
                        .font(ZDRTypography.prose)
                        .lineSpacing(4)
                        .foregroundStyle(item.isChecked ? ZDRColor.inkSecondary : ZDRColor.inkPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    }
                }
            }

        case let .blockquote(text):
            StreamingTextRevealView(
                attributedText: Self.parseInlineAttributed(text, baseFont: ZDRTypography.prose),
                isStreaming: isStreaming
            )
            .font(ZDRTypography.prose)
            .italic()
            .lineSpacing(4)
            .foregroundStyle(ZDRColor.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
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

        case let .table(table):
            MarkdownTableView(table: table)

        case let .codeBlock(language, code):
            CodeBlockWell(
                language: language,
                code: code,
                onCopy: onCopyCode
            )

        case .horizontalRule:
            ZDRHairlineDivider()
                .padding(.vertical, ZDRSpacing.xxs)
        }
    }

    static func parseInlineAttributed(_ raw: String, baseFont: Font = ZDRTypography.prose) -> AttributedString {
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
                        Text(EditorialMarkdownView.parseInlineAttributed(header, baseFont: ZDRTypography.metadata.weight(.semibold)))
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
                            Text(EditorialMarkdownView.parseInlineAttributed(cell, baseFont: ZDRTypography.metadata))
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
    public let onCopy: ((String) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled
    @ScaledMetric(relativeTo: .caption2) private var gutterDigitWidth: CGFloat = 8

    @State private var copied = false
    @State private var userWrapOverride: Bool?
    @State private var isShowingFullScreen = false
    @State private var resetTask: Task<Void, Never>?

    private var effectiveIsWrapped: Bool {
        userWrapOverride ?? dynamicTypeSize.isAccessibilitySize
    }

    public init(
        language: String? = nil,
        code: String,
        isFullScreen: Bool = false,
        onCopy: ((String) -> Void)? = nil
    ) {
        self.language = language
        self.code = code
        self.isFullScreen = isFullScreen
        self.onCopy = onCopy
    }

    private var languageMetadata: CodeLanguageMetadata {
        CodeLanguageMetadata.resolve(language)
    }

    private var highlightedLines: [AttributedString] {
        ZDRCodeSyntaxHighlighter.highlightLines(code: code, language: language)
    }

    public var body: some View {
        let lines = highlightedLines
        let lineCount = lines.count
        let showGutter = lineCount >= 4
        let shape = RoundedRectangle(cornerRadius: ZDRRadius.tool, style: .continuous)

        VStack(alignment: .leading, spacing: 0) {
            headerBar(lineCount: lineCount)

            ZDRHairlineDivider()

            codeBody(lines: lines, showGutter: showGutter)
        }
        .background(ZDRColor.codeWell, in: shape)
        .clipShape(shape)
        .zdrHairlineBorder(in: shape)
        .sensoryFeedback(trigger: copied) {
            (hapticsEnabled && copied) ? .selection : nil
        }
        .sensoryFeedback(trigger: effectiveIsWrapped) {
            hapticsEnabled ? .selection : nil
        }
        .sheet(isPresented: $isShowingFullScreen) {
            FullScreenCodeViewerSheet(
                language: language,
                code: code,
                initialWrapped: effectiveIsWrapped,
                onCopy: onCopy
            )
        }
        .onDisappear {
            resetTask?.cancel()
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
                Button {
                    withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                        userWrapOverride = !effectiveIsWrapped
                    }
                } label: {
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
                    Button {
                        isShowingFullScreen = true
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Expand code"))
                }

                Button {
                    copyCode()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.caption.weight(.medium))
                            .contentTransition(.symbolEffect(.replace))
                        if dynamicTypeSize < .xxxLarge {
                            Text(copied ? "Copied" : "Copy")
                                .font(ZDRTypography.micro.weight(.medium))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .foregroundStyle(copied ? ZDRColor.positive : ZDRColor.inkSecondary)
                    .padding(.horizontal, ZDRSpacing.xs)
                    .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(copied ? "Copied code" : "Copy code"))
            }
        }
        .padding(.leading, ZDRSpacing.sm)
        .padding(.trailing, ZDRSpacing.xxs)
        .background(ZDRColor.surface)
    }

    @ViewBuilder
    private func codeBody(lines: [AttributedString], showGutter: Bool) -> some View {
        let digitCount = max(2, String(lines.count).count)
        let gutterWidth = CGFloat(digitCount) * gutterDigitWidth + 8

        if effectiveIsWrapped {
            codeLinesStack(lines: lines, showGutter: showGutter, gutterWidth: gutterWidth, wrap: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(ZDRSpacing.sm)
        } else if showGutter {
            ScrollView(.horizontal, showsIndicators: true) {
                codeLinesStack(lines: lines, showGutter: true, gutterWidth: gutterWidth, wrap: false)
                    .padding(.vertical, ZDRSpacing.sm)
                    .padding(.leading, ZDRSpacing.sm)
                    .padding(.trailing, ZDRSpacing.xl)
            }
            .scrollEdgeEffectStyle(.soft, for: .horizontal)
            .overlay(alignment: .trailing) {
                TrailingCodeFadeEdge()
            }
        } else {
            ScrollView(.horizontal, showsIndicators: true) {
                Text(ZDRCodeSyntaxHighlighter.highlight(code: code, language: language))
                    .font(ZDRTypography.codeBlock)
                    .lineSpacing(3)
                    .fixedSize(horizontal: true, vertical: false)
                    .textSelection(.enabled)
                    .padding(.vertical, ZDRSpacing.sm)
                    .padding(.leading, ZDRSpacing.sm)
                    .padding(.trailing, ZDRSpacing.xl)
            }
            .scrollEdgeEffectStyle(.soft, for: .horizontal)
            .overlay(alignment: .trailing) {
                TrailingCodeFadeEdge()
            }
        }
    }

    private func codeLinesStack(
        lines: [AttributedString],
        showGutter: Bool,
        gutterWidth: CGFloat,
        wrap: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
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
                        Text(line.characters.isEmpty ? AttributedString(" ") : line)
                            .font(ZDRTypography.codeBlock)
                            .lineSpacing(3)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    } else {
                        Text(line.characters.isEmpty ? AttributedString(" ") : line)
                            .font(ZDRTypography.codeBlock)
                            .lineSpacing(3)
                            .fixedSize(horizontal: true, vertical: true)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    private func copyCode() {
        onCopy?(code)
        copied = true
        resetTask?.cancel()
        resetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            copied = false
        }
    }
}

// MARK: - Subtle Trailing Horizontal Scroll Fade (Opaque Code Well)

private struct TrailingCodeFadeEdge: View {
    var body: some View {
        Canvas { context, size in
            let steps = 24
            let sliceWidth = size.width / CGFloat(steps)
            for step in 0..<steps {
                let progress = Double(step + 1) / Double(steps)
                let alpha = progress * progress * 0.96
                let rect = CGRect(
                    x: CGFloat(step) * sliceWidth,
                    y: 0,
                    width: sliceWidth + 0.5,
                    height: size.height
                )
                context.fill(Path(rect), with: .color(ZDRColor.codeWell.opacity(alpha)))
            }
        }
        .frame(width: 24)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Full-Screen Code Viewer Sheet

private struct FullScreenCodeViewerSheet: View {
    let language: String?
    let code: String
    let onCopy: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @State private var isWrapped: Bool
    @State private var copied = false
    @State private var resetTask: Task<Void, Never>?

    init(
        language: String?,
        code: String,
        initialWrapped: Bool,
        onCopy: ((String) -> Void)?
    ) {
        self.language = language
        self.code = code
        self.onCopy = onCopy
        self._isWrapped = State(initialValue: initialWrapped)
    }

    private var meta: CodeLanguageMetadata {
        CodeLanguageMetadata.resolve(language)
    }

    var body: some View {
        let lines = ZDRCodeSyntaxHighlighter.highlightLines(code: code, language: language)
        let digitCount = max(2, String(lines.count).count)
        let gutterWidth = CGFloat(digitCount) * 8 + 10

        NavigationStack {
            ScrollView(.vertical, showsIndicators: true) {
                Group {
                    if isWrapped {
                        linesView(lines: lines, gutterWidth: gutterWidth, wrap: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(ZDRSpacing.md)
                    } else {
                        ScrollView(.horizontal, showsIndicators: true) {
                            linesView(lines: lines, gutterWidth: gutterWidth, wrap: false)
                                .padding(ZDRSpacing.md)
                        }
                        .scrollEdgeEffectStyle(.soft, for: .horizontal)
                    }
                }
            }
            .background(ZDRColor.codeWell)
            .navigationTitle("\(meta.displayName) · \(lines.count == 1 ? "1 line" : "\(lines.count) lines")")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button {
                        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                            isWrapped.toggle()
                        }
                    } label: {
                        Image(systemName: "arrow.turn.down.left")
                            .foregroundStyle(isWrapped ? ZDRColor.inkPrimary : ZDRColor.inkSecondary)
                    }
                    .accessibilityLabel(Text(isWrapped ? "Disable line wrap" : "Wrap long lines"))

                    Button {
                        onCopy?(code)
                        copied = true
                        resetTask?.cancel()
                        resetTask = Task { @MainActor in
                            try? await Task.sleep(for: .seconds(1.5))
                            guard !Task.isCancelled else { return }
                            copied = false
                        }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .contentTransition(.symbolEffect(.replace))
                            .foregroundStyle(copied ? ZDRColor.positive : ZDRColor.inkPrimary)
                    }
                    .accessibilityLabel(Text(copied ? "Copied code" : "Copy code"))
                }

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
        .sensoryFeedback(trigger: copied) {
            (hapticsEnabled && copied) ? .selection : nil
        }
        .onDisappear {
            resetTask?.cancel()
        }
    }

    private func linesView(lines: [AttributedString], gutterWidth: CGFloat, wrap: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                HStack(alignment: .firstTextBaseline, spacing: ZDRSpacing.sm) {
                    Text("\(index + 1)")
                        .font(ZDRTypography.micro.monospacedDigit())
                        .foregroundStyle(ZDRColor.inkTertiary.opacity(0.65))
                        .frame(width: gutterWidth, alignment: .trailing)
                        .accessibilityHidden(true)

                    Text(line.characters.isEmpty ? AttributedString(" ") : line)
                        .font(ZDRTypography.codeBlock)
                        .lineSpacing(3)
                        .fixedSize(horizontal: !wrap, vertical: true)
                        .frame(maxWidth: wrap ? .infinity : nil, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
        }
    }
}

// MARK: - Language Formatting & Symbols

private struct CodeLanguageMetadata {
    let displayName: String
    let symbolName: String

    static func resolve(_ raw: String?) -> CodeLanguageMetadata {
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
        case "c":
            return CodeLanguageMetadata(displayName: "C", symbolName: "chevron.left.forwardslash.chevron.right")
        case "cpp", "c++", "cc", "cxx":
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
        case "html":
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

// MARK: - Expanded Calm Monochrome-First Syntax Highlighter

private enum ZDRCodeSyntaxHighlighter {
    private static let maxHighlightBytes = 24_576

    private static let hashCommentLanguages: Set<String> = [
        "py", "python", "sh", "bash", "zsh", "shell", "yaml", "yml", "toml", "rb", "ruby", "dockerfile", "makefile"
    ]

    private static let sqlLanguages: Set<String> = ["sql"]

    private static let knownAcronymTypes: Set<String> = [
        "URL", "UUID", "ID", "UI", "OS", "IO", "HTTP", "JSON", "UTF8", "SQL", "CG", "NS", "CI", "CV"
    ]

    private static let keywords: Set<String> = [
        "actor", "any", "as", "async", "await", "bool", "break", "case", "catch", "class",
        "const", "continue", "default", "defer", "def", "deinit", "do", "elif", "else", "enum",
        "export", "extension", "false", "final", "finally", "fn", "for", "from", "func", "function",
        "go", "guard", "if", "impl", "import", "in", "init", "inout", "interface", "internal", "is",
        "lambda", "let", "loop", "match", "mod", "mut", "nil", "none", "None", "nonisolated", "null",
        "open", "override", "package", "pass", "private", "protocol", "pub", "public", "raise",
        "repeat", "return", "select", "self", "Self", "some", "static", "struct", "super", "switch",
        "throw", "throws", "trait", "true", "True", "False", "try", "type", "typealias", "undefined",
        "unsafe", "use", "var", "void", "where", "while", "with", "yield",
        "SELECT", "FROM", "WHERE", "JOIN", "LEFT", "RIGHT", "INNER", "GROUP", "ORDER", "BY",
        "INSERT", "INTO", "VALUES", "UPDATE", "SET", "DELETE", "CREATE", "TABLE", "INDEX", "AND", "OR", "NOT"
    ]

    static func highlightLines(code: String, language: String?) -> [AttributedString] {
        let full = highlight(code: code, language: language)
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

    static func highlight(code: String, language: String?) -> AttributedString {
        var result = AttributedString(code)
        result.foregroundColor = ZDRColor.inkPrimary

        guard !code.isEmpty, code.utf8.count <= maxHighlightBytes else {
            return result
        }

        let normalizedLang = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let allowHashComment = hashCommentLanguages.contains(normalizedLang)
        let allowSQLComment = sqlLanguages.contains(normalizedLang)
        let allowSlashComment = !allowHashComment && !allowSQLComment

        let end = code.endIndex
        var index = code.startIndex

        func applyColor(_ color: Color, start: String.Index, end rangeEnd: String.Index) {
            guard start < rangeEnd,
                  let attrStart = AttributedString.Index(start, within: result),
                  let attrEnd = AttributedString.Index(rangeEnd, within: result),
                  attrStart < attrEnd else {
                return
            }
            result[attrStart..<attrEnd].foregroundColor = color
        }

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
                applyColor(ZDRColor.codeComment, start: start, end: index)
                continue
            }

            // Block comments: /* ... */
            if allowSlashComment && ch == "/" && nextIdx < end && code[nextIdx] == "*" {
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
                applyColor(ZDRColor.codeComment, start: start, end: index)
                continue
            }

            // SQL comments: -- ...
            if allowSQLComment && ch == "-" && nextIdx < end && code[nextIdx] == "-" {
                let start = index
                index = code.index(after: nextIdx)
                while index < end && code[index] != "\n" {
                    index = code.index(after: index)
                }
                applyColor(ZDRColor.codeComment, start: start, end: index)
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
                    applyColor(ZDRColor.codeAttribute, start: start, end: index)
                    continue
                }
            }

            // Hash comments: # ... (for Python, Shell, YAML, TOML, Ruby)
            if allowHashComment && ch == "#" {
                let start = index
                index = nextIdx
                while index < end && code[index] != "\n" {
                    index = code.index(after: index)
                }
                applyColor(ZDRColor.codeComment, start: start, end: index)
                continue
            }

            // Attributes / Decorators: @MainActor, @Observable, @dataclass
            if ch == "@" && nextIdx < end && isIdentifierStart(code[nextIdx]) {
                let start = index
                index = nextIdx
                while index < end && isIdentifierPart(code[index]) {
                    index = code.index(after: index)
                }
                applyColor(ZDRColor.codeAttribute, start: start, end: index)
                continue
            }

            // Triple-quoted strings: """..."""
            if ch == "\"" && nextIdx < end && code[nextIdx] == "\"" {
                let third = code.index(after: nextIdx)
                if third < end && code[third] == "\"" {
                    let start = index
                    index = code.index(after: third)
                    while index < end {
                        if code[index] == "\"" {
                            let b = code.index(after: index)
                            if b < end && code[b] == "\"" {
                                let c = code.index(after: b)
                                if c < end && code[c] == "\"" {
                                    index = code.index(after: c)
                                    break
                                }
                            }
                        }
                        index = code.index(after: index)
                    }
                    applyColor(ZDRColor.codeString, start: start, end: index)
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
                applyColor(ZDRColor.codeString, start: start, end: index)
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
                applyColor(ZDRColor.codeNumber, start: start, end: index)
                continue
            }

            // Identifiers, Keywords, Types (PascalCase), and Function Calls
            if isIdentifierStart(ch) {
                let start = index
                index = nextIdx
                while index < end && isIdentifierPart(code[index]) {
                    index = code.index(after: index)
                }
                let word = String(code[start..<index])
                if keywords.contains(word) {
                    applyColor(ZDRColor.codeKeyword, start: start, end: index)
                } else if isTypeIdentifier(word) {
                    applyColor(ZDRColor.codeType, start: start, end: index)
                } else if index < end && code[index] == "(" {
                    applyColor(ZDRColor.codeFunction, start: start, end: index)
                }
                continue
            }

            index = nextIdx
        }

        return result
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

private struct MarkdownChecklistItem {
    let isChecked: Bool
    let text: String
}

private enum MarkdownColumnAlignment {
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

private struct MarkdownTable {
    let headers: [String]
    let alignments: [MarkdownColumnAlignment]
    let rows: [[String]]

    func alignment(at index: Int) -> MarkdownColumnAlignment {
        guard index >= 0, index < alignments.count else { return .leading }
        return alignments[index]
    }
}

private struct MarkdownBlock: Identifiable {
    enum Kind {
        case heading(level: Int, text: String)
        case paragraph(String)
        case unorderedList([String])
        case orderedList([String])
        case checklist([MarkdownChecklistItem])
        case blockquote(String)
        case table(MarkdownTable)
        case codeBlock(language: String?, code: String)
        case horizontalRule
    }

    let id: Int
    let kind: Kind
}

private enum MarkdownBlockParser {
    static func parse(_ source: String) -> [MarkdownBlock] {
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

            // Fenced code block (gracefully closes on EOF while streaming)
            if trimmed.hasPrefix("```") {
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                index += 1
                var codeLines: [String] = []
                while index < lines.count {
                    let current = lines[index]
                    if current.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                        index += 1
                        break
                    }
                    codeLines.append(current)
                    index += 1
                }
                append(.codeBlock(language: lang.isEmpty ? nil : lang, code: codeLines.joined(separator: "\n")))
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
               let (headers, alignments) = parseTableHeaderAndSeparator(headerLine: trimmed, separatorLine: lines[index + 1].trimmingCharacters(in: .whitespaces)) {
                index += 2
                var rows: [[String]] = []
                while index < lines.count {
                    let rowTrimmed = lines[index].trimmingCharacters(in: .whitespaces)
                    guard !rowTrimmed.isEmpty, rowTrimmed.contains("|") else { break }
                    let cells = splitPipeRow(rowTrimmed)
                    guard !cells.isEmpty else { break }
                    rows.append(cells)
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
                append(.blockquote(quoteLines.joined(separator: "\n")))
                continue
            }

            // Checklist (- [x] / - [ ])
            if parseChecklistItem(trimmed) != nil {
                var items: [MarkdownChecklistItem] = []
                while index < lines.count {
                    let t = lines[index].trimmingCharacters(in: .whitespaces)
                    guard let item = parseChecklistItem(t) else { break }
                    items.append(item)
                    index += 1
                }
                append(.checklist(items))
                continue
            }

            // Unordered list
            if isUnorderedListItem(trimmed) {
                var items: [String] = []
                while index < lines.count {
                    let t = lines[index].trimmingCharacters(in: .whitespaces)
                    if parseChecklistItem(t) != nil { break }
                    guard let item = stripUnorderedListPrefix(t) else { break }
                    items.append(item)
                    index += 1
                }
                append(.unorderedList(items))
                continue
            }

            // Ordered list
            if stripOrderedListPrefix(trimmed) != nil {
                var items: [String] = []
                while index < lines.count {
                    let t = lines[index].trimmingCharacters(in: .whitespaces)
                    guard let item = stripOrderedListPrefix(t) else { break }
                    items.append(item)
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
                    || t.hasPrefix("```")
                    || parseHeading(t) != nil
                    || isHorizontalRule(t)
                    || t.hasPrefix(">")
                    || parseChecklistItem(t) != nil
                    || isUnorderedListItem(t)
                    || stripOrderedListPrefix(t) != nil
                    || (index + 1 < lines.count && parseTableHeaderAndSeparator(headerLine: t, separatorLine: lines[index + 1].trimmingCharacters(in: .whitespaces)) != nil)
                {
                    break
                }
                paragraphLines.append(current)
                index += 1
            }
            if !paragraphLines.isEmpty {
                append(.paragraph(paragraphLines.joined(separator: "\n")))
            }
        }

        return blocks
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

    private static func parseChecklistItem(_ line: String) -> MarkdownChecklistItem? {
        guard let stripped = stripUnorderedListPrefix(line) else { return nil }
        if stripped.hasPrefix("[x] ") || stripped.hasPrefix("[X] ") {
            return MarkdownChecklistItem(
                isChecked: true,
                text: String(stripped.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            )
        }
        if stripped.hasPrefix("[ ] ") {
            return MarkdownChecklistItem(
                isChecked: false,
                text: String(stripped.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            )
        }
        return nil
    }

    private static func isUnorderedListItem(_ line: String) -> Bool {
        stripUnorderedListPrefix(line) != nil
    }

    private static func stripUnorderedListPrefix(_ line: String) -> String? {
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") || line.hasPrefix("• ") {
            return String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        return nil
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
        guard !headers.isEmpty, headers.count == separators.count else { return nil }

        var alignments: [MarkdownColumnAlignment] = []
        alignments.reserveCapacity(separators.count)

        for cell in separators {
            let trimmed = cell.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, trimmed.contains("-") else { return nil }
            let validChars = trimmed.allSatisfy { $0 == "-" || $0 == ":" }
            guard validChars else { return nil }
            let startsColon = trimmed.hasPrefix(":")
            let endsColon = trimmed.hasSuffix(":")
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
        return working
            .components(separatedBy: "|")
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
