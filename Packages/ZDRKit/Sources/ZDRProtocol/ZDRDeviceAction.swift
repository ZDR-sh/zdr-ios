import Foundation
import os

// MARK: - Device Action Models

/// Supported local device action card kinds emitted via structured chat directives.
public enum ZDRDeviceActionKind: String, Codable, Sendable, Equatable {
    case reminder
    case event
    case attachFile
}

/// Sanitized, SwiftUI-stable device action proposal extracted from an assistant reply.
public struct ZDRDeviceActionProposal: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let kind: ZDRDeviceActionKind
    public let title: String
    public let notes: String?
    public let dueDateISO: String?
    public let endDateISO: String?
    public let suggestedFileTypes: [String]

    public init(
        id: String? = nil,
        kind: ZDRDeviceActionKind,
        title: String,
        notes: String? = nil,
        dueDateISO: String? = nil,
        endDateISO: String? = nil,
        suggestedFileTypes: [String] = []
    ) {
        let trimmedID = id?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.kind = kind
        self.title = title
        self.notes = notes
        self.dueDateISO = dueDateISO
        self.endDateISO = endDateISO
        self.suggestedFileTypes = suggestedFileTypes
        if let trimmedID, !trimmedID.isEmpty {
            self.id = trimmedID
        } else {
            self.id = Self.makeStableID(index: 0, kind: kind, title: title, dueDateISO: dueDateISO)
        }
    }

    public var resolvedDueDate: Date? {
        ZDRDeviceActionDateParser.parse(dueDateISO)
    }

    public var resolvedEndDate: Date? {
        ZDRDeviceActionDateParser.parse(endDateISO)
    }

    /// Deterministic FNV-1a 64-bit ID stable across SwiftUI re-renders and app launches.
    public static func makeStableID(
        index: Int,
        kind: ZDRDeviceActionKind,
        title: String,
        dueDateISO: String?
    ) -> String {
        let seed = "\(index)|\(kind.rawValue)|\(title)|\(dueDateISO ?? "")"
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in seed.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        let hex = String(format: "%016llx", hash)
        return "zdr-act-\(index)-\(kind.rawValue)-\(hex.prefix(12))"
    }
}

/// Result of stripping and parsing `zdr-task` / `zdr-attach` fenced directives from markdown.
public struct ZDRParsedMessageActions: Sendable, Equatable {
    public let cleanedMarkdown: String
    public let actions: [ZDRDeviceActionProposal]

    public init(cleanedMarkdown: String, actions: [ZDRDeviceActionProposal]) {
        self.cleanedMarkdown = cleanedMarkdown
        self.actions = actions
    }
}

// MARK: - Cached Thread-Safe Date Parsing

public enum ZDRDeviceActionDateParser: Sendable {
    private final class FormatterCache: @unchecked Sendable {
        let isoFractional: ISO8601DateFormatter
        let isoStandard: ISO8601DateFormatter
        let localFormatters: [DateFormatter]
        let promptFormatter: DateFormatter

        init() {
            let frac = ISO8601DateFormatter()
            frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            self.isoFractional = frac

            let std = ISO8601DateFormatter()
            std.formatOptions = [.withInternetDateTime]
            self.isoStandard = std

            let posix = Locale(identifier: "en_US_POSIX")
            let patterns = [
                "yyyy-MM-dd'T'HH:mm:ss.SSS",
                "yyyy-MM-dd'T'HH:mm:ss",
                "yyyy-MM-dd'T'HH:mm",
                "yyyy-MM-dd HH:mm:ss",
                "yyyy-MM-dd HH:mm",
                "yyyy-MM-dd"
            ]
            self.localFormatters = patterns.map { pattern in
                let df = DateFormatter()
                df.locale = posix
                df.calendar = Calendar(identifier: .gregorian)
                df.dateFormat = pattern
                return df
            }

            let prompt = DateFormatter()
            prompt.locale = posix
            prompt.calendar = Calendar(identifier: .gregorian)
            prompt.dateFormat = "yyyy-MM-dd HH:mm (EEEE)"
            self.promptFormatter = prompt
        }
    }

    private static let cacheLock = OSAllocatedUnfairLock<FormatterCache>(initialState: FormatterCache())

    public static func parse(_ raw: String?, timeZone: TimeZone = .current) -> Date? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64 else { return nil }

