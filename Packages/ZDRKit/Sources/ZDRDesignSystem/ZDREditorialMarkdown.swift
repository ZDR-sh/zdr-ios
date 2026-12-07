import SwiftUI

/// Borderless, editorial assistant prose renderer directly on `ZDRColor.canvas`.
///
/// Supports headings (max `.semibold`), paragraphs, bullet and numbered lists,
/// blockquotes, inline code, fenced code blocks in recessed `ZDRColor.codeWell`,
/// and safe `https://`-only link interception. Handles incomplete fenced code
/// gracefully while tokens stream live.
public struct EditorialMarkdownView: View {
    public let markdown: String
    public let onCopyCode: ((String) -> Void)?
    public let onOpenSafeURL: ((URL) -> Void)?

    public init(
        markdown: String,
        onCopyCode: ((String) -> Void)? = nil,
        onOpenSafeURL: ((URL) -> Void)? = nil
    ) {
        self.markdown = markdown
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
            inlineText(text)
                .font(level <= 2 ? ZDRTypography.assistantHeading1 : ZDRTypography.assistantHeading2)
                .foregroundStyle(ZDRColor.inkPrimary)
                .padding(.top, ZDRSpacing.sm)
                .padding(.bottom, 0)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)

        case let .paragraph(text):
            inlineText(text)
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
                            .frame(width: 4.5, height: 4.5)
                            .offset(y: -2)
                            .accessibilityHidden(true)

                        inlineText(item)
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

                        inlineText(item)
                            .font(ZDRTypography.prose)
                            .lineSpacing(4)
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
            }

        case let .blockquote(text):
            inlineText(text)
                .font(ZDRTypography.prose)
                .lineSpacing(4)
                .foregroundStyle(ZDRColor.inkSecondary)
                .padding(.leading, ZDRSpacing.md)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

        case let .codeBlock(language, code):
            CodeBlockWell(
                language: language,
                code: code,
                onCopy: onCopyCode
            )
        }
    }

    private func inlineText(_ raw: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        if var attributed = try? AttributedString(markdown: raw, options: options) {
            for run in attributed.runs {
                if let presentation = run.inlinePresentationIntent, presentation.contains(.code) {
                    attributed[run.range].font = ZDRTypography.inlineCode
                    attributed[run.range].backgroundColor = ZDRColor.codeWell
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
            return Text(attributed)
        }
        return Text(raw)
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

// MARK: - Code Block Well (Opaque Layer 1 Content)

public struct CodeBlockWell: View {
    public let language: String?
    public let code: String
    public let onCopy: ((String) -> Void)?

    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled
    @State private var copied = false
    @State private var resetTask: Task<Void, Never>?

    public init(
        language: String? = nil,
        code: String,
        onCopy: ((String) -> Void)? = nil
    ) {
        self.language = language
        self.code = code
        self.onCopy = onCopy
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: ZDRRadius.tool, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: ZDRSpacing.xs) {
                Text(cleanedLanguage)
                    .font(ZDRTypography.micro.monospaced())
                    .foregroundStyle(ZDRColor.inkTertiary)

                Spacer(minLength: ZDRSpacing.xs)

                Button {
                    copyCode()
                } label: {
                    HStack(spacing: ZDRSpacing.xxs) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.caption)
                        Text(copied ? "Copied" : "Copy")
                            .font(ZDRTypography.micro)
                    }
                    .foregroundStyle(copied ? ZDRColor.positive : ZDRColor.inkSecondary)
                    .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(copied ? "Copied code" : "Copy code"))
            }
            .padding(.leading, ZDRSpacing.sm)
            .padding(.trailing, ZDRSpacing.xxs)

            Divider()
                .overlay(ZDRColor.hairline)

            ScrollView(.horizontal, showsIndicators: true) {
                Text(code)
                    .font(ZDRTypography.codeBlock)
                    .lineSpacing(3)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .fixedSize(horizontal: true, vertical: false)
                    .textSelection(.enabled)
                    .padding(ZDRSpacing.sm)
            }
        }
        .background(ZDRColor.codeWell, in: shape)
        .zdrHairlineBorder(in: shape)
        .sensoryFeedback(trigger: copied) {
            (hapticsEnabled && copied) ? .selection : nil
        }
        .onDisappear {
            resetTask?.cancel()
        }
    }

    private var cleanedLanguage: String {
        guard let language else { return "code" }
        let trimmed = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? "code" : trimmed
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

// MARK: - Lightweight Streaming-Safe Markdown Block Parser

private struct MarkdownBlock: Identifiable {
    enum Kind {
        case heading(level: Int, text: String)
        case paragraph(String)
        case unorderedList([String])
        case orderedList([String])
        case blockquote(String)
        case codeBlock(language: String?, code: String)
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

            // Heading (# .. ####)
            if let (level, text) = parseHeading(trimmed) {
                append(.heading(level: level, text: text))
                index += 1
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

            // Unordered list
            if isUnorderedListItem(trimmed) {
                var items: [String] = []
                while index < lines.count {
                    let t = lines[index].trimmingCharacters(in: .whitespaces)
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
                    || t.hasPrefix(">")
                    || isUnorderedListItem(t)
                    || stripOrderedListPrefix(t) != nil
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

    private static func isUnorderedListItem(_ line: String) -> Bool {
        stripUnorderedListPrefix(line) != nil
    }

    private static func stripUnorderedListPrefix(_ line: String) -> String? {
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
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
}