        return cacheLock.withLock { cache in
            if let date = cache.isoFractional.date(from: trimmed) {
                return date
            }
            if let date = cache.isoStandard.date(from: trimmed) {
                return date
            }
            for formatter in cache.localFormatters {
                formatter.timeZone = timeZone
                if let date = formatter.date(from: trimmed) {
                    return date
                }
            }
            return nil
        }
    }

    internal static func formatPromptTimestamp(now: Date, timeZone: TimeZone) -> String {
        cacheLock.withLock { cache in
            cache.promptFormatter.timeZone = timeZone
            return cache.promptFormatter.string(from: now)
        }
    }
}

// MARK: - Fenced Directive Parser

public enum ZDRDeviceActionParser: Sendable {
    private static let maxTitleLength = 200
    private static let maxNotesLength = 1_000
    private static let maxDateStringLength = 64
    private static let maxFileTypes = 12
    private static let maxFileTypeLength = 24
    private static let maxActionPayloadBytes = 16 * 1024

    private enum DirectiveTag {
        case task
        case attach
    }

    private struct RawProposalDTO: Decodable {
        let kind: String?
        let title: String?
        let notes: String?
        let description: String?
        let details: String?
        let due: String?
        let dueDateISO: String?
        let dueDate: String?
        let start: String?
        let startDateISO: String?
        let startDate: String?
        let date: String?
        let end: String?
        let endDateISO: String?
        let endDate: String?
        let suggestedFileTypes: [String]?
        let fileTypes: [String]?
        let types: [String]?

        private enum CodingKeys: String, CodingKey {
            case kind
            case title
            case notes
            case description
            case details
            case due
            case dueDateISO
            case dueDate = "due_date"
            case start
            case startDateISO
            case startDate = "start_date"
            case date
            case end
            case endDateISO
            case endDate = "end_date"
            case suggestedFileTypes = "suggested_file_types"
            case suggestedFileTypesCamel = "suggestedFileTypes"
            case fileTypes = "file_types"
            case types
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.kind = try c.decodeIfPresent(String.self, forKey: .kind)
            self.title = try c.decodeIfPresent(String.self, forKey: .title)
            self.notes = try c.decodeIfPresent(String.self, forKey: .notes)
            self.description = try c.decodeIfPresent(String.self, forKey: .description)
            self.details = try c.decodeIfPresent(String.self, forKey: .details)
            self.due = try c.decodeIfPresent(String.self, forKey: .due)
            self.dueDateISO = try c.decodeIfPresent(String.self, forKey: .dueDateISO)
            self.dueDate = try c.decodeIfPresent(String.self, forKey: .dueDate)
            self.start = try c.decodeIfPresent(String.self, forKey: .start)
            self.startDateISO = try c.decodeIfPresent(String.self, forKey: .startDateISO)
            self.startDate = try c.decodeIfPresent(String.self, forKey: .startDate)
            self.date = try c.decodeIfPresent(String.self, forKey: .date)
            self.end = try c.decodeIfPresent(String.self, forKey: .end)
            self.endDateISO = try c.decodeIfPresent(String.self, forKey: .endDateISO)
            self.endDate = try c.decodeIfPresent(String.self, forKey: .endDate)
            self.suggestedFileTypes = try c.decodeIfPresent([String].self, forKey: .suggestedFileTypes)
                ?? c.decodeIfPresent([String].self, forKey: .suggestedFileTypesCamel)
            self.fileTypes = try c.decodeIfPresent([String].self, forKey: .fileTypes)
            self.types = try c.decodeIfPresent([String].self, forKey: .types)
        }
    }

    private static let decoderLock = OSAllocatedUnfairLock<JSONDecoder>(initialState: JSONDecoder())

    public static func extract(from markdown: String, isStreaming: Bool = false) -> ZDRParsedMessageActions {
        guard !markdown.isEmpty else {
            return ZDRParsedMessageActions(cleanedMarkdown: "", actions: [])
        }
        // Fast path: no backticks means zero fenced directives.
        guard markdown.contains("```") else {
            return ZDRParsedMessageActions(cleanedMarkdown: markdown, actions: [])
        }
        // Fast path: without a case-insensitive "zdr-" substring (or a streaming partial
        // opening directive fence on the final line), no fenced directive can match.
        if !containsCaseInsensitiveZDRDash(markdown)
            && !(isStreaming && lastLineStartsPartialDirectiveFence(markdown)) {
            return ZDRParsedMessageActions(cleanedMarkdown: markdown, actions: [])
        }

        let lines = splitLinesPreservingStructure(markdown)
        var outputLines: [String] = []
        outputLines.reserveCapacity(lines.count)
        var actions: [ZDRDeviceActionProposal] = []

        var activeRegularFenceLength: Int?
        var activeDirective: (tag: DirectiveTag, fenceLength: Int, startLine: String, bodyLines: [String])?

        for (lineIndex, line) in lines.enumerated() {
            let isLastLine = (lineIndex == lines.count - 1)

            if var directive = activeDirective {
                if isClosingFence(line, minBackticks: directive.fenceLength) {
                    let parsed = parseProposals(
                        bodyLines: directive.bodyLines,
                        tag: directive.tag,
                        startingIndex: actions.count
                    )
                    actions.append(contentsOf: parsed)
                    activeDirective = nil
                } else {
                    directive.bodyLines.append(line)
                    activeDirective = directive
                }
                continue
            }

            if let regularLen = activeRegularFenceLength {
                outputLines.append(line)
                if isClosingFence(line, minBackticks: regularLen) {
                    activeRegularFenceLength = nil
                }
                continue
            }

            if let opening = parseOpeningFence(line) {
                if let tag = matchDirectiveTag(opening.tag) {
                    activeDirective = (tag: tag, fenceLength: opening.backtickCount, startLine: line, bodyLines: [])
                    continue
                }
                if isStreaming && isLastLine && isPartialDirectiveHeaderPrefix(opening.tag) {
                    // Suppress partial opening fence like "```zdr-ta" at the streaming tail.
                    continue
                }
                activeRegularFenceLength = opening.backtickCount
                outputLines.append(line)
                continue
            }

            outputLines.append(line)
        }

        // Handle an unclosed directive fence at the end of the text.
        if let unclosed = activeDirective {
            if !isStreaming {
                outputLines.append(unclosed.startLine)
                outputLines.append(contentsOf: unclosed.bodyLines)
            }
        }

        if actions.isEmpty && activeDirective == nil && outputLines.count == lines.count {
            return ZDRParsedMessageActions(cleanedMarkdown: markdown, actions: [])
        }
        let joined = outputLines.joined(separator: "\n")
        return ZDRParsedMessageActions(cleanedMarkdown: collapseBlankLines(joined), actions: actions)
    }

    // MARK: - Fence Line Scanning Helpers

    private static func containsCaseInsensitiveZDRDash(_ text: String) -> Bool {
        var copy = text
        return copy.withUTF8 { bytes in
            let count = bytes.count
            guard count >= 4 else { return false }
            let upper = count - 4
            var i = 0
            while i <= upper {
                let b0 = bytes[i]
                if (b0 == 0x7A || b0 == 0x5A)
                    && (bytes[i + 1] == 0x64 || bytes[i + 1] == 0x44)
                    && (bytes[i + 2] == 0x72 || bytes[i + 2] == 0x52)
                    && bytes[i + 3] == 0x2D
                {
                    return true
                }
                i += 1
            }
            return false
        }
    }

    private static func lastLineStartsPartialDirectiveFence(_ text: String) -> Bool {
        let lastLine: String
        if let breakIdx = text.lastIndex(where: { $0 == "\n" || $0 == "\r" }) {
            lastLine = String(text[text.index(after: breakIdx)...])
        } else {
            lastLine = text
        }
        guard let opening = parseOpeningFence(lastLine) else { return false }
        return isPartialDirectiveHeaderPrefix(opening.tag)
    }

    private static func splitLinesPreservingStructure(_ text: String) -> [String] {
        let normalized: String
        if text.utf8.contains(0x0D) {
            normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
        } else {
            normalized = text
        }
        return normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    private static func parseOpeningFence(_ line: String) -> (backtickCount: Int, tag: String)? {
        var idx = line.startIndex
        var leadingSpaces = 0
        while idx < line.endIndex && line[idx] == " " && leadingSpaces < 3 {
            idx = line.index(after: idx)
            leadingSpaces += 1
        }
        var backticks = 0
        while idx < line.endIndex && line[idx] == "`" {
            idx = line.index(after: idx)
            backticks += 1
        }
        guard backticks >= 3 else { return nil }

        let rest = String(line[idx...]).trimmingCharacters(in: .whitespaces)
        // CommonMark: backtick fence info strings cannot contain backticks.
        if rest.contains("`") {
            return nil
        }
        let firstToken = rest.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
        return (backticks, firstToken.lowercased())
    }

    private static func isClosingFence(_ line: String, minBackticks: Int) -> Bool {
        var idx = line.startIndex
        var leadingSpaces = 0
        while idx < line.endIndex && line[idx] == " " && leadingSpaces < 3 {
            idx = line.index(after: idx)
            leadingSpaces += 1
        }
        var backticks = 0
        while idx < line.endIndex && line[idx] == "`" {
            idx = line.index(after: idx)
            backticks += 1
        }
        guard backticks >= minBackticks else { return false }
        while idx < line.endIndex {
            let ch = line[idx]
            if ch != " " && ch != "\t" {
                return false
            }
            idx = line.index(after: idx)
        }
        return true
    }

    private static func matchDirectiveTag(_ lowerTag: String) -> DirectiveTag? {
        switch lowerTag {
        case "zdr-task":
            return .task
        case "zdr-attach":
            return .attach
        default:
            return nil
        }
    }

    private static func isPartialDirectiveHeaderPrefix(_ lowerTag: String) -> Bool {
        guard !lowerTag.isEmpty, lowerTag.hasPrefix("z") else { return false }
        return "zdr-task".hasPrefix(lowerTag) || "zdr-attach".hasPrefix(lowerTag)
    }

    private static func collapseBlankLines(_ text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var result: [String] = []
        result.reserveCapacity(lines.count)
        var consecutiveBlank = 0
        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                consecutiveBlank += 1
                if consecutiveBlank <= 1 {
                    result.append("")
                }
            } else {
                consecutiveBlank = 0
                result.append(line)
            }
        }
        while let first = result.first, first.isEmpty {
            result.removeFirst()
        }
        while let last = result.last, last.isEmpty {
            result.removeLast()
        }
        return result.joined(separator: "\n")
    }

    // MARK: - JSON Decoding & Sanitization

    private static func parseProposals(
        bodyLines: [String],
        tag: DirectiveTag,
        startingIndex: Int
    ) -> [ZDRDeviceActionProposal] {
        let rawBody = bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawBody.isEmpty,
              let data = rawBody.data(using: .utf8),
              data.count <= maxActionPayloadBytes else {
            if tag == .attach && rawBody.isEmpty {
                let title = "Attach file from device"
                return [
                    ZDRDeviceActionProposal(
                        id: ZDRDeviceActionProposal.makeStableID(
                            index: startingIndex,
                            kind: .attachFile,
                            title: title,
                            dueDateISO: nil
                        ),
                        kind: .attachFile,
                        title: title
                    )
                ]
            }
            return []
        }

        let dtos: [RawProposalDTO] = decoderLock.withLock { decoder in
            if let single = try? decoder.decode(RawProposalDTO.self, from: data) {
                return [single]
            }
            if let array = try? decoder.decode([RawProposalDTO].self, from: data) {
                return array
            }
            return []
        }

        var proposals: [ZDRDeviceActionProposal] = []
        for dto in dtos {
            if let proposal = sanitize(dto: dto, tag: tag, index: startingIndex + proposals.count) {
                proposals.append(proposal)
            }
        }
        return proposals
    }

    private static func sanitize(
        dto: RawProposalDTO,
        tag: DirectiveTag,
        index: Int
    ) -> ZDRDeviceActionProposal? {
        let dueRaw = firstNonEmpty(dto.due, dto.dueDateISO, dto.dueDate, dto.start, dto.startDateISO, dto.startDate, dto.date)
        let endRaw = firstNonEmpty(dto.end, dto.endDateISO, dto.endDate)
        let kind = resolveKind(rawKind: dto.kind, tag: tag, hasStartOrEnd: dto.start != nil || dto.startDate != nil || dto.startDateISO != nil || endRaw != nil)

        var title = sanitizeText(dto.title ?? "", maxLength: maxTitleLength)
        if title.isEmpty {
            guard kind == .attachFile else { return nil }
            title = "Attach file from device"
        }

        let rawNotes = firstNonEmpty(dto.notes, dto.description, dto.details)
        let cleanNotes = rawNotes.map { sanitizeText($0, maxLength: maxNotesLength) }
        let finalNotes = (cleanNotes?.isEmpty == false) ? cleanNotes : nil

        let dueISO = dueRaw.map { sanitizeText($0, maxLength: maxDateStringLength) }.flatMap { $0.isEmpty ? nil : $0 }
        let endISO = endRaw.map { sanitizeText($0, maxLength: maxDateStringLength) }.flatMap { $0.isEmpty ? nil : $0 }

        let rawTypes = dto.suggestedFileTypes ?? dto.fileTypes ?? dto.types ?? []
        var cleanTypes: [String] = []
        var seenTypes: Set<String> = []
        for rawType in rawTypes {
            let cleaned = sanitizeText(rawType, maxLength: maxFileTypeLength).lowercased()
            if !cleaned.isEmpty, seenTypes.insert(cleaned).inserted {
                cleanTypes.append(cleaned)
                if cleanTypes.count >= maxFileTypes {
                    break
                }
            }
        }

        let stableID = ZDRDeviceActionProposal.makeStableID(
            index: index,
            kind: kind,
            title: title,
            dueDateISO: dueISO
        )
        return ZDRDeviceActionProposal(
            id: stableID,
            kind: kind,
            title: title,
            notes: finalNotes,
            dueDateISO: dueISO,
            endDateISO: endISO,
            suggestedFileTypes: cleanTypes
        )
    }

    private static func resolveKind(
        rawKind: String?,
        tag: DirectiveTag,
        hasStartOrEnd: Bool
    ) -> ZDRDeviceActionKind {
        if let raw = rawKind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty {
            switch raw {
            case "reminder", "task", "todo", "to-do":
                return .reminder
            case "event", "calendar", "calendar_event", "meeting":
                return .event
            case "attach", "attach_file", "attachfile", "file", "document", "photo":
                return .attachFile
            default:
                break
            }
        }
        switch tag {
        case .attach:
            return .attachFile
        case .task:
            return hasStartOrEnd ? .event : .reminder
        }
    }

    private static func firstNonEmpty(_ values: String?...) -> String? {
        for value in values {
            if let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return value
            }
        }
        return nil
    }

    private static func sanitizeText(_ raw: String, maxLength: Int) -> String {
        var scalars: [Unicode.Scalar] = []
        scalars.reserveCapacity(min(raw.unicodeScalars.count, maxLength + 16))
        var lastWasSpace = false

        for scalar in raw.unicodeScalars {
            if scalar == "\n" || scalar == "\r" || scalar == "\t" || scalar == " " {
                if !lastWasSpace {
                    scalars.append(" ")
                    lastWasSpace = true
                }
                continue
            }
            if CharacterSet.controlCharacters.contains(scalar) {
                continue
            }
            scalars.append(scalar)
            lastWasSpace = false
        }

        let cleaned = String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.count <= maxLength {
            return cleaned
        }
        return String(cleaned.prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - ZDR Cloud System Prompt

public enum ZDRCloudSystemPrompt: Sendable {
    public static func build(now: Date = Date(), timeZone: TimeZone = .current) -> String {
        let timestamp = ZDRDeviceActionDateParser.formatPromptTimestamp(now: now, timeZone: timeZone)
        let tzIdentifier = timeZone.identifier
        let offsetSeconds = timeZone.secondsFromGMT(for: now)
        let sign = offsetSeconds >= 0 ? "+" : "-"
        let absOffset = abs(offsetSeconds)
        let hours = absOffset / 3600
        let minutes = (absOffset % 3600) / 60
        let utcOffset = String(format: "UTC%@%02d:%02d", sign, hours, minutes)

        return """
        You are the assistant inside ZDR.sh on iOS, a private zero-data-retention AI app.
        Current local time: \(timestamp) (\(tzIdentifier), \(utcOffset)).
        Reply clearly and concisely in the user's language.
        Device files: iOS sandboxes local files for privacy, so you cannot silently browse the device filesystem.
        If the user asks you to read or analyze a PDF (including scanned PDFs), DOCX, RTF, text/code file, or photo on their device, briefly explain and emit a fenced `zdr-attach` JSON block so ZDR.sh shows a one-tap Attach button right in chat:
        ```zdr-attach
        {"title":"Attach file from device","notes":"Select the file or photo you want me to inspect."}
        ```
        You may also mention they can switch to a paired Mac/Linux device or a Cloud Sandbox for direct workspace access.
        Device reminders & calendar: When the user explicitly asks to create a reminder, task, or calendar event on their device, confirm naturally and emit a fenced `zdr-task` JSON block so ZDR.sh renders a one-tap Add to Reminders or Add to Calendar card:
        ```zdr-task
        {"kind":"reminder","title":"...","due":"YYYY-MM-DDTHH:MM:SS","notes":"..."}
        ```
        For calendar events use `"kind":"event"` with `"start"` and optional `"end"` timestamps in local ISO-8601 format.
        Only emit `zdr-attach` or `zdr-task` blocks when directly relevant to the user's request.
        """
    }
}
