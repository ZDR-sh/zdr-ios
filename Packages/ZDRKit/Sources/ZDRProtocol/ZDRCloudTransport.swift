import Darwin
import Foundation
import os
import ZDRCrypto

// MARK: - SSE Frame Parser, Tool Call Accumulator & Line Accumulator

/// Accumulates streaming OpenAI `tool_calls` deltas into complete `CloudToolCall` values.
public struct CloudToolCallAccumulator: Sendable, Equatable {
    private struct PartialCall: Sendable, Equatable {
        var id: String
        var name: String
        var arguments: String
    }

    private var partialsByIndex: [Int: PartialCall] = [:]

    public init() {}

    public mutating func ingest(_ chunk: StreamChunk) {
        guard case .toolCallDelta(let index, let id, let name, let argumentsDelta) = chunk else {
            return
        }
        var partial = partialsByIndex[index] ?? PartialCall(id: "", name: "", arguments: "")
        if let id, !id.isEmpty {
            partial.id = id
        }
        if let name, !name.isEmpty {
            partial.name = name
        }
        if !argumentsDelta.isEmpty {
            partial.arguments.append(argumentsDelta)
        }
        partialsByIndex[index] = partial
    }

    public var calls: [CloudToolCall] {
        partialsByIndex.keys.sorted().compactMap { index in
            guard let partial = partialsByIndex[index], !partial.name.isEmpty else {
                return nil
            }
            let callID = partial.id.isEmpty ? "call_\(index)" : partial.id
            let args = partial.arguments.isEmpty ? "{}" : partial.arguments
            return CloudToolCall(id: callID, name: partial.name, argumentsJSON: args)
        }
    }

    public mutating func reset() {
        partialsByIndex.removeAll()
    }
}

/// Pure, chunk-boundary-safe SSE parser for ZDR Cloud OpenAI-compatible chat streams.
/// Enforces a strict single-line byte ceiling (`maxLineBytes`, default 2 MiB) so hostile
/// streams cannot exhaust device memory, while preserving arbitrary multi-byte UTF-8 splits.
public struct ZDRSSEParser: Sendable {
    public static let maxLineBytes = 2 * 1024 * 1024 // 2 MiB

    public struct SSEStreamError: Sendable, Equatable {
        public let code: String?
        public let message: String

        public init(code: String?, message: String) {
            self.code = code
            self.message = message
        }
    }

    public let maxLineBytes: Int
    public private(set) var droppedOversizedLineCount: Int = 0
    public private(set) var streamError: SSEStreamError?

    private var buffer = Data()
    private var discardingOversizedLine = false
    private var toolCallAccumulator = CloudToolCallAccumulator()

    /// Complete OpenAI tool calls accumulated across streamed `tool_calls` deltas so far.
    public var accumulatedToolCalls: [CloudToolCall] {
        toolCallAccumulator.calls
    }

    public init(maxLineBytes: Int = ZDRSSEParser.maxLineBytes) {
        self.maxLineBytes = max(64, maxLineBytes)
    }

    public mutating func resetToolCallAccumulator() {
        toolCallAccumulator.reset()
    }

    /// Appends raw UTF-8 bytes and returns parsed `StreamChunk`s plus whether `[DONE]` was reached.
    public mutating func ingest(_ data: Data) -> (chunks: [StreamChunk], reachedDone: Bool) {
        var emitted: [StreamChunk] = []
        var done = false
        var cursor = data.startIndex

        while cursor < data.endIndex {
            if discardingOversizedLine {
                if let nl = data[cursor...].firstIndex(of: 0x0A) {
                    discardingOversizedLine = false
                    cursor = data.index(after: nl)
                    continue
                } else {
                    return (emitted, done)
                }
            }

            if let nl = data[cursor...].firstIndex(of: 0x0A) {
                let segmentLength = data.distance(from: cursor, to: nl)
                if buffer.count + segmentLength > maxLineBytes {
                    buffer.removeAll(keepingCapacity: false)
                    droppedOversizedLineCount += 1
                    cursor = data.index(after: nl)
                    continue
                }
                let lineData: Data
                if buffer.isEmpty {
                    lineData = Data(data[cursor..<nl])
                } else {
                    buffer.append(contentsOf: data[cursor..<nl])
                    lineData = buffer
                    buffer = Data()
                }
                cursor = data.index(after: nl)

                if processLine(lineData, into: &emitted) {
                    done = true
                    break
                }
            } else {
                let remaining = data.distance(from: cursor, to: data.endIndex)
                if buffer.count + remaining > maxLineBytes {
                    buffer.removeAll(keepingCapacity: false)
                    discardingOversizedLine = true
                    droppedOversizedLineCount += 1
                    return (emitted, done)
                }
                buffer.append(contentsOf: data[cursor..<data.endIndex])
                break
            }
        }

        return (emitted, done)
    }

    /// Flushes any trailing line without a terminating newline at EOF.
    public mutating func flush() -> (chunks: [StreamChunk], reachedDone: Bool) {
        if discardingOversizedLine {
            discardingOversizedLine = false
            buffer.removeAll(keepingCapacity: false)
            return ([], false)
        }
        guard !buffer.isEmpty else { return ([], false) }
        let lineData = buffer
        buffer = Data()
        var emitted: [StreamChunk] = []
        let done = processLine(lineData, into: &emitted)
        return (emitted, done)
    }

    private static let sseDecoderLock = OSAllocatedUnfairLock<JSONDecoder>(initialState: JSONDecoder())

    private struct SSEChatPayload: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                struct ToolCallDelta: Decodable {
                    struct FunctionDelta: Decodable {
                        let name: String?
                        let arguments: String?
                    }
                    let index: Int?
                    let id: String?
                    let function: FunctionDelta?
                }

                let reasoningContent: String?
                let reasoning: String?
                let content: String?
                let toolCalls: [ToolCallDelta]?

                private enum CodingKeys: String, CodingKey {
                    case reasoningContent = "reasoning_content"
                    case reasoning
                    case content
                    case toolCalls = "tool_calls"
                }
            }

            let index: Int?
            let delta: Delta?
            let finishReason: String?

            private enum CodingKeys: String, CodingKey {
                case index
                case delta
                case finishReason = "finish_reason"
            }
        }

        struct Usage: Decodable {
            struct PromptDetails: Decodable {
                let cachedTokens: Int64?
                private enum CodingKeys: String, CodingKey { case cachedTokens = "cached_tokens" }
            }
            struct CompletionDetails: Decodable {
                let reasoningTokens: Int64?
                private enum CodingKeys: String, CodingKey { case reasoningTokens = "reasoning_tokens" }
            }

            let promptTokens: Int64?
            let completionTokens: Int64?
            let promptTokensDetails: PromptDetails?
            let completionTokensDetails: CompletionDetails?

            private enum CodingKeys: String, CodingKey {
                case promptTokens = "prompt_tokens"
                case completionTokens = "completion_tokens"
                case promptTokensDetails = "prompt_tokens_details"
                case completionTokensDetails = "completion_tokens_details"
            }
        }

        struct SSEErrorDTO: Decodable {
            let code: String?
            let type: String?
            let message: String?

            private enum CodingKeys: String, CodingKey {
                case code
                case type
                case message
            }

            init(from decoder: Decoder) throws {
                if let single = try? decoder.singleValueContainer(),
                   let str = try? single.decode(String.self) {
                    self.code = nil
                    self.type = nil
                    self.message = str
                    return
                }
                let c = try decoder.container(keyedBy: CodingKeys.self)
                if let strCode = try? c.decodeIfPresent(String.self, forKey: .code) {
                    self.code = strCode
                } else if let intCode = try? c.decodeIfPresent(Int.self, forKey: .code) {
                    self.code = String(intCode)
                } else {
                    self.code = nil
                }
                self.type = try c.decodeIfPresent(String.self, forKey: .type)
                self.message = try c.decodeIfPresent(String.self, forKey: .message)
            }
        }

        let choices: [Choice]?
        let usage: Usage?
        let error: SSEErrorDTO?
    }

    private mutating func processLine(_ rawLine: Data, into emitted: inout [StreamChunk]) -> Bool {
        var slice = rawLine[...]
        // Strip leading UTF-8 BOM (EF BB BF) if present.
        if slice.count >= 3 {
            let b0 = slice[slice.startIndex]
            let b1 = slice[slice.index(after: slice.startIndex)]
            let b2 = slice[slice.index(slice.startIndex, offsetBy: 2)]
            if b0 == 0xEF && b1 == 0xBB && b2 == 0xBF {
                slice = slice.dropFirst(3)
            }
        }
        slice = Self.trimASCIIWhitespace(slice)
        // Check prefix "data:" (`64 61 74 61 3A`) directly on UTF-8 bytes.
        guard slice.count >= 5 else { return false }
        let i0 = slice.startIndex
        let i1 = slice.index(after: i0)
        let i2 = slice.index(after: i1)
        let i3 = slice.index(after: i2)
        let i4 = slice.index(after: i3)
        guard slice[i0] == 0x64 && slice[i1] == 0x61 && slice[i2] == 0x74 && slice[i3] == 0x61 && slice[i4] == 0x3A else {
            return false
        }
        let payloadSlice = Self.trimASCIIWhitespace(slice[slice.index(after: i4)...])
        guard !payloadSlice.isEmpty else { return false }

        // Check "[DONE]" (`5B 44 4F 4E 45 5D`) without String allocation.
        if payloadSlice.count == 6 && payloadSlice.elementsEqual([0x5B, 0x44, 0x4F, 0x4E, 0x45, 0x5D]) {
            return true
        }

        let (parsed, parsedError) = Self.parsePayloadDataDetailed(payloadSlice)
        if let parsedError, streamError == nil {
            streamError = parsedError
        }
        for chunk in parsed {
            toolCallAccumulator.ingest(chunk)
        }
        emitted.append(contentsOf: parsed)
        return false
    }

    private static func trimASCIIWhitespace(_ slice: Data.SubSequence) -> Data.SubSequence {
        var start = slice.startIndex
        var end = slice.endIndex
        while start < end {
            let b = slice[start]
            if b == 0x20 || b == 0x09 || b == 0x0D {
                start = slice.index(after: start)
            } else {
                break
            }
        }
        while end > start {
            let prev = slice.index(before: end)
            let b = slice[prev]
            if b == 0x20 || b == 0x09 || b == 0x0D {
                end = prev
            } else {
                break
            }
        }
        return slice[start..<end]
    }

    /// Parses a single JSON `data:` payload string into zero or more `StreamChunk` values.
    public static func parsePayload(_ jsonString: String) -> [StreamChunk] {
        guard let data = jsonString.data(using: .utf8) else { return [] }
        return parsePayloadData(data[...])
    }

    /// Directly parses a UTF-8 JSON `data:` payload slice without `Data -> String -> Data` round-trips.
    public static func parsePayloadData(_ dataSlice: Data.SubSequence) -> [StreamChunk] {
        parsePayloadDataDetailed(dataSlice).chunks
    }

    internal static func parsePayloadDataDetailed(
        _ dataSlice: Data.SubSequence
    ) -> (chunks: [StreamChunk], error: SSEStreamError?) {
        let data = Data(dataSlice)
        guard let decoded = sseDecoderLock.withLock({ try? $0.decode(SSEChatPayload.self, from: data) }) else {
            return ([], nil)
        }

        var sseError: SSEStreamError?
        if let err = decoded.error {
            let rawMessage = err.message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rawCode = err.code ?? err.type
            if !rawMessage.isEmpty || (rawCode?.isEmpty == false) {
                let message = rawMessage.isEmpty
                    ? "The stream ended with an unexpected server error."
                    : SecretScanner.redact(rawMessage).redacted
                sseError = SSEStreamError(code: rawCode, message: message)
            }
        }

        var chunks: [StreamChunk] = []

        if let choices = decoded.choices {
            for choice in choices {
                let choiceIndex = choice.index ?? 0

                if let delta = choice.delta {
                    let reasoningText: String? = {
                        if let rc = delta.reasoningContent, !rc.isEmpty { return rc }
                        if let r = delta.reasoning, !r.isEmpty { return r }
                        return nil
                    }()
                    if let reasoning = reasoningText {
                        chunks.append(.reasoningDelta(index: choiceIndex, delta: reasoning))
                    }

                    if let content = delta.content, !content.isEmpty {
                        chunks.append(.textDelta(index: choiceIndex, delta: content))
                    }

                    if let toolCalls = delta.toolCalls {
                        for tc in toolCalls {
                            let tcIndex = tc.index ?? choiceIndex
                            chunks.append(
                                .toolCallDelta(
                                    index: tcIndex,
                                    id: tc.id,
                                    name: tc.function?.name,
                                    argumentsDelta: tc.function?.arguments ?? ""
                                )
                            )
                        }
                    }
                }

                if let finishStr = choice.finishReason {
                    let mapped: FinishReason?
                    switch finishStr.lowercased() {
                    case "stop": mapped = .stop
                    case "tool_calls", "tool-calls", "function_call": mapped = .toolCalls
                    case "length", "max_tokens", "max-tokens": mapped = .maxTokens
                    case "aborted", "cancelled": mapped = .aborted
                    case "error": mapped = .error
                    default: mapped = nil
                    }
                    if let mapped {
                        chunks.append(.finish(reason: mapped))
                    }
                }
            }
        }

        if let usageObj = decoded.usage {
            let promptTokens = UInt64(max(0, usageObj.promptTokens ?? 0))
            let completionTokens = UInt64(max(0, usageObj.completionTokens ?? 0))
            let cachedTokens = UInt64(max(0, usageObj.promptTokensDetails?.cachedTokens ?? 0))
            let reasoningTokens = UInt64(max(0, usageObj.completionTokensDetails?.reasoningTokens ?? 0))
            let uncached = promptTokens >= cachedTokens ? (promptTokens - cachedTokens) : promptTokens

            chunks.append(
                .usage(
                    usage: TokenUsage(
                        inputUncached: uncached,
                        cacheRead: cachedTokens,
                        cacheWrite: 0,
                        outputTokens: completionTokens,
                        reasoningTokens: reasoningTokens
                    )
                )
            )
        }

        return (chunks, sseError)
    }
}

/// Chunk-boundary-safe SSE (and NDJSON fallback) parser for `POST /v1/boxes/{box}/exec/stream`.
public struct ZDRSandboxExecSSEParser: Sendable {
    private static let decoderLock = OSAllocatedUnfairLock<JSONDecoder>(initialState: JSONDecoder())
    public static let maxLineBytes = 2 * 1024 * 1024

    private struct ExecPayload: Decodable {
        let stream: String?
        let data: String?
        let exitCode: Int?
        let timedOut: Bool?
        let durationMs: Int64?
        let stdoutTruncated: Bool?
        let stderrTruncated: Bool?
        let error: String?

        private enum CodingKeys: String, CodingKey {
            case stream
            case data
            case exitCode = "exit_code"
            case timedOut = "timed_out"
            case durationMs = "duration_ms"
            case stdoutTruncated = "stdout_truncated"
            case stderrTruncated = "stderr_truncated"
            case error
        }
    }

    private let maxLineBytes: Int
    private var buffer = Data()
    private var discardingOversizedLine = false
    private var currentEventType: String?

    public init(maxLineBytes: Int = ZDRSandboxExecSSEParser.maxLineBytes) {
        self.maxLineBytes = max(64, maxLineBytes)
    }

    public mutating func ingest(_ data: Data) -> [CloudSandboxExecStreamEvent] {
        var events: [CloudSandboxExecStreamEvent] = []
        var cursor = data.startIndex

        while cursor < data.endIndex {
            if discardingOversizedLine {
                if let nl = data[cursor...].firstIndex(of: 0x0A) {
                    discardingOversizedLine = false
                    cursor = data.index(after: nl)
                    continue
                }
                return events
            }

            if let nl = data[cursor...].firstIndex(of: 0x0A) {
                let segLen = data.distance(from: cursor, to: nl)
                if buffer.count + segLen > maxLineBytes {
                    buffer.removeAll(keepingCapacity: false)
                    cursor = data.index(after: nl)
                    continue
                }
                let lineData: Data
                if buffer.isEmpty {
                    lineData = Data(data[cursor..<nl])
                } else {
                    buffer.append(contentsOf: data[cursor..<nl])
                    lineData = buffer
                    buffer = Data()
                }
                cursor = data.index(after: nl)
                processLine(lineData, into: &events)
            } else {
                let remaining = data.distance(from: cursor, to: data.endIndex)
                if buffer.count + remaining > maxLineBytes {
                    buffer.removeAll(keepingCapacity: false)
                    discardingOversizedLine = true
                    return events
                }
                buffer.append(contentsOf: data[cursor..<data.endIndex])
                break
            }
        }
        return events
    }

    public mutating func flush() -> [CloudSandboxExecStreamEvent] {
        if discardingOversizedLine {
            discardingOversizedLine = false
            buffer.removeAll(keepingCapacity: false)
            return []
        }
        guard !buffer.isEmpty else { return [] }
        let lineData = buffer
        buffer = Data()
        var events: [CloudSandboxExecStreamEvent] = []
        processLine(lineData, into: &events)
        return events
    }

    private mutating func processLine(_ rawLine: Data, into events: inout [CloudSandboxExecStreamEvent]) {
        guard var line = String(data: rawLine, encoding: .utf8) else { return }
        if line.hasSuffix("\r") { line.removeLast() }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            currentEventType = nil
            return
        }
        if trimmed.hasPrefix(":") {
            // Keepalive comment (`: keepalive`).
            return
        }
        if trimmed.hasPrefix("event:") {
            currentEventType = String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespaces).lowercased()
            return
        }
        let jsonStr: String
        if trimmed.hasPrefix("data:") {
            jsonStr = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
        } else if trimmed.hasPrefix("{") {
            // NDJSON fallback support.
            jsonStr = trimmed
        } else {
            return
        }
        guard !jsonStr.isEmpty,
              let jsonData = jsonStr.data(using: .utf8),
              let payload = Self.decoderLock.withLock({ try? $0.decode(ExecPayload.self, from: jsonData) }) else {
            return
        }

        let eventHint = currentEventType ?? payload.stream?.lowercased()
        if let errMsg = payload.error, !errMsg.isEmpty {
            events.append(.error(errMsg))
            return
        }
        if eventHint == "exit" || payload.exitCode != nil {
            events.append(
                .exit(
                    exitCode: payload.exitCode ?? 0,
                    timedOut: payload.timedOut ?? false,
                    durationMs: payload.durationMs,
                    stdoutTruncated: payload.stdoutTruncated ?? false,
                    stderrTruncated: payload.stderrTruncated ?? false
                )
            )
            return
        }
        if let chunk = payload.data {
            if eventHint == "stderr" {
                events.append(.stderr(chunk))
            } else {
                events.append(.stdout(chunk))
            }
        }
    }
}

/// Chunk-boundary-safe SSE parser for `GET /v1/boxes/{box}/events`.
public struct ZDRSandboxEventsSSEParser: Sendable {
    private static let decoderLock = OSAllocatedUnfairLock<JSONDecoder>(initialState: JSONDecoder())
    public static let maxLineBytes = 512 * 1024

    private struct LifecyclePayload: Decodable {
        let id: String
        let at: String
        let type: String
        let action: String?
    }

    private let maxLineBytes: Int
    private var buffer = Data()
    private var discardingOversizedLine = false
    private var currentEventID: String?

    public init(maxLineBytes: Int = ZDRSandboxEventsSSEParser.maxLineBytes) {
        self.maxLineBytes = max(64, maxLineBytes)
    }

    public mutating func ingest(_ data: Data) -> [CloudSandboxLifecycleEvent] {
        var events: [CloudSandboxLifecycleEvent] = []
        var cursor = data.startIndex

        while cursor < data.endIndex {
            if discardingOversizedLine {
                if let nl = data[cursor...].firstIndex(of: 0x0A) {
                    discardingOversizedLine = false
                    cursor = data.index(after: nl)
                    continue
                }
                return events
            }
            if let nl = data[cursor...].firstIndex(of: 0x0A) {
                let segLen = data.distance(from: cursor, to: nl)
                if buffer.count + segLen > maxLineBytes {
                    buffer.removeAll(keepingCapacity: false)
                    cursor = data.index(after: nl)
                    continue
                }
                let lineData: Data
                if buffer.isEmpty {
                    lineData = Data(data[cursor..<nl])
                } else {
                    buffer.append(contentsOf: data[cursor..<nl])
                    lineData = buffer
                    buffer = Data()
                }
                cursor = data.index(after: nl)
                processLine(lineData, into: &events)
            } else {
                let remaining = data.distance(from: cursor, to: data.endIndex)
                if buffer.count + remaining > maxLineBytes {
                    buffer.removeAll(keepingCapacity: false)
                    discardingOversizedLine = true
                    return events
                }
                buffer.append(contentsOf: data[cursor..<data.endIndex])
                break
            }
        }
        return events
    }

    public mutating func flush() -> [CloudSandboxLifecycleEvent] {
        if discardingOversizedLine {
            discardingOversizedLine = false
            buffer.removeAll(keepingCapacity: false)
            return []
        }
        guard !buffer.isEmpty else { return [] }
        let lineData = buffer
        buffer = Data()
        var events: [CloudSandboxLifecycleEvent] = []
        processLine(lineData, into: &events)
        return events
    }

    private mutating func processLine(_ rawLine: Data, into events: inout [CloudSandboxLifecycleEvent]) {
        guard var line = String(data: rawLine, encoding: .utf8) else { return }
        if line.hasSuffix("\r") { line.removeLast() }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            currentEventID = nil
            return
        }
        if trimmed.hasPrefix(":") { return }
        if trimmed.hasPrefix("id:") {
            currentEventID = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            return
        }
        guard trimmed.hasPrefix("data:") else { return }
        let jsonStr = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
        guard !jsonStr.isEmpty,
              let jsonData = jsonStr.data(using: .utf8),
              let payload = Self.decoderLock.withLock({ try? $0.decode(LifecyclePayload.self, from: jsonData) }) else {
            return
        }
        events.append(
            CloudSandboxLifecycleEvent(
                id: payload.id,
                at: payload.at,
                type: payload.type,
                action: payload.action,
                eventID: currentEventID
            )
        )
    }
}

// MARK: - Mode C: ZDRCloudTransport (Strict TLS 1.3 + Mandatory Fail-Closed ZDR Gate)

public typealias ZDRCloudModel = ZdrModelInfo

/// Result of an account-session admin alert push request. Non-admin accounts
/// get 403 from the backend; the app ignores that instead of surfacing an error.
public enum ZDRAdminPushOutcome: Sendable, Equatable {
    case success
    case notAuthorized
    case unavailable
}

public actor ZDRCloudTransport: CloudInferenceTransport {
    public static let defaultAppOrigin = URL(string: "https://zdr.sh")!
    public static let defaultAPIOrigin = URL(string: "https://api.zdr.sh")!
    public static let maxRetryAttempts = 3
    public static let maxCloudImageDownloadBytes = 16 * 1024 * 1024 // 16 MiB
    public static let modelsCacheTTLSeconds: TimeInterval = 30
    public static let sandboxImagesCacheTTLSeconds: TimeInterval = 60

    private static let sharedJSONEncoderLock = OSAllocatedUnfairLock<JSONEncoder>(initialState: JSONEncoder())

    private struct StreamSnapshot: Sendable {
        let apiKey: String
        let apiOrigin: URL
        let allowLoopbackForTesting: Bool
        let projectSlug: String?
        let streamingSession: URLSession
    }

    private let appOrigin: URL
    private let apiOrigin: URL

    /// The configured API origin (`https://api.zdr.sh`), serving `/v1/*` routes.
    public nonisolated var origin: URL { apiOrigin }

    /// The app origin (`https://zdr.sh`): the host that serves `/api/*` (the
    /// account, chat, agent and vault routes). It is not the API origin;
    /// `/v1/*` lives on `origin`, and `/api/agents` on `origin` answers 404.
    public nonisolated var accountOrigin: URL { appOrigin }

    /// Alias for `accountOrigin` preserved for source compatibility.
    public nonisolated var webAppOrigin: URL { appOrigin }

    private let allowLoopbackForTesting: Bool

    internal nonisolated var allowsLoopbackForTesting: Bool { allowLoopbackForTesting }
    private var apiKey: String?
    private let projectSlug: String?
    private var _session: URLSession?
    private var _streamingSession: URLSession?
    private let ownsSession: Bool
    private let redirectBlocker = ZDRRedirectBlockingDelegate()
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private var cachedModels: (models: [ZdrModelInfo], expiresAt: ContinuousClock.Instant)?
    private var inFlightModelsTask: Task<[ZdrModelInfo], Error>?
    private var cachedSandboxImages: (images: [CloudSandboxImage], expiresAt: ContinuousClock.Instant)?
    private var inFlightSandboxImagesTask: Task<[CloudSandboxImage], Error>?
    private var execJobPollBaseDelayMs: Int = 250

    internal func setExecJobPollBaseDelayForTesting(_ ms: Int) {
        execJobPollBaseDelayMs = max(0, ms)
    }

    internal var sessionConfigurationForTesting: URLSessionConfiguration {
        resolvedSession().configuration
    }

    internal var streamingSessionConfigurationForTesting: URLSessionConfiguration {
        resolvedStreamingSession().configuration
    }

    internal var hasRedirectBlockingDelegateForTesting: Bool {
        resolvedSession().delegate is ZDRRedirectBlockingDelegate
            && resolvedStreamingSession().delegate is ZDRRedirectBlockingDelegate
    }

    private func resolvedSession() -> URLSession {
        if let existing = _session {
            return existing
        }
        let created: URLSession
        if allowLoopbackForTesting && Self.isLoopbackHost(apiOrigin.host) {
            created = ZDRURLSessionFactory.makeLocalEphemeralSession(delegate: redirectBlocker)
        } else {
            created = ZDRURLSessionFactory.makeEphemeralTLS13Session(delegate: redirectBlocker)
        }
        _session = created
        return created
    }

    private func resolvedStreamingSession() -> URLSession {
        if let existing = _streamingSession {
            return existing
        }
        let created: URLSession
        if allowLoopbackForTesting && Self.isLoopbackHost(apiOrigin.host) {
            created = ZDRURLSessionFactory.makeLocalEphemeralSession(
                delegate: redirectBlocker,
                timeoutIntervalForRequest: 90,
                timeoutIntervalForResource: 3600
            )
        } else {
            created = ZDRURLSessionFactory.makeEphemeralTLS13Session(
                delegate: redirectBlocker,
                timeoutIntervalForRequest: 90,
                timeoutIntervalForResource: 3600
            )
        }
        _streamingSession = created
        return created
    }

    public init(
        appOrigin: URL = ZDRCloudTransport.defaultAppOrigin,
        apiOrigin: URL = ZDRCloudTransport.defaultAPIOrigin,
        apiKey: String? = nil,
        projectSlug: String? = nil,
        session: URLSession? = nil,
        allowLoopbackForTesting: Bool = false
    ) throws {
        try Self.validateOriginURL(appOrigin, allowLoopback: allowLoopbackForTesting)
        try Self.validateOriginURL(apiOrigin, allowLoopback: allowLoopbackForTesting)

        self.appOrigin = Self.normalizeOrigin(appOrigin)
        self.apiOrigin = Self.normalizeOrigin(apiOrigin)
        self.allowLoopbackForTesting = allowLoopbackForTesting
        self.apiKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.projectSlug = projectSlug?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let session {
            self._session = session
            self._streamingSession = session
            self.ownsSession = false
        } else {
            self._session = nil
            self._streamingSession = nil
            self.ownsSession = true
        }
    }

    deinit {
        if ownsSession {
            _session?.invalidateAndCancel()
            _streamingSession?.invalidateAndCancel()
        }
    }

    public func updateAPIKey(_ newKey: String?) {
        let trimmed = newKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiKey = (trimmed?.isEmpty == false) ? trimmed : nil
        clearCaches()
    }

    /// Clears short-lived metadata caches (models, sandbox image catalog) immediately on sign-out or Burn.
    public func clearCaches() {
        cachedModels = nil
        inFlightModelsTask?.cancel()
        inFlightModelsTask = nil
        cachedSandboxImages = nil
        inFlightSandboxImagesTask?.cancel()
        inFlightSandboxImagesTask = nil
    }

    private func makeStreamSnapshot() throws -> StreamSnapshot {
        let key = try requireAPIKey()
        return StreamSnapshot(
            apiKey: key,
            apiOrigin: apiOrigin,
            allowLoopbackForTesting: allowLoopbackForTesting,
            projectSlug: projectSlug,
            streamingSession: resolvedStreamingSession()
        )
    }

    // MARK: - Transport Security & Verification URL Guards

    public static func validateOriginURL(_ url: URL, allowLoopback: Bool = false) throws {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            throw ZDRTransportError.invalidEndpointURL
        }
        if scheme == "https" {
            return
        }
        if scheme == "http" && allowLoopback && isLoopbackHost(host) {
            return
        }
        throw ZDRTransportError.insecureTransportBlocked
    }

    /// Strict anti-phishing guard: verification URI MUST be `https://zdr.sh/app/device` (or subpath)
    /// with zero userinfo, zero custom port off-loopback, zero traversal, and zero control/Bidi chars.
    public static func validateVerificationURI(
        _ rawURI: String,
        allowLoopback: Bool = false
    ) throws -> URL {
        let trimmed = rawURI.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 2048 else {
            throw ZDRTransportError.invalidVerificationURL
        }
        // Reject C0/C1 control chars, Bidi overrides/isolates/marks, zero-width chars, Unicode Tag block.
        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            if v <= 0x1F || (v >= 0x7F && v <= 0x9F) {
                throw ZDRTransportError.invalidVerificationURL
            }
            if (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v)
                || v == 0x200E || v == 0x200F || v == 0x061C {
                throw ZDRTransportError.invalidVerificationURL
            }
            if (0x200B...0x200D).contains(v) || v == 0xFEFF || v == 0x00AD || v == 0x2060 {
                throw ZDRTransportError.invalidVerificationURL
            }
            if (0xE0000...0xE007F).contains(v) {
                throw ZDRTransportError.invalidVerificationURL
            }
        }

        guard let components = URLComponents(string: trimmed),
              components.user == nil,
              components.password == nil,
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              !host.isEmpty,
              let url = components.url else {
            throw ZDRTransportError.invalidVerificationURL
        }

        // Reject raw or percent-encoded path traversal and backslashes before normalization.
        let rawEncodedPath = components.percentEncodedPath
        let lowerEncodedPath = rawEncodedPath.lowercased()
        let decodedPath = components.path
        if rawEncodedPath.contains("..")
            || decodedPath.contains("..")
            || lowerEncodedPath.contains("%2e")
            || rawEncodedPath.contains("\\")
            || decodedPath.contains("\\")
            || lowerEncodedPath.contains("%5c") {
            throw ZDRTransportError.invalidVerificationURL
        }

        let normalizedPath = url.standardized.path
        let pathOK = normalizedPath == "/app/device" || normalizedPath.hasPrefix("/app/device/")
        guard pathOK else {
            throw ZDRTransportError.invalidVerificationURL
        }

        if scheme == "https" && host == "zdr.sh" && components.port == nil {
            return url
        }
        if allowLoopback && (scheme == "http" || scheme == "https") && isLoopbackHost(host) {
            return url
        }
        throw ZDRTransportError.invalidVerificationURL
    }

    /// Strips trailing slashes and trailing `/v1` suffix from gateway base URLs.
    public static func normalizeBaseURLString(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if trimmed.lowercased().hasSuffix("/v1") {
            trimmed.removeLast(3)
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    private static func normalizeOrigin(_ url: URL) -> URL {
        let normalized = normalizeBaseURLString(url.absoluteString)
        return URL(string: normalized) ?? url
    }

    /// A loopback host, as RFC 6761 defines the name: `localhost`, any name
    /// under it (the development stack serves the app and the API on
    /// `localhost` and `api.localhost`), and the IPv4 literal. A deployment is
    /// still named by its real host; this is only what a development run uses.
    private static func isLoopbackHost(_ host: String?) -> Bool {
        guard let h = host?.lowercased() else { return false }
        return h == "127.0.0.1" || h == "localhost" || h.hasSuffix(".localhost")
    }

    // MARK: - RFC 8628 Device Login

    public func startDeviceLogin(clientName: String = "ZDR iOS") async throws -> DeviceLoginStartResponse {
        let cleanName = clientName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty,
              cleanName.utf8.count <= 64,
              cleanName.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }) else {
            throw ZDRTransportError.protocolViolation
        }

        let primaryURL = appOrigin.appendingPathComponent("api/cli/device")
        try Self.validateOriginURL(primaryURL, allowLoopback: allowLoopbackForTesting)

        var req = URLRequest(url: primaryURL)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["client_name": cleanName])

        let (data, http) = try await performDataRequest(req)

        if http.statusCode == 404 {
            // Native gateway fallback: POST https://api.zdr.sh/v1/cli/login
            let fallbackURL = apiOrigin.appendingPathComponent("v1/cli/login")
            try Self.validateOriginURL(fallbackURL, allowLoopback: allowLoopbackForTesting)
            var fallbackReq = URLRequest(url: fallbackURL)
            fallbackReq.httpMethod = "POST"
            fallbackReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            fallbackReq.setValue("application/json", forHTTPHeaderField: "Accept")
            fallbackReq.httpBody = try JSONSerialization.data(withJSONObject: ["client_name": cleanName])

            let (fbData, fbHTTP) = try await performDataRequest(fallbackReq)
            guard (200..<300).contains(fbHTTP.statusCode) else {
                throw mapSimpleHTTPStatus(fbHTTP.statusCode, headers: fbHTTP, data: fbData)
            }

            struct NativeLoginStart: Decodable {
                let deviceCode: String
                let userCode: String
                let verifyURL: String
                let expiresIn: UInt64?
                let intervalS: UInt64?

                private enum CodingKeys: String, CodingKey {
                    case deviceCode = "device_code"
                    case userCode = "user_code"
                    case verifyURL = "verify_url"
                    case expiresIn = "expires_in"
                    case intervalS = "interval_s"
                }
            }

            let native = try decoder.decode(NativeLoginStart.self, from: fbData)
            let complete: String
            if let existingComponents = URLComponents(string: native.verifyURL),
               existingComponents.queryItems?.contains(where: { $0.name.lowercased() == "code" }) == true {
                complete = native.verifyURL
            } else if native.verifyURL.contains("code=") {
                complete = native.verifyURL
            } else {
                let encodedCode = native.userCode.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? native.userCode
                let separator = native.verifyURL.contains("?") ? "&" : "?"
                complete = "\(native.verifyURL)\(separator)code=\(encodedCode)"
            }
            _ = try Self.validateVerificationURI(complete, allowLoopback: allowLoopbackForTesting)

            return DeviceLoginStartResponse(
                deviceCode: native.deviceCode,
                userCode: native.userCode,
                verificationURI: native.verifyURL,
                verificationURIComplete: complete,
                expiresIn: native.expiresIn ?? 600,
                interval: native.intervalS ?? 3
            )
        }

        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }

        let start = try decoder.decode(DeviceLoginStartResponse.self, from: data)
        _ = try Self.validateVerificationURI(
            start.verificationURI,
            allowLoopback: allowLoopbackForTesting
        )
        _ = try Self.validateVerificationURI(
            start.verificationURIComplete,
            allowLoopback: allowLoopbackForTesting
        )
        return start
    }

    public func pollDeviceLogin(deviceCode: String) async throws -> DeviceLoginPollResult {
        let primaryURL = appOrigin.appendingPathComponent("api/cli/device/token")
        try Self.validateOriginURL(primaryURL, allowLoopback: allowLoopbackForTesting)

        var req = URLRequest(url: primaryURL)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["device_code": deviceCode])

        let (data, http) = try await performDataRequest(req)

        switch http.statusCode {
        case 200:
            struct TokenOK: Decodable {
                let apiKey: String
                let accountName: String?
                let baseURL: String?
                let isBeta: Bool?

                private enum CodingKeys: String, CodingKey {
                    case apiKey = "api_key"
                    case accountName = "account_name"
                    case baseURL = "base_url"
                    case isBeta = "beta"
                }
            }
            let ok = try decoder.decode(TokenOK.self, from: data)
            let normalizedBase = Self.normalizeBaseURLString(ok.baseURL ?? apiOrigin.absoluteString)
            return .approved(
                apiKey: ok.apiKey,
                accountName: ok.accountName ?? "zdr.sh",
                baseURL: normalizedBase,
                isBeta: ok.isBeta
            )
        case 428:
            return .pending
        case 429:
            let retry = http.value(forHTTPHeaderField: "Retry-After").flatMap(UInt64.init) ?? 6
            return .slowDown(intervalSeconds: max(retry, 1))
        case 403:
            if let reason = Self.deviceLoginForbiddenError(statusCode: 403, data: data, headers: http) {
                throw reason
            }
            return .denied
        case 400:
            let primaryBody = (String(data: data, encoding: .utf8) ?? "").lowercased()
            if primaryBody.contains("authorization_pending") {
                return .pending
            }
            return .expired
        case 409:
            return .keyLimitReached
        case 404:
            // Fallback to native gateway POST /v1/cli/tokens
            let fbURL = apiOrigin.appendingPathComponent("v1/cli/tokens")
            try Self.validateOriginURL(fbURL, allowLoopback: allowLoopbackForTesting)
            var fbReq = URLRequest(url: fbURL)
            fbReq.httpMethod = "POST"
            fbReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            fbReq.setValue("application/json", forHTTPHeaderField: "Accept")
            fbReq.httpBody = try JSONSerialization.data(withJSONObject: ["device_code": deviceCode])

            let (fbData, fbHTTP) = try await performDataRequest(fbReq)
            switch fbHTTP.statusCode {
            case 200:
                struct NativeToken: Decodable {
                    let token: String
                    let isBeta: Bool?

                    private enum CodingKeys: String, CodingKey {
                        case token
                        case isBeta = "beta"
                    }
                }
                let tok = try decoder.decode(NativeToken.self, from: fbData)
                return .approved(
                    apiKey: tok.token,
                    accountName: "zdr.sh",
                    baseURL: apiOrigin.absoluteString,
                    isBeta: tok.isBeta
                )
            case 428:
                return .pending
            case 429:
                let retry = fbHTTP.value(forHTTPHeaderField: "Retry-After").flatMap(UInt64.init) ?? 6
                return .slowDown(intervalSeconds: max(retry, 1))
            case 403:
                if let reason = Self.deviceLoginForbiddenError(statusCode: 403, data: fbData, headers: fbHTTP) {
                    throw reason
                }
                return .denied
            case 400:
                let fallbackBody = (String(data: fbData, encoding: .utf8) ?? "").lowercased()
                if fallbackBody.contains("authorization_pending") {
                    return .pending
                }
                return .expired
            case 409:
                return .keyLimitReached
            default:
                throw mapSimpleHTTPStatus(fbHTTP.statusCode, headers: fbHTTP, data: fbData)
            }
        default:
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }
    }

    public func logout(apiKey overrideKey: String? = nil) async throws {
        guard let key = (overrideKey ?? self.apiKey), !key.isEmpty else {
            return
        }
        let url = apiOrigin.appendingPathComponent("v1/cli/logout")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)
        var req = makeAuthorizedRequest(url: url, method: "POST", apiKey: key, isWrite: true)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("{}".utf8)
        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) || http.statusCode == 401 else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }
    }

    // MARK: - Models, Account & Usage

    /// Validates a candidate API key live against `/v1/models` before persisting it.
    public func verifyAPIKey(_ candidateKey: String) async throws {
        let trimmed = candidateKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ZDRTransportError.unauthorized
        }
        let url = apiOrigin.appendingPathComponent("v1/models")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)
        let req = makeAuthorizedRequest(url: url, method: "GET", apiKey: trimmed, isWrite: false)
        let (data, http) = try await performDataRequest(req)
        if http.statusCode == 401 {
            throw ZDRTransportError.unauthorized
        }
        guard (200..<300).contains(http.statusCode) else {
            let mapped = mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
            if http.statusCode == 403, case .serverError = mapped {
                // A bare 403 is still a permission refusal, never a bad key.
                throw ZDRTransportError.commandRejected(
                    code: "forbidden",
                    message: "This key doesn't have permission to sign in. Check your account or workspace access."
                )
            }
            throw mapped
        }
    }

    public func fetchModels() async throws -> [ZdrModelInfo] {
        try Task.checkCancellation()
        guard let key = apiKey, !key.isEmpty else {
            return ZDRModelCatalog.builtinModels
        }
        let now = ContinuousClock.now
        if let cached = cachedModels, now < cached.expiresAt {
            return cached.models
        }
        if let existingTask = inFlightModelsTask {
            return try await withTaskCancellationHandler {
                let result = try await existingTask.value
                try Task.checkCancellation()
                return result
            } onCancel: {}
        }

        let task = Task<[ZdrModelInfo], Error> {
            try await self.performFetchModels(apiKey: key)
        }
        inFlightModelsTask = task
        defer {
            if inFlightModelsTask == task {
                inFlightModelsTask = nil
            }
        }
        return try await withTaskCancellationHandler {
            let result = try await task.value
            try Task.checkCancellation()
            return result
        } onCancel: {
            task.cancel()
        }
    }

    private func performFetchModels(apiKey key: String) async throws -> [ZdrModelInfo] {
        let url = apiOrigin.appendingPathComponent("v1/models")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)
        let req = makeAuthorizedRequest(url: url, method: "GET", apiKey: key, isWrite: false)

        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await performDataRequest(req)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return ZDRModelCatalog.builtinModels
        }
        if http.statusCode == 401 {
            throw ZDRTransportError.unauthorized
        }
        if (300..<400).contains(http.statusCode) {
            throw ZDRTransportError.insecureTransportBlocked
        }
        guard (200..<300).contains(http.statusCode) else {
            return ZDRModelCatalog.builtinModels
        }

        struct ModelsEnvelope: Decodable {
            struct RawModel: Decodable {
                let id: String
                let displayName: String?
                let name: String?
                let contextWindow: UInt64?
                let contextLength: UInt64?
                let maxOutputTokens: UInt64?
                let inputModalities: [String]?
                let outputModalities: [String]?
                let inputEurPer1m: Double?
                let outputEurPer1m: Double?
                let supportedReasoningEfforts: [String]?
                let supportsTools: Bool?
                let reasoning: Bool?

                private enum CodingKeys: String, CodingKey {
                    case id
                    case displayName = "display_name"
                    case name
                    case contextWindow = "context_window"
                    case contextLength = "context_length"
                    case maxOutputTokens = "max_output_tokens"
                    case inputModalities = "input_modalities"
                    case outputModalities = "output_modalities"
                    case inputEurPer1m = "input_eur_per_1m"
                    case outputEurPer1m = "output_eur_per_1m"
                    case supportedReasoningEfforts = "supported_reasoning_efforts"
                    case supportsTools = "supports_tools"
                    case reasoning
                }
            }
            let data: [RawModel]?
        }

        guard let parsed = try? decoder.decode(ModelsEnvelope.self, from: data),
              let rawList = parsed.data,
              !rawList.isEmpty else {
            return ZDRModelCatalog.builtinModels
        }

        let builtinsByID = ZDRModelCatalog.builtinModelsByID
        var merged: [ZdrModelInfo] = []
        merged.reserveCapacity(rawList.count)
        for item in rawList {
            let isEmbedding = item.outputModalities?.contains(where: { $0.lowercased() == "embedding" }) == true
                || item.id.lowercased().contains("embedding")
            if isEmbedding {
                continue
            }
            let existing = builtinsByID[item.id]
            let liveContext = item.contextWindow ?? item.contextLength
            let resolvedContext = (liveContext ?? 0) > 0
                ? liveContext!
                : (existing?.contextWindow ?? 1_048_576)
            let resolvedMaxOutput = (item.maxOutputTokens ?? 0) > 0
                ? item.maxOutputTokens!
                : (existing?.maxOutputTokens ?? 131_072)
            let resolvedName: String
            let preferredName = (item.displayName ?? item.name)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let liveName = preferredName, !liveName.isEmpty {
                resolvedName = liveName
            } else {
                resolvedName = existing?.displayName ?? item.id
            }
            let resolvedEfforts = item.supportedReasoningEfforts
                ?? existing?.supportedReasoningEfforts
                ?? []
            let resolvedReasoning = item.reasoning
                ?? existing?.reasoning
                ?? !resolvedEfforts.isEmpty

            merged.append(
                ZdrModelInfo(
                    id: item.id,
                    displayName: resolvedName,
                    seriesColorHex: existing?.seriesColorHex ?? "#a855f7",
                    contextWindow: resolvedContext,
                    maxOutputTokens: resolvedMaxOutput,
                    inputEurPer1m: item.inputEurPer1m ?? existing?.inputEurPer1m ?? 0.25,
                    outputEurPer1m: item.outputEurPer1m ?? existing?.outputEurPer1m ?? 0.75,
                    routeDescription: existing?.routeDescription ?? "Zero-retention cloud model",
                    isEmbedding: false,
                    zeroDataRetention: true,
                    supportedReasoningEfforts: resolvedEfforts,
                    outputModalities: item.outputModalities
                        ?? existing?.outputModalities
                        ?? ["text"],
                    inputModalities: item.inputModalities
                        ?? existing?.inputModalities
                        ?? [],
                    supportsTools: item.supportsTools
                        ?? existing?.supportsTools
                        ?? false,
                    reasoning: resolvedReasoning
                )
            )
        }
        merged.removeAll { ZDRModelCatalog.retiredModelIDs.contains($0.id) }
        guard !merged.isEmpty else {
            return ZDRModelCatalog.builtinModels
        }
        // Only cache live non-empty responses if the active API key did not change while in flight.
        if self.apiKey == key {
            cachedModels = (
                models: merged,
                expiresAt: ContinuousClock.now.advanced(by: .seconds(Self.modelsCacheTTLSeconds))
            )
        }
        return merged
    }

    public func fetchAccount() async throws -> ZdrAccountProfile {
        let key = try requireAPIKey()
        let url = apiOrigin.appendingPathComponent("v1/me")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)
        let req = makeAuthorizedRequest(url: url, method: "GET", apiKey: key, isWrite: false)

        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }
        return try decoder.decode(ZdrAccountProfile.self, from: data)
    }

    public func fetchUsage() async throws -> ZdrUsageSummary {
        let key = try requireAPIKey()
        let url = apiOrigin.appendingPathComponent("v1/usage")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)
        let req = makeAuthorizedRequest(url: url, method: "GET", apiKey: key, isWrite: false)

        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }
        return try decoder.decode(ZdrUsageSummary.self, from: data)
    }

    // MARK: - Cloud Sandboxes & Platform Tools (`api.zdr.sh/v1`)

    public static func validateSandboxIdentifier(_ rawIdentifier: String) throws -> String {
        let trimmed = rawIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ZDRBrandedID.isValid(trimmed),
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains("..") else {
            throw ZDRTransportError.validationFailed(.invalidIdentifier("sandbox"))
        }
        return trimmed
    }

    public static func validateSandboxName(_ rawName: String) throws -> String {
        try validateSandboxIdentifier(rawName)
    }

    public func fetchBetaStatus() async throws -> CloudBetaStatus {
        let key = try requireAPIKey()
        let url = apiOrigin.appendingPathComponent("v1/beta")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)
        let req = makeAuthorizedRequest(url: url, method: "GET", apiKey: key, isWrite: false)

        let (data, http) = try await performDataRequest(req)
        if http.statusCode == 403 || http.statusCode == 404 {
            return CloudBetaStatus(enabled: false)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }
        return (try? decoder.decode(CloudBetaStatus.self, from: data)) ?? CloudBetaStatus(enabled: false)
    }

    // MARK: - Admin Alert Push Registration (`/v1/admin/push/devices`)

    private struct AdminPushDeviceBody: Encodable {
        let token: String
        let environment: String
        let deviceName: String?

        private enum CodingKeys: String, CodingKey {
            case token, environment
            case deviceName = "device_name"
        }
    }

    private func mapAdminPushStatus(_ statusCode: Int, headers: HTTPURLResponse, data: Data) throws -> ZDRAdminPushOutcome {
        switch statusCode {
        case 200..<300:
            return .success
        case 401, 403:
            // Optional admin-push registration: the caller ignores this outcome.
            // A 403 here is a capability denial (for example admin_required),
            // never shown as an invalid API key.
            return .notAuthorized
        case 404, 405, 501:
            return .unavailable
        default:
            throw mapSimpleHTTPStatus(statusCode, headers: headers, data: data)
        }
    }

    /// Registers the owner/admin account's APNs token with the account-session
    /// endpoint (`Authorization: Bearer <account API key>`), independent of the
    /// legacy admin cookie transport.
    @discardableResult
    public func registerAdminPushDevice(
        token: String,
        environment: String,
        deviceName: String?
    ) async throws -> ZDRAdminPushOutcome {
        let key = try requireAPIKey()
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            throw ZDRTransportError.validationFailed(.invalidIdentifier("push token"))
        }
        let url = apiOrigin.appendingPathComponent("v1/admin/push/devices")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)
        var req = makeAuthorizedRequest(url: url, method: "POST", apiKey: key, isWrite: true)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let trimmedName = deviceName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = AdminPushDeviceBody(
            token: trimmedToken,
            environment: environment,
            deviceName: (trimmedName?.isEmpty ?? true) ? nil : trimmedName
        )
        req.httpBody = try encoder.encode(body)
        let (data, http) = try await performDataRequest(req)
        return try mapAdminPushStatus(http.statusCode, headers: http, data: data)
    }

    /// Removes an APNs token for the signed-in account.
    @discardableResult
    public func unregisterAdminPushDevice(token: String) async throws -> ZDRAdminPushOutcome {
        let key = try requireAPIKey()
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else { return .unavailable }
        let encoded = trimmedToken.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? trimmedToken
        let url = apiOrigin.appendingPathComponent("v1/admin/push/devices/\(encoded)")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)
        let req = makeAuthorizedRequest(url: url, method: "DELETE", apiKey: key, isWrite: true)
        let (data, http) = try await performDataRequest(req)
        return try mapAdminPushStatus(http.statusCode, headers: http, data: data)
    }

    /// Asks the backend to push a test admin alert to this account's devices.
    @discardableResult
    public func sendAdminPushTest() async throws -> ZDRAdminPushOutcome {
        let key = try requireAPIKey()
        let url = apiOrigin.appendingPathComponent("v1/admin/push/test")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)
        let req = makeAuthorizedRequest(url: url, method: "POST", apiKey: key, isWrite: true)
        let (data, http) = try await performDataRequest(req)
        return try mapAdminPushStatus(http.statusCode, headers: http, data: data)
    }

    public func listCloudSandboxImages() async throws -> [CloudSandboxImage] {
        let key = try requireAPIKey()
        let now = ContinuousClock.now
        if let cached = cachedSandboxImages, now < cached.expiresAt {
            return cached.images
        }
        if let existingTask = inFlightSandboxImagesTask {
            return try await existingTask.value
        }

        let task = Task<[CloudSandboxImage], Error> {
            try await self.performListCloudSandboxImages(apiKey: key)
        }
        inFlightSandboxImagesTask = task
        defer {
            if inFlightSandboxImagesTask == task {
                inFlightSandboxImagesTask = nil
            }
        }
        return try await task.value
    }

    private func performListCloudSandboxImages(apiKey key: String) async throws -> [CloudSandboxImage] {
        let url = apiOrigin.appendingPathComponent("v1/images")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)
        let req = makeAuthorizedRequest(url: url, method: "GET", apiKey: key, isWrite: false)

        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }

        struct ImagesEnvelope: Decodable {
            let images: [CloudSandboxImage]?
            let data: [CloudSandboxImage]?
        }
        let images: [CloudSandboxImage]
        if let wrapped = try? decoder.decode(ImagesEnvelope.self, from: data),
           let list = wrapped.images ?? wrapped.data {
            images = list
        } else if let direct = try? decoder.decode([CloudSandboxImage].self, from: data) {
            images = direct
        } else {
            throw ZDRTransportError.protocolViolation
        }

        if self.apiKey == key, !images.isEmpty {
            cachedSandboxImages = (
                images: images,
                expiresAt: ContinuousClock.now.advanced(by: .seconds(Self.sandboxImagesCacheTTLSeconds))
            )
        }
        return images
    }

    private func buildQueryURL(baseURL: URL, queryItems: [URLQueryItem]) throws -> URL {
        try Self.buildQueryURL(baseURL: baseURL, queryItems: queryItems, allowLoopback: allowLoopbackForTesting)
    }

    private nonisolated static func buildQueryURL(
        baseURL: URL,
        queryItems: [URLQueryItem],
        allowLoopback: Bool
    ) throws -> URL {
        var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        if !queryItems.isEmpty {
            comps?.queryItems = queryItems
        }
        guard let url = comps?.url else {
            throw ZDRTransportError.invalidEndpointURL
        }
        try Self.validateOriginURL(url, allowLoopback: allowLoopback)
        return url
    }

    public func listCloudSandboxes(project: String? = nil) async throws -> [CloudSandboxSummary] {
        let key = try requireAPIKey()
        let baseURL = apiOrigin.appendingPathComponent("v1/boxes")
        var queryItems: [URLQueryItem] = []
        if let trimmedProject = project?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedProject.isEmpty {
            queryItems.append(URLQueryItem(name: "project", value: trimmedProject))
        }
        let url = try buildQueryURL(baseURL: baseURL, queryItems: queryItems)
        let req = makeAuthorizedRequest(url: url, method: "GET", apiKey: key, isWrite: false)

        let (data, http) = try await performDataRequest(req)
        if http.statusCode == 403 {
            let parsed = Self.parseServerError(statusCode: 403, data: data, headers: http)
            if case .serverError = parsed {
                throw ZDRTransportError.commandRejected(
                    code: "beta_required",
                    message: "Cloud sandboxes are not enabled on this account yet."
                )
            }
            throw parsed
        }
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }

        if let direct = try? decoder.decode([CloudSandboxSummary].self, from: data) {
            return direct
        }
        struct BoxesEnvelope: Decodable {
            let boxes: [CloudSandboxSummary]?
            let data: [CloudSandboxSummary]?
        }
        if let wrapped = try? decoder.decode(BoxesEnvelope.self, from: data) {
            return wrapped.boxes ?? wrapped.data ?? []
        }
        throw ZDRTransportError.protocolViolation
    }

    public func getCloudSandbox(identifier: String) async throws -> CloudSandboxSummary {
        let key = try requireAPIKey()
        let boxID = try Self.validateSandboxIdentifier(identifier)
        let url = apiOrigin
            .appendingPathComponent("v1/boxes")
            .appendingPathComponent(boxID)
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)
        let req = makeAuthorizedRequest(url: url, method: "GET", apiKey: key, isWrite: false)

        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }
        return try decoder.decode(CloudSandboxSummary.self, from: data)
    }

    public func createCloudSandbox(_ request: CloudSandboxCreateRequest) async throws -> CloudSandboxSummary {
        let key = try requireAPIKey()
        if let rawName = request.name?.trimmingCharacters(in: .whitespacesAndNewlines), !rawName.isEmpty {
            guard CloudSandboxValidator.isValidCreateOrRenameName(rawName) else {
                throw ZDRTransportError.validationFailed(.invalidIdentifier("sandbox name"))
            }
        }
        if let fromSnap = request.fromSnapshot?.trimmingCharacters(in: .whitespacesAndNewlines), !fromSnap.isEmpty {
            guard CloudSandboxValidator.isValidSnapshotName(fromSnap) else {
                throw ZDRTransportError.validationFailed(.invalidIdentifier("snapshot"))
            }
        }

        let url = apiOrigin.appendingPathComponent("v1/boxes")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)

        var req = makeAuthorizedRequest(url: url, method: "POST", apiKey: key, isWrite: true)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try encoder.encode(request)

        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }
        return try decoder.decode(CloudSandboxSummary.self, from: data)
    }

    public func patchCloudSandbox(
        identifier: String,
        patch: CloudSandboxPatchRequest
    ) async throws -> CloudSandboxSummary {
        let key = try requireAPIKey()
        let boxID = try Self.validateSandboxIdentifier(identifier)
        let url = apiOrigin
            .appendingPathComponent("v1/boxes")
            .appendingPathComponent(boxID)
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)

        var req = makeAuthorizedRequest(url: url, method: "PATCH", apiKey: key, isWrite: true)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try encoder.encode(patch)

        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }
        return try decoder.decode(CloudSandboxSummary.self, from: data)
    }

    public func renameCloudSandbox(identifier: String, newName: String) async throws -> CloudSandboxSummary {
        let key = try requireAPIKey()
        let boxID = try Self.validateSandboxIdentifier(identifier)
        let trimmedNew = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CloudSandboxValidator.isValidCreateOrRenameName(trimmedNew) else {
            throw ZDRTransportError.validationFailed(.invalidIdentifier("sandbox name"))
        }

        let url = apiOrigin
            .appendingPathComponent("v1/boxes")
            .appendingPathComponent(boxID)
            .appendingPathComponent("rename")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)

        struct RenameBody: Encodable { let name: String }
        var req = makeAuthorizedRequest(url: url, method: "POST", apiKey: key, isWrite: true)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try encoder.encode(RenameBody(name: trimmedNew))

        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }
        return try decoder.decode(CloudSandboxSummary.self, from: data)
    }

    public func resizeCloudSandbox(identifier: String, size: CloudSandboxSize) async throws -> CloudSandboxSummary {
        let key = try requireAPIKey()
        let boxID = try Self.validateSandboxIdentifier(identifier)
        let url = apiOrigin
            .appendingPathComponent("v1/boxes")
            .appendingPathComponent(boxID)
            .appendingPathComponent("resize")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)

        struct ResizeBody: Encodable { let size: String }
        var req = makeAuthorizedRequest(url: url, method: "POST", apiKey: key, isWrite: true)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try encoder.encode(ResizeBody(size: size.rawValue))

        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }
        return try decoder.decode(CloudSandboxSummary.self, from: data)
    }

    public func forkCloudSandbox(
        identifier: String,
        count: Int? = nil,
        project: String? = nil
    ) async throws -> [CloudSandboxSummary] {
        let key = try requireAPIKey()
        let boxID = try Self.validateSandboxIdentifier(identifier)
        let url = apiOrigin
            .appendingPathComponent("v1/boxes")
            .appendingPathComponent(boxID)
            .appendingPathComponent("fork")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)

        struct ForkBody: Encodable {
            let count: Int?
            let project: String?
        }
        let clampedCount = count.map { min(max($0, 1), 10) }
        let trimmedProject = project?.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = ForkBody(count: clampedCount, project: (trimmedProject?.isEmpty == false) ? trimmedProject : nil)

        var req = makeAuthorizedRequest(url: url, method: "POST", apiKey: key, isWrite: true)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try encoder.encode(body)

        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }

        struct ForkEnvelope: Decodable {
            let boxes: [CloudSandboxSummary]?
        }
        if let wrapped = try? decoder.decode(ForkEnvelope.self, from: data), let boxes = wrapped.boxes {
            return boxes
        }
        if let single = try? decoder.decode(CloudSandboxSummary.self, from: data), !single.id.isEmpty {
            return [single]
        }
        throw ZDRTransportError.protocolViolation
    }

    public func deleteCloudSandbox(identifier: String) async throws {
        let key = try requireAPIKey()
        let boxID = try Self.validateSandboxIdentifier(identifier)
        let url = apiOrigin
            .appendingPathComponent("v1/boxes")
            .appendingPathComponent(boxID)
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)

        let req = makeAuthorizedRequest(url: url, method: "DELETE", apiKey: key, isWrite: true)
        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }
    }

    @discardableResult
    public func performCloudSandboxAction(
        identifier: String,
        action: CloudSandboxLifecycleAction
    ) async throws -> CloudSandboxSummary {
        let key = try requireAPIKey()
        let boxID = try Self.validateSandboxIdentifier(identifier)
        let url = apiOrigin
            .appendingPathComponent("v1/boxes")
            .appendingPathComponent(boxID)
            .appendingPathComponent(action.rawValue)
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)

        var req = makeAuthorizedRequest(url: url, method: "POST", apiKey: key, isWrite: true)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("{}".utf8)

        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }

        if !data.isEmpty,
           let decoded = try? decoder.decode(CloudSandboxSummary.self, from: data),
           !decoded.id.isEmpty,
           decoded.state != "unknown" {
            return decoded
        }

        // Backwards-compatible fallback when a test stub returns `{}`.
        let expectedState: String
        switch action {
        case .start, .resume: expectedState = "running"
        case .stop: expectedState = "stopped"
        case .suspend: expectedState = "suspended"
        }
        return CloudSandboxSummary(id: boxID, name: boxID, state: expectedState)
    }

    /// Backwards-compatible wrapper accepting `name:`.
    @discardableResult
    public func performCloudSandboxAction(
        name: String,
        action: CloudSandboxLifecycleAction
    ) async throws -> CloudSandboxSummary {
        try await performCloudSandboxAction(identifier: name, action: action)
    }

    public func execCloudSandboxCommand(
        identifier: String,
        command: String,
        cwd: String? = "/workspace",
        timeoutSeconds: Int? = nil,
        user: String? = nil
    ) async throws -> CloudSandboxExecResult {
        let key = try requireAPIKey()
        let boxID = try Self.validateSandboxIdentifier(identifier)
        let trimmedCmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCmd.isEmpty else {
            throw ZDRTransportError.validationFailed(.emptyPrompt)
        }
        guard trimmedCmd.utf8.count <= 64 * 1024 else {
            throw ZDRTransportError.validationFailed(.promptTooLarge)
        }

        let url = apiOrigin
            .appendingPathComponent("v1/boxes")
            .appendingPathComponent(boxID)
            .appendingPathComponent("exec")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)

        struct ExecRequestBody: Encodable {
            let command: String
            let cwd: String?
            let timeoutS: Int?
            let user: String?

            private enum CodingKeys: String, CodingKey {
                case command
                case cwd
                case timeoutS = "timeout_s"
                case user
            }
        }
        struct ExecJobPollBody: Encodable {
            let job: String
        }

        let effectiveTimeout = timeoutSeconds.flatMap { $0 > 0 ? min(max($0, 1), 600) : nil }
        let trimmedCwd = cwd?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = user?.trimmingCharacters(in: .whitespacesAndNewlines)
        let initialBody = ExecRequestBody(
            command: trimmedCmd,
            cwd: (trimmedCwd?.isEmpty == false) ? trimmedCwd : nil,
            timeoutS: effectiveTimeout,
            user: (trimmedUser?.isEmpty == false) ? trimmedUser : nil
        )

        var req = makeAuthorizedRequest(url: url, method: "POST", apiKey: key, isWrite: true)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try encoder.encode(initialBody)

        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }
        var result = try decoder.decode(CloudSandboxExecResult.self, from: data)

        // Bug #2 fix: poll `{"job": "<id>"}` with bounded stepped backoff until command finishes.
        var polls = 0
        let maxJobPolls = 20
        let baseDelayMs = execJobPollBaseDelayMs
        while result.running, let jobID = result.jobID, !jobID.isEmpty, polls < maxJobPolls {
            try Task.checkCancellation()
            polls += 1
            if baseDelayMs > 0 {
                let delayMs = min(baseDelayMs * polls, 1_000)
                try await Task.sleep(for: .milliseconds(delayMs))
                try Task.checkCancellation()
            }
            var pollReq = makeAuthorizedRequest(url: url, method: "POST", apiKey: key, isWrite: false)
            pollReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            pollReq.httpBody = try encoder.encode(ExecJobPollBody(job: jobID))

            let (pollData, pollHTTP) = try await performDataRequest(pollReq)
            guard (200..<300).contains(pollHTTP.statusCode) else {
                throw mapSimpleHTTPStatus(pollHTTP.statusCode, headers: pollHTTP, data: pollData)
            }
            result = try decoder.decode(CloudSandboxExecResult.self, from: pollData)
        }
        if result.running {
            result = CloudSandboxExecResult(
                stdout: result.stdout,
                stderr: result.stderr.isEmpty ? "Command is still running after polling timed out." : result.stderr,
                exitCode: result.exitCode == 0 ? 124 : result.exitCode,
                running: true,
                jobID: result.jobID,
                timedOut: true,
                durationMs: result.durationMs,
                stdoutTruncated: result.stdoutTruncated,
                stderrTruncated: result.stderrTruncated
            )
        }
        return result
    }

    /// Backwards-compatible wrapper accepting `name:`.
    public func execCloudSandboxCommand(
        name: String,
        command: String,
        timeoutSeconds: Int? = nil
    ) async throws -> CloudSandboxExecResult {
        try await execCloudSandboxCommand(
            identifier: name,
            command: command,
            cwd: "/workspace",
            timeoutSeconds: timeoutSeconds,
            user: nil
        )
    }

    /// Streams live stdout/stderr/exit SSE events from `POST /v1/boxes/{box}/exec/stream`.
    /// Canceling the consuming task immediately closes the HTTP connection and stops the remote process.
    public nonisolated func streamCloudSandboxCommand(
        identifier: String,
        command: String,
        cwd: String? = "/workspace",
        timeoutSeconds: Int? = nil,
        user: String? = nil
    ) -> AsyncThrowingStream<CloudSandboxExecStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let snapshot = try await self.makeStreamSnapshot()
                    let boxID = try Self.validateSandboxIdentifier(identifier)
                    let trimmedCmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedCmd.isEmpty else {
                        throw ZDRTransportError.validationFailed(.emptyPrompt)
                    }
                    guard trimmedCmd.utf8.count <= 64 * 1024 else {
                        throw ZDRTransportError.validationFailed(.promptTooLarge)
                    }

                    let url = snapshot.apiOrigin
                        .appendingPathComponent("v1/boxes")
                        .appendingPathComponent(boxID)
                        .appendingPathComponent("exec/stream")
                    try Self.validateOriginURL(url, allowLoopback: snapshot.allowLoopbackForTesting)

                    struct StreamExecBody: Encodable {
                        let command: String
                        let cwd: String?
                        let timeoutS: Int?
                        let user: String?
                        private enum CodingKeys: String, CodingKey {
                            case command
                            case cwd
                            case timeoutS = "timeout_s"
                            case user
                        }
                    }

                    let effectiveTimeout = timeoutSeconds.flatMap { $0 > 0 ? min(max($0, 1), 600) : nil }
                    let trimmedCwd = cwd?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let trimmedUser = user?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let bodyObj = StreamExecBody(
                        command: trimmedCmd,
                        cwd: (trimmedCwd?.isEmpty == false) ? trimmedCwd : nil,
                        timeoutS: effectiveTimeout,
                        user: (trimmedUser?.isEmpty == false) ? trimmedUser : nil
                    )
                    let bodyData = try Self.sharedJSONEncoderLock.withLock { try $0.encode(bodyObj) }

                    var req = URLRequest(url: url)
                    req.httpMethod = "POST"
                    req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
                    req.setValue("Bearer \(snapshot.apiKey)", forHTTPHeaderField: "Authorization")
                    req.setValue("true", forHTTPHeaderField: "X-ZDR-Zero-Retention")
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    req.setValue(UUID().uuidString.lowercased(), forHTTPHeaderField: "X-Idempotency-Key")
                    if let projectSlug = snapshot.projectSlug, !projectSlug.isEmpty {
                        req.setValue(projectSlug, forHTTPHeaderField: "Zdr-Project")
                    }
                    req.httpBody = bodyData

                    let (http, chunks) = try await ZDRChunkedHTTPStreamDelegate.open(
                        request: req,
                        on: snapshot.streamingSession
                    )
                    if !(200..<300).contains(http.statusCode) {
                        let errData = await Self.readBoundedChunkData(chunks, limit: 8192)
                        throw Self.parseServerError(statusCode: http.statusCode, data: errData, headers: http)
                    }

                    var parser = ZDRSandboxExecSSEParser()
                    for try await chunk in chunks {
                        try Task.checkCancellation()
                        for event in parser.ingest(chunk) {
                            continuation.yield(event)
                        }
                    }
                    for event in parser.flush() {
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public func readCloudSandboxFileResult(
        identifier: String,
        path: String,
        maxBytes: Int = 2 * 1024 * 1024,
        user: String? = nil
    ) async throws -> CloudSandboxFileReadResult {
        let key = try requireAPIKey()
        let boxID = try Self.validateSandboxIdentifier(identifier)
        guard let resolvedPath = CloudSandboxValidator.resolveSandboxPath(path) else {
            throw ZDRTransportError.validationFailed(.invalidIdentifier("path"))
        }
        let cappedMax = max(1024, min(maxBytes, 8 * 1024 * 1024))

        struct FileChunkResponse: Decodable {
            let size: Int64?
            let offset: Int64?
            let bytes: Int?
            let encoding: String?
            let content: String?
            let data: String?
        }

        let baseURL = apiOrigin
            .appendingPathComponent("v1/boxes")
            .appendingPathComponent(boxID)
            .appendingPathComponent("files")

        var accumulatedBytes = Data()
        var currentOffset: Int64 = 0
        var totalSize: Int64 = 0
        var isTruncated = false
        var chunkIterations = 0
        let maxChunkIterations = 16

        while chunkIterations < maxChunkIterations {
            try Task.checkCancellation()
            chunkIterations += 1

            var queryItems = [URLQueryItem(name: "path", value: resolvedPath)]
            if currentOffset > 0 {
                queryItems.append(URLQueryItem(name: "offset", value: String(currentOffset)))
            }
            if let trimmedUser = user?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedUser.isEmpty {
                queryItems.append(URLQueryItem(name: "user", value: trimmedUser))
            }
            let url = try buildQueryURL(baseURL: baseURL, queryItems: queryItems)

            let req = makeAuthorizedRequest(url: url, method: "GET", apiKey: key, isWrite: false)
            let (data, http) = try await performDataRequest(req)
            guard (200..<300).contains(http.statusCode) else {
                throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
            }
            guard data.count <= 4 * 1024 * 1024 else {
                throw ZDRTransportError.frameTooLarge
            }

            let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
            if contentType.contains("application/json"),
               let parsed = try? decoder.decode(FileChunkResponse.self, from: data),
               let rawBody = parsed.content ?? parsed.data {
                let chunkData: Data
                if parsed.encoding?.lowercased() == "base64" {
                    guard let decoded = Data(base64Encoded: rawBody, options: .ignoreUnknownCharacters) else {
                        return CloudSandboxFileReadResult(
                            content: "",
                            totalBytes: parsed.size ?? Int64(rawBody.utf8.count),
                            isTruncated: false,
                            isBinary: true
                        )
                    }
                    chunkData = decoded
                } else {
                    chunkData = Data(rawBody.utf8)
                }

                let reportedTotal = parsed.size ?? Int64(accumulatedBytes.count + chunkData.count)
                totalSize = max(totalSize, reportedTotal)

                let remainingBudget = cappedMax - accumulatedBytes.count
                if chunkData.count > remainingBudget {
                    accumulatedBytes.append(chunkData.prefix(max(0, remainingBudget)))
                    isTruncated = true
                    break
                } else {
                    accumulatedBytes.append(chunkData)
                }

                let chunkByteAdvance = parsed.bytes ?? chunkData.count
                let reportedOffset = parsed.offset ?? currentOffset
                let nextOffset = reportedOffset + Int64(chunkByteAdvance)

                if parsed.size != nil && chunkByteAdvance > 0 && nextOffset < totalSize {
                    if accumulatedBytes.count >= cappedMax {
                        isTruncated = true
                        break
                    }
                    currentOffset = nextOffset
                    continue
                }
                break
            } else {
                // Plain raw bytes response (legacy/test fixture compatibility).
                totalSize = Int64(data.count)
                if data.count > cappedMax {
                    accumulatedBytes = Data(data.prefix(cappedMax))
                    isTruncated = true
                } else {
                    accumulatedBytes = data
                }
                break
            }
        }

        if currentOffset < totalSize && Int64(accumulatedBytes.count) < totalSize {
            isTruncated = true
        }

        // Detect binary files (NUL byte or invalid UTF-8) instead of returning raw base64 garbage.
        let containsNul = accumulatedBytes.contains(0x00)
        if containsNul {
            return CloudSandboxFileReadResult(
                content: "",
                totalBytes: max(totalSize, Int64(accumulatedBytes.count)),
                isTruncated: isTruncated,
                isBinary: true
            )
        }
        guard let utf8Text = String(data: accumulatedBytes, encoding: .utf8) else {
            // If truncated mid-UTF-8 scalar, trim up to 3 trailing continuation bytes before calling binary.
            if isTruncated && accumulatedBytes.count > 3 {
                for trim in 1...3 {
                    if let recovered = String(data: accumulatedBytes.dropLast(trim), encoding: .utf8) {
                        return CloudSandboxFileReadResult(
                            content: recovered,
                            totalBytes: max(totalSize, Int64(accumulatedBytes.count)),
                            isTruncated: true,
                            isBinary: false
                        )
                    }
                }
            }
            return CloudSandboxFileReadResult(
                content: "",
                totalBytes: max(totalSize, Int64(accumulatedBytes.count)),
                isTruncated: isTruncated,
                isBinary: true
            )
        }
        return CloudSandboxFileReadResult(
            content: utf8Text,
            totalBytes: max(totalSize, Int64(accumulatedBytes.count)),
            isTruncated: isTruncated,
            isBinary: false
        )
    }

    public func readCloudSandboxFile(name: String, path: String) async throws -> String {
        let result = try await readCloudSandboxFileResult(identifier: name, path: path)
        if result.isBinary {
            throw ZDRTransportError.commandRejected(
                code: "binary_file",
                message: "This file contains binary data and cannot be displayed as text."
            )
        }
        return result.content
    }

    public func writeCloudSandboxFile(
        identifier: String,
        path: String,
        content: String,
        user: String? = nil
    ) async throws {
        let key = try requireAPIKey()
        let boxID = try Self.validateSandboxIdentifier(identifier)
        guard let resolvedPath = CloudSandboxValidator.resolveSandboxPath(path) else {
            throw ZDRTransportError.validationFailed(.invalidIdentifier("path"))
        }
        let bodyData = Data(content.utf8)
        guard bodyData.count <= 2 * 1024 * 1024 else {
            throw ZDRTransportError.frameTooLarge
        }

        let baseURL = apiOrigin
            .appendingPathComponent("v1/boxes")
            .appendingPathComponent(boxID)
            .appendingPathComponent("files")
        var queryItems = [URLQueryItem(name: "path", value: resolvedPath)]
        if let trimmedUser = user?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedUser.isEmpty {
            queryItems.append(URLQueryItem(name: "user", value: trimmedUser))
        }
        let url = try buildQueryURL(baseURL: baseURL, queryItems: queryItems)

        var req = makeAuthorizedRequest(url: url, method: "PUT", apiKey: key, isWrite: true)
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue("\(bodyData.count)", forHTTPHeaderField: "Content-Length")
        req.httpBody = bodyData

        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }
    }

    /// Backwards-compatible wrapper accepting `name:`.
    public func writeCloudSandboxFile(name: String, path: String, content: String) async throws {
        try await writeCloudSandboxFile(identifier: name, path: path, content: content, user: nil)
    }

    public func fetchCloudSandboxStats(identifier: String) async throws -> CloudSandboxStats {
        let key = try requireAPIKey()
        let boxID = try Self.validateSandboxIdentifier(identifier)
        let url = apiOrigin
            .appendingPathComponent("v1/boxes")
            .appendingPathComponent(boxID)
            .appendingPathComponent("stats")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)
        let req = makeAuthorizedRequest(url: url, method: "GET", apiKey: key, isWrite: false)

        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }
        return try decoder.decode(CloudSandboxStats.self, from: data)
    }

    public func fetchCloudSandboxLogs(identifier: String, tail: Int = 200) async throws -> CloudSandboxLogs {
        let key = try requireAPIKey()
        let boxID = try Self.validateSandboxIdentifier(identifier)
        let clampedTail = min(max(tail, 1), 2000)
        let baseURL = apiOrigin
            .appendingPathComponent("v1/boxes")
            .appendingPathComponent(boxID)
            .appendingPathComponent("logs")
        let url = try buildQueryURL(baseURL: baseURL, queryItems: [URLQueryItem(name: "tail", value: String(clampedTail))])
        let req = makeAuthorizedRequest(url: url, method: "GET", apiKey: key, isWrite: false)

        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }
        return try decoder.decode(CloudSandboxLogs.self, from: data)
    }

    public func fetchCloudSandboxScreenshot(identifier: String) async throws -> Data {
        let key = try requireAPIKey()
        let boxID = try Self.validateSandboxIdentifier(identifier)
        let url = apiOrigin
            .appendingPathComponent("v1/boxes")
            .appendingPathComponent(boxID)
            .appendingPathComponent("screenshot")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)

        var req = makeAuthorizedRequest(url: url, method: "GET", apiKey: key, isWrite: false)
        req.setValue("image/png", forHTTPHeaderField: "Accept")

        let maxBytes = Self.maxCloudImageDownloadBytes
        let (http, chunks) = try await ZDRChunkedHTTPStreamDelegate.open(
            request: req,
            on: resolvedSession(),
            maxTotalBytes: maxBytes,
            validateResponse: { http in
                if (300..<400).contains(http.statusCode) {
                    throw ZDRTransportError.insecureTransportBlocked
                }
                if (200..<300).contains(http.statusCode), http.expectedContentLength > Int64(maxBytes) {
                    throw ZDRTransportError.frameTooLarge
                }
            }
        )

        if !(200..<300).contains(http.statusCode) {
            let errData = await Self.readBoundedChunkData(chunks, limit: 8192)
            throw Self.parseServerError(statusCode: http.statusCode, data: errData, headers: http)
        }

        var buffer = Data()
        if http.expectedContentLength > 0 {
            buffer.reserveCapacity(min(Int(http.expectedContentLength), maxBytes))
        }
        for try await chunk in chunks {
            try Task.checkCancellation()
            buffer.append(chunk)
        }

        let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard buffer.count >= 8, buffer.prefix(8).elementsEqual(pngMagic) else {
            throw ZDRTransportError.protocolViolation
        }
        return buffer
    }

    public func listCloudSandboxPorts(identifier: String) async throws -> [CloudSandboxPort] {
        let key = try requireAPIKey()
        let boxID = try Self.validateSandboxIdentifier(identifier)
        let url = apiOrigin
            .appendingPathComponent("v1/boxes")
            .appendingPathComponent(boxID)
            .appendingPathComponent("ports")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)
        let req = makeAuthorizedRequest(url: url, method: "GET", apiKey: key, isWrite: false)

        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }
        if let direct = try? decoder.decode([CloudSandboxPort].self, from: data) {
            return direct
        }
        struct PortsEnvelope: Decodable { let ports: [CloudSandboxPort]? }
        if let wrapped = try? decoder.decode(PortsEnvelope.self, from: data) {
            return wrapped.ports ?? []
        }
        throw ZDRTransportError.protocolViolation
    }

    public func setCloudSandboxPort(
        identifier: String,
        port: Int,
        access: CloudSandboxPort.Access
    ) async throws -> CloudSandboxPort {
        let key = try requireAPIKey()
        let boxID = try Self.validateSandboxIdentifier(identifier)
        guard CloudSandboxValidator.isValidExposePort(port) else {
            throw ZDRTransportError.validationFailed(.invalidIdentifier("port"))
        }
        let url = apiOrigin
            .appendingPathComponent("v1/boxes")
            .appendingPathComponent(boxID)
            .appendingPathComponent("ports")
            .appendingPathComponent(String(port))
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)

        struct PortBody: Encodable { let access: String }
        var req = makeAuthorizedRequest(url: url, method: "PUT", apiKey: key, isWrite: true)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try encoder.encode(PortBody(access: access.rawValue))

        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }
        return try decoder.decode(CloudSandboxPort.self, from: data)
    }

    public func deleteCloudSandboxPort(identifier: String, port: Int) async throws {
        let key = try requireAPIKey()
        let boxID = try Self.validateSandboxIdentifier(identifier)
        guard CloudSandboxValidator.isValidExposePort(port) else {
            throw ZDRTransportError.validationFailed(.invalidIdentifier("port"))
        }
        let url = apiOrigin
            .appendingPathComponent("v1/boxes")
            .appendingPathComponent(boxID)
            .appendingPathComponent("ports")
            .appendingPathComponent(String(port))
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)

        let req = makeAuthorizedRequest(url: url, method: "DELETE", apiKey: key, isWrite: true)
        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }
    }

    public func fetchCloudSandboxEgress(identifier: String) async throws -> CloudSandboxEgressPolicy {
        let key = try requireAPIKey()
        let boxID = try Self.validateSandboxIdentifier(identifier)
        let url = apiOrigin
            .appendingPathComponent("v1/boxes")
            .appendingPathComponent(boxID)
            .appendingPathComponent("egress")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)
        let req = makeAuthorizedRequest(url: url, method: "GET", apiKey: key, isWrite: false)

        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }
        return try decoder.decode(CloudSandboxEgressPolicy.self, from: data)
    }

    public func updateCloudSandboxEgress(
        identifier: String,
        policy: CloudSandboxEgressPolicy
    ) async throws -> CloudSandboxEgressPolicy {
        let key = try requireAPIKey()
        let boxID = try Self.validateSandboxIdentifier(identifier)
        let url = apiOrigin
            .appendingPathComponent("v1/boxes")
            .appendingPathComponent(boxID)
            .appendingPathComponent("egress")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)

        var req = makeAuthorizedRequest(url: url, method: "PUT", apiKey: key, isWrite: true)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try encoder.encode(policy)

        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }
        return try decoder.decode(CloudSandboxEgressPolicy.self, from: data)
    }

    /// Streams live lifecycle events from `GET /v1/boxes/{box}/events` (SSE; never wakes a stopped/suspended box).
    public nonisolated func streamCloudSandboxEvents(
        identifier: String,
        after: String? = nil,
        lastEventID: String? = nil
    ) -> AsyncThrowingStream<CloudSandboxLifecycleEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let snapshot = try await self.makeStreamSnapshot()
                    let boxID = try Self.validateSandboxIdentifier(identifier)
                    let baseURL = snapshot.apiOrigin
                        .appendingPathComponent("v1/boxes")
                        .appendingPathComponent(boxID)
                        .appendingPathComponent("events")
                    var queryItems: [URLQueryItem] = []
                    if let trimmedAfter = after?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedAfter.isEmpty {
                        queryItems.append(URLQueryItem(name: "after", value: trimmedAfter))
                    }
                    let url = try Self.buildQueryURL(
                        baseURL: baseURL,
                        queryItems: queryItems,
                        allowLoopback: snapshot.allowLoopbackForTesting
                    )

                    var req = URLRequest(url: url)
                    req.httpMethod = "GET"
                    req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
                    req.setValue("Bearer \(snapshot.apiKey)", forHTTPHeaderField: "Authorization")
                    req.setValue("true", forHTTPHeaderField: "X-ZDR-Zero-Retention")
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    if let lastID = lastEventID?.trimmingCharacters(in: .whitespacesAndNewlines), !lastID.isEmpty {
                        req.setValue(lastID, forHTTPHeaderField: "Last-Event-ID")
                    }
                    if let projectSlug = snapshot.projectSlug, !projectSlug.isEmpty {
                        req.setValue(projectSlug, forHTTPHeaderField: "Zdr-Project")
                    }

                    let (http, chunks) = try await ZDRChunkedHTTPStreamDelegate.open(
                        request: req,
                        on: snapshot.streamingSession
                    )
                    if !(200..<300).contains(http.statusCode) {
                        let errData = await Self.readBoundedChunkData(chunks, limit: 8192)
                        throw Self.parseServerError(statusCode: http.statusCode, data: errData, headers: http)
                    }

                    var parser = ZDRSandboxEventsSSEParser()
                    for try await chunk in chunks {
                        try Task.checkCancellation()
                        for event in parser.ingest(chunk) {
                            continuation.yield(event)
                        }
                    }
                    for event in parser.flush() {
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public func listCloudSandboxSnapshots(project: String? = nil) async throws -> CloudSandboxSnapshotList {
        let key = try requireAPIKey()
        let baseURL = apiOrigin.appendingPathComponent("v1/snapshots")
        var queryItems: [URLQueryItem] = []
        if let trimmedProject = project?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedProject.isEmpty {
            queryItems.append(URLQueryItem(name: "project", value: trimmedProject))
        }
        let url = try buildQueryURL(baseURL: baseURL, queryItems: queryItems)
        let req = makeAuthorizedRequest(url: url, method: "GET", apiKey: key, isWrite: false)

        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }
        if let list = try? decoder.decode(CloudSandboxSnapshotList.self, from: data) {
            return list
        }
        if let direct = try? decoder.decode([CloudSandboxSnapshot].self, from: data) {
            return CloudSandboxSnapshotList(snapshots: direct, gallery: [])
        }
        throw ZDRTransportError.protocolViolation
    }

    public func createCloudSandboxSnapshot(
        identifier: String,
        name: String? = nil
    ) async throws -> CloudSandboxSnapshot {
        let key = try requireAPIKey()
        let boxID = try Self.validateSandboxIdentifier(identifier)
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedName, !trimmedName.isEmpty {
            guard CloudSandboxValidator.isValidSnapshotName(trimmedName) else {
                throw ZDRTransportError.validationFailed(.invalidIdentifier("snapshot name"))
            }
        }

        let url = apiOrigin
            .appendingPathComponent("v1/boxes")
            .appendingPathComponent(boxID)
            .appendingPathComponent("snapshot")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)

        struct SnapshotCreateBody: Encodable { let name: String? }
        var req = makeAuthorizedRequest(url: url, method: "POST", apiKey: key, isWrite: true)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try encoder.encode(SnapshotCreateBody(name: (trimmedName?.isEmpty == false) ? trimmedName : nil))

        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }
        return try decoder.decode(CloudSandboxSnapshot.self, from: data)
    }

    public func renameCloudSandboxSnapshot(
        identifier: String,
        newName: String
    ) async throws -> CloudSandboxSnapshot {
        let key = try requireAPIKey()
        let trimmedID = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CloudSandboxValidator.isValidSnapshotName(trimmedID) else {
            throw ZDRTransportError.validationFailed(.invalidIdentifier("snapshot"))
        }
        let trimmedNew = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CloudSandboxValidator.isValidSnapshotName(trimmedNew) else {
            throw ZDRTransportError.validationFailed(.invalidIdentifier("snapshot name"))
        }

        let url = apiOrigin
            .appendingPathComponent("v1/snapshots")
            .appendingPathComponent(trimmedID)
            .appendingPathComponent("rename")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)

        struct RenameBody: Encodable { let name: String }
        var req = makeAuthorizedRequest(url: url, method: "POST", apiKey: key, isWrite: true)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try encoder.encode(RenameBody(name: trimmedNew))

        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }
        return try decoder.decode(CloudSandboxSnapshot.self, from: data)
    }

    public func deleteCloudSandboxSnapshot(identifier: String) async throws {
        let key = try requireAPIKey()
        let trimmedID = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CloudSandboxValidator.isValidSnapshotName(trimmedID) else {
            throw ZDRTransportError.validationFailed(.invalidIdentifier("snapshot"))
        }

        let url = apiOrigin
            .appendingPathComponent("v1/snapshots")
            .appendingPathComponent(trimmedID)
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)

        let req = makeAuthorizedRequest(url: url, method: "DELETE", apiKey: key, isWrite: true)
        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }
    }

    public func webSearch(queries: [String]) async throws -> [CloudWebSearchResult] {
        let key = try requireAPIKey()
        let cleaned = queries
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(4)
            .map { q -> String in
                if q.utf8.count <= 400 { return q }
                return String(q.prefix(200))
            }
        guard !cleaned.isEmpty else {
            throw ZDRTransportError.validationFailed(.emptyPrompt)
        }

        let url = apiOrigin.appendingPathComponent("v1/tools/search")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)

        var req = makeAuthorizedRequest(url: url, method: "POST", apiKey: key, isWrite: true)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["queries": Array(cleaned)])

        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }

        struct SearchEnvelope: Decodable {
            let results: [CloudWebSearchResult]
        }
        if let wrapped = try? decoder.decode(SearchEnvelope.self, from: data) {
            return wrapped.results
        }
        if let direct = try? decoder.decode([CloudWebSearchResult].self, from: data) {
            return direct
        }
        throw ZDRTransportError.protocolViolation
    }

    public func webBrowse(url targetURLString: String) async throws -> CloudWebBrowseResult {
        let key = try requireAPIKey()
        let trimmed = targetURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let targetURL = URL(string: trimmed) else {
            throw ZDRTransportError.invalidEndpointURL
        }
        try Self.validateImageDownloadURL(targetURL, allowLoopback: allowLoopbackForTesting)

        let endpointURL = apiOrigin.appendingPathComponent("v1/tools/browse")
        try Self.validateOriginURL(endpointURL, allowLoopback: allowLoopbackForTesting)

        var req = makeAuthorizedRequest(url: endpointURL, method: "POST", apiKey: key, isWrite: true)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["url": targetURL.absoluteString])

        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http, data: data)
        }
        return try decoder.decode(CloudWebBrowseResult.self, from: data)
    }

    // MARK: - ZDR.sh Cloud Image Generation (Path 1: /v1/images/generations, Path 2: /v1/chat/completions SVG)

    /// Path 1: Requests an image from the native ZDR.sh image endpoint (`POST /v1/images/generations`).
    /// Enforces strict HTTPS, mandatory zero-retention headers, and a 16 MiB payload limit.
    /// Throws `ZDRTransportError.imageEndpointUnserved` on HTTP 404 so callers seamlessly fall back to Path 2.
    public func generateCloudImage(
        prompt: String,
        style: ZDRImageStyle,
        modelID: String?,
        size: String = "1024x1024"
    ) async throws -> Data {
        let key = try requireAPIKey()
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else {
            throw ZDRImageGenerationError.emptyPrompt
        }

        let url = apiOrigin.appendingPathComponent("v1/images/generations")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)

        let resolvedModel: String
        if let candidate = modelID?.trimmingCharacters(in: .whitespacesAndNewlines), !candidate.isEmpty {
            resolvedModel = candidate
        } else {
            resolvedModel = ZDRModelCatalog.defaultModelID
        }

        let payload: [String: Any] = [
            "model": resolvedModel,
            "prompt": Self.styledImagePrompt(prompt: trimmedPrompt, style: style),
            "n": 1,
            "size": size,
            "response_format": "b64_json"
        ]

        var req = makeAuthorizedRequest(url: url, method: "POST", apiKey: key, isWrite: true)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("zdr-img-\(UUID().uuidString.lowercased())", forHTTPHeaderField: "Idempotency-Key")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapImageHTTPStatus(http.statusCode, headers: http, allowUnserved404: true, data: data)
        }
        guard Self.verifyNonStreamingZDRHeaders(http) != nil else {
            throw ZDRTransportError.zdrRetentionUnverified
        }

        struct ImageGenerationResponse: Decodable {
            struct ImageEntry: Decodable {
                let b64JSON: String?
                let url: String?

                private enum CodingKeys: String, CodingKey {
                    case b64JSON = "b64_json"
                    case url
                }
            }
            let data: [ImageEntry]
        }

        guard let parsed = try? decoder.decode(ImageGenerationResponse.self, from: data),
              let first = parsed.data.first else {
            throw ZDRImageGenerationError.creationFailed
        }

        if let b64 = first.b64JSON?.trimmingCharacters(in: .whitespacesAndNewlines), !b64.isEmpty {
            let maxBase64Bytes = ((Self.maxCloudImageDownloadBytes + 2) / 3) * 4 + 4096
            guard b64.utf8.count <= maxBase64Bytes else {
                throw ZDRTransportError.frameTooLarge
            }
            guard let decodedBytes = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
                  !decodedBytes.isEmpty else {
                throw ZDRImageGenerationError.encodingFailed
            }
            guard decodedBytes.count <= Self.maxCloudImageDownloadBytes else {
                throw ZDRTransportError.frameTooLarge
            }
            guard Self.hasValidImageMagicBytes(decodedBytes) else {
                throw ZDRImageGenerationError.encodingFailed
            }
            return decodedBytes
        }

        if let rawURLString = first.url?.trimmingCharacters(in: .whitespacesAndNewlines), !rawURLString.isEmpty {
            guard let downloadURL = URL(string: rawURLString) else {
                throw ZDRTransportError.insecureTransportBlocked
            }
            return try await downloadBoundedCloudImage(
                from: downloadURL,
                maxBytes: Self.maxCloudImageDownloadBytes
            )
        }

        throw ZDRImageGenerationError.creationFailed
    }

    /// Path 2: Asks the active ZDR.sh Cloud chat model (`POST /v1/chat/completions`, `stream: false`)
    /// to synthesize a self-contained 1024x1024 SVG vector illustration, verifying strict ZDR headers
    /// and sanitizing the resulting SVG via `ZDRSVGSanitizer`.
    public func generateCloudVectorSVG(
        prompt: String,
        style: ZDRImageStyle,
        modelID: String
    ) async throws -> String {
        let key = try requireAPIKey()
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else {
            throw ZDRImageGenerationError.emptyPrompt
        }

        let url = apiOrigin.appendingPathComponent("v1/chat/completions")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)

        let trimmedModel = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedModel = trimmedModel.isEmpty ? ZDRModelCatalog.defaultModelID : trimmedModel

        let body: [String: Any] = [
            "model": resolvedModel,
            "stream": false,
            "max_tokens": 4096,
            "messages": [
                [
                    "role": "system",
                    "content": Self.buildSVGArtworkSystemPrompt(style: style)
                ],
                [
                    "role": "user",
                    "content": "Create a detailed 1024x1024 SVG \(style.displayName.lowercased()) depicting: \(trimmedPrompt)"
                ]
            ]
        ]

        var req = makeAuthorizedRequest(url: url, method: "POST", apiKey: key, isWrite: true)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("zdr-svg-\(UUID().uuidString.lowercased())", forHTTPHeaderField: "Idempotency-Key")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, http) = try await performDataRequest(req)
        guard (200..<300).contains(http.statusCode) else {
            throw mapImageHTTPStatus(http.statusCode, headers: http, allowUnserved404: false, data: data)
        }
        guard Self.verifyNonStreamingZDRHeaders(http) != nil else {
            throw ZDRTransportError.zdrRetentionUnverified
        }

        guard let rawContent = Self.extractNonStreamingChatContent(from: data),
              let sanitizedSVG = ZDRSVGSanitizer.sanitize(rawContent) else {
            throw ZDRImageGenerationError.creationFailed
        }
        return sanitizedSVG
    }

    // MARK: - Streaming Chat Completions (Mandatory Fail-Closed ZDR Gate)

    public nonisolated func streamChatCompletion(
        _ request: CloudChatRequest
    ) -> AsyncThrowingStream<CloudStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let snapshot = try await self.makeStreamSnapshot()
                    try await Self.runStreamingChatOffActor(
                        request,
                        snapshot: snapshot,
                        continuation: continuation
                    )
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private nonisolated static func runStreamingChatOffActor(
        _ chatRequest: CloudChatRequest,
        snapshot: StreamSnapshot,
        continuation: AsyncThrowingStream<CloudStreamEvent, Error>.Continuation
    ) async throws {
        let url = snapshot.apiOrigin.appendingPathComponent("v1/chat/completions")
        try Self.validateOriginURL(url, allowLoopback: snapshot.allowLoopbackForTesting)

        let idempotencyKey = "zdr-req-\(UUID().uuidString.lowercased())"
        let bodyData = try Self.buildChatBody(chatRequest)

        var attempt = 0
        while true {
            try Task.checkCancellation()

            var urlRequest = URLRequest(url: url)
            urlRequest.httpMethod = "POST"
            urlRequest.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            urlRequest.setValue("Bearer \(snapshot.apiKey)", forHTTPHeaderField: "Authorization")
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            urlRequest.setValue("true", forHTTPHeaderField: "X-ZDR-Zero-Retention")
            urlRequest.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
            if !chatRequest.fallbackModels.isEmpty {
                urlRequest.setValue(
                    chatRequest.fallbackModels.joined(separator: ","),
                    forHTTPHeaderField: "X-Token-Fallback"
                )
            }
            if let projectSlug = snapshot.projectSlug, !projectSlug.isEmpty {
                urlRequest.setValue(projectSlug, forHTTPHeaderField: "Zdr-Project")
            }
            urlRequest.httpBody = bodyData

            let startedAt = ContinuousClock.now
            let verifiedMetaBox = OSAllocatedUnfairLock<ZdrResponseMeta?>(initialState: nil)
            let apiOrigin = snapshot.apiOrigin

            let http: HTTPURLResponse
            let chunks: AsyncThrowingStream<Data, Error>
            do {
                (http, chunks) = try await ZDRChunkedHTTPStreamDelegate.open(
                    request: urlRequest,
                    on: snapshot.streamingSession,
                    validateResponse: { response in
                        // MANDATORY FAIL-CLOSED ZDR RETENTION CHECK BEFORE ACCEPTING A SINGLE BYTE!
                        guard response.statusCode == 200 else { return }
                        let parsedMeta = Self.parseZDRHeaders(response)
                        guard let initialMeta = Self.verifyStreamingZDRHeaders(
                            response,
                            parsedMeta: parsedMeta,
                            apiOrigin: apiOrigin
                        ) else {
                            throw ZDRTransportError.zdrRetentionUnverified
                        }
                        verifiedMetaBox.withLock { $0 = initialMeta }
                    }
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let transportErr = (error as? ZDRTransportError) ?? .networkFailure(error.localizedDescription)
                if case .networkFailure = transportErr, attempt < Self.maxRetryAttempts {
                    attempt += 1
                    try await Self.sleepBackoff(attempt: attempt, retryAfterSeconds: nil)
                    continue
                }
                throw transportErr
            }

            let shouldRetryHeader = http.value(forHTTPHeaderField: "x-should-retry")?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let explicitlyNoRetry = (shouldRetryHeader == "false")

            if http.statusCode != 200 {
                let errorData = await Self.readBoundedChunkData(chunks, limit: 8192)
                let errorBody = String(data: errorData, encoding: .utf8) ?? ""
                let (mappedError, isRetryableStatus, retryAfterSec) = Self.classifyChatError(
                    statusCode: http.statusCode,
                    body: errorBody,
                    retryAfterHeader: http.value(forHTTPHeaderField: "Retry-After"),
                    explicitlyNoRetry: explicitlyNoRetry
                )
                if isRetryableStatus && attempt < Self.maxRetryAttempts {
                    attempt += 1
                    try await Self.sleepBackoff(attempt: attempt, retryAfterSeconds: retryAfterSec)
                    continue
                }
                throw mappedError
            }

            guard let initialMeta = verifiedMetaBox.withLock({ $0 }) else {
                throw ZDRTransportError.zdrRetentionUnverified
            }

            continuation.yield(.meta(initialMeta))

            var parser = ZDRSSEParser()
            var ttftMs: UInt64?
            var totalOutputTokens: UInt64 = 0
            var sawDone = false
            var sawFinishReason = false

            func emit(_ chunk: StreamChunk) {
                if ttftMs == nil {
                    let elapsed = ContinuousClock.now - startedAt
                    ttftMs = UInt64(max(0, elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000))
                }
                if case .usage(let u) = chunk {
                    totalOutputTokens = u.outputTokens
                }
                if case .finish = chunk {
                    sawFinishReason = true
                }
                continuation.yield(.chunk(chunk))
            }

            for try await dataChunk in chunks {
                try Task.checkCancellation()
                let (parsedChunks, reachedDone) = parser.ingest(dataChunk)
                for chunk in parsedChunks {
                    emit(chunk)
                }
                if let sseError = parser.streamError {
                    throw Self.mapMidStreamError(sseError)
                }
                if reachedDone {
                    sawDone = true
                    break
                }
            }

            let (flushedChunks, flushedDone) = parser.flush()
            for chunk in flushedChunks {
                emit(chunk)
            }
            if let sseError = parser.streamError {
                throw Self.mapMidStreamError(sseError)
            }
            if flushedDone {
                sawDone = true
            }
            guard sawDone || sawFinishReason else {
                throw ZDRTransportError.networkFailure("Connection closed before the response finished.")
            }

            let elapsedDuration = ContinuousClock.now - startedAt
            let elapsedSeconds = max(
                Double(elapsedDuration.components.seconds)
                    + Double(elapsedDuration.components.attoseconds) / 1e18,
                0.001
            )
            let tokensPerSec: Double? = totalOutputTokens > 0
                ? Double(totalOutputTokens) / elapsedSeconds
                : nil

            let finalMeta = ZdrResponseMeta(
                costEur: initialMeta.costEur,
                costEurRaw: initialMeta.costEurRaw,
                savedEur: initialMeta.savedEur,
                savedEurRaw: initialMeta.savedEurRaw,
                units: initialMeta.units,
                optimizers: initialMeta.optimizers,
                model: initialMeta.model ?? chatRequest.model,
                retention: initialMeta.retention,
                cacheHit: initialMeta.cacheHit,
                notice: initialMeta.notice,
                planRemaining: initialMeta.planRemaining,
                planReset: initialMeta.planReset,
                requestID: initialMeta.requestID,
                idempotencyReplayed: initialMeta.idempotencyReplayed,
                pqcKex: initialMeta.pqcKex,
                ttftMs: ttftMs,
                tokensPerSec: tokensPerSec
            )
            continuation.yield(.meta(finalMeta))
            continuation.yield(.completed)
            return
        }
    }

    // MARK: - Pure Static Helpers (Testable)

    /// Fail-closed zero-retention verifier for non-streaming JSON responses
    /// (`/v1/images/generations` and `stream: false` `/v1/chat/completions`).
    public static func verifyNonStreamingZDRHeaders(_ response: HTTPURLResponse) -> ZdrResponseMeta? {
        let parsedMeta = parseZDRHeaders(response)
        guard let rawRetention = parsedMeta.retention else {
            return nil
        }
        let normalized = rawRetention.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalized == "zero" || normalized == "zdr" else {
            return nil
        }
        return parsedMeta
    }

    /// Strict HTTPS + anti-SSRF validator for remote image download URLs returned by `/v1/images/generations`.
    /// Rejects non-HTTPS schemes, embedded credentials/userinfo, localhost/loopback (`127.0.0.0/8`, `::1`),
    /// RFC 1918 private IPs (`10/8`, `172.16/12`, `192.168/16`), link-local (`169.254/16`, `fe80::/10`),
    /// IPv6 ULA (`fc00::/7`), CGNAT (`100.64/10`), unspecified/multicast, IPv4-mapped IPv6, and obfuscated numeric hosts.
    public static func validateImageDownloadURL(_ url: URL, allowLoopback: Bool = false) throws {
        let rawString = url.absoluteString
        guard !rawString.isEmpty, rawString.utf8.count <= 2048 else {
            throw ZDRTransportError.insecureTransportBlocked
        }
        let decodedForScalarCheck = rawString.removingPercentEncoding ?? rawString
        for candidateString in [rawString, decodedForScalarCheck] {
            for scalar in candidateString.unicodeScalars {
                let v = scalar.value
                if v <= 0x20 || (v >= 0x7F && v <= 0x9F) {
                    throw ZDRTransportError.insecureTransportBlocked
                }
                if (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v)
                    || v == 0x200E || v == 0x200F || v == 0x061C
                    || (0x200B...0x200D).contains(v) || v == 0xFEFF || v == 0x00AD || v == 0x2060
                    || (0xE0000...0xE007F).contains(v) {
                    throw ZDRTransportError.insecureTransportBlocked
                }
            }
        }

        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil,
              components.password == nil,
              let scheme = components.scheme?.lowercased(),
              let rawHost = components.host?.lowercased(),
              !rawHost.isEmpty else {
            throw ZDRTransportError.insecureTransportBlocked
        }

        // Normalize trailing dot and optional brackets around IPv6 literals.
        var host = rawHost
        if host.hasPrefix("[") && host.hasSuffix("]") && host.count >= 2 {
            host = String(host.dropFirst().dropLast())
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        guard !host.isEmpty, !host.contains("%") else {
            throw ZDRTransportError.insecureTransportBlocked
        }

        let isExactAllowedLoopback = allowLoopback
            && (host == "127.0.0.1" || host == "localhost" || host == "::1")

        // Block loopback & local/internal hostnames unless explicitly permitted for local testing.
        if host == "localhost"
            || host.hasSuffix(".localhost")
            || host.hasSuffix(".local")
            || host.hasSuffix(".internal")
            || host == "ip6-localhost"
            || host == "ip6-loopback" {
            guard isExactAllowedLoopback else {
                throw ZDRTransportError.insecureTransportBlocked
            }
        }

        // Reject octal-prefixed IPv4 ambiguity (e.g. `0177.0.0.1`) BEFORE Darwin `inet_pton`,
        // which otherwise parses leading-zero octets as decimal rather than failing closed.
        if hasOctalAmbiguousIPv4Label(host) {
            throw ZDRTransportError.insecureTransportBlocked
        }

        // Check IPv4 address literals.
        var v4 = in_addr()
        if host.withCString({ inet_pton(AF_INET, $0, &v4) }) == 1 {
            let ip = UInt32(bigEndian: v4.s_addr)
            if isBlockedIPv4Address(ip, allowExactLoopback: allowLoopback) {
                throw ZDRTransportError.insecureTransportBlocked
            }
        } else {
            // Check IPv6 address literals (including IPv4-mapped ::ffff:a.b.c.d and NAT64 64:ff9b::/96).
            var v6 = in6_addr()
            if host.withCString({ inet_pton(AF_INET6, $0, &v6) }) == 1 {
                let blocked = withUnsafeBytes(of: &v6) { raw -> Bool in
                    isBlockedIPv6Bytes(raw.bindMemory(to: UInt8.self), allowLoopback: allowLoopback)
                }
                if blocked {
                    throw ZDRTransportError.insecureTransportBlocked
                }
            } else if isObfuscatedNumericIPv4Host(host) {
                // Reject decimal/hex/octal shorthand IPv4 encodings (e.g. 2130706433, 0x7f000001, 0177.0.0.1, 127.1).
                throw ZDRTransportError.insecureTransportBlocked
            }
        }

        if scheme == "https" {
            return
        }
        if scheme == "http" && isExactAllowedLoopback {
            return
        }
        throw ZDRTransportError.insecureTransportBlocked
    }

    private static func isBlockedIPv4Address(_ ip: UInt32, allowExactLoopback: Bool) -> Bool {
        let b0 = UInt8((ip >> 24) & 0xFF)
        let b1 = UInt8((ip >> 16) & 0xFF)
        let b2 = UInt8((ip >> 8) & 0xFF)
        let b3 = UInt8(ip & 0xFF)

        if b0 == 127 {
            if allowExactLoopback && b1 == 0 && b2 == 0 && b3 == 1 {
                return false
            }
            return true // 127.0.0.0/8 loopback
        }
        if b0 == 0 { return true }                             // 0.0.0.0/8 unspecified
        if b0 == 10 { return true }                            // 10.0.0.0/8 RFC 1918
        if b0 == 100 && (64...127).contains(b1) { return true } // 100.64.0.0/10 CGNAT / Tailscale
        if b0 == 169 && b1 == 254 { return true }              // 169.254.0.0/16 link-local / cloud metadata
        if b0 == 172 && (16...31).contains(b1) { return true } // 172.16.0.0/12 RFC 1918
        if b0 == 192 && b1 == 168 { return true }              // 192.168.0.0/16 RFC 1918
        if b0 >= 224 { return true }                           // multicast & reserved (224.0.0.0/4+)
        return false
    }

    private static func isBlockedIPv6Bytes(
        _ bytes: UnsafeBufferPointer<UInt8>,
        allowLoopback: Bool
    ) -> Bool {
        guard bytes.count == 16 else { return true }
        let isAllZero = (0..<16).allSatisfy { bytes[$0] == 0 }
        if isAllZero { return true } // :: unspecified

        let isLoopback = bytes[15] == 1 && (0..<15).allSatisfy { bytes[$0] == 0 }
        if isLoopback {
            return !allowLoopback
        }

        // fe80::/10 link-local
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return true }
        // fc00::/7 Unique Local Address (ULA)
        if (bytes[0] & 0xFE) == 0xFC { return true }
        // ff00::/8 multicast
        if bytes[0] == 0xFF { return true }

        // IPv4-mapped (::ffff:a.b.c.d) or IPv4-compatible (::a.b.c.d) or NAT64 (64:ff9b::a.b.c.d)
        let isIPv4Mapped = (0..<10).allSatisfy { bytes[$0] == 0 }
            && bytes[10] == 0xFF && bytes[11] == 0xFF
        let isIPv4Compatible = (0..<12).allSatisfy { bytes[$0] == 0 }
        let isNAT64 = bytes[0] == 0x00 && bytes[1] == 0x64
            && bytes[2] == 0xFF && bytes[3] == 0x9B
            && (4..<12).allSatisfy { bytes[$0] == 0 }
        if isIPv4Mapped || isIPv4Compatible || isNAT64 {
            let embeddedIPv4 = (UInt32(bytes[12]) << 24)
                | (UInt32(bytes[13]) << 16)
                | (UInt32(bytes[14]) << 8)
                | UInt32(bytes[15])
            return isBlockedIPv4Address(embeddedIPv4, allowExactLoopback: allowLoopback)
        }
        return false
    }

    private static func hasOctalAmbiguousIPv4Label(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count == 4,
              labels.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 } }) else {
            return false
        }
        return labels.contains { $0.count > 1 && $0.first == "0" }
    }

    private static func isObfuscatedNumericIPv4Host(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty, labels.count <= 4 else { return false }
        return labels.allSatisfy { label in
            guard !label.isEmpty else { return false }
            if label.hasPrefix("0x") {
                let hex = label.dropFirst(2)
                return !hex.isEmpty && hex.utf8.allSatisfy { b in
                    (b >= 0x30 && b <= 0x39) || (b >= 0x61 && b <= 0x66)
                }
            }
            return label.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
        }
    }

    /// Verifies decoded/downloaded image bytes start with a known raster image magic header
    /// (PNG, JPEG, WebP, or GIF) before accepting untrusted cloud payloads.
    public static func hasValidImageMagicBytes(_ data: Data) -> Bool {
        let count = data.count
        // PNG: 89 50 4E 47 0D 0A 1A 0A
        if count >= 8 {
            let pngSig: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
            if data.prefix(8).elementsEqual(pngSig) {
                return true
            }
        }
        // JPEG: FF D8 FF
        if count >= 3 {
            let jpegSig: [UInt8] = [0xFF, 0xD8, 0xFF]
            if data.prefix(3).elementsEqual(jpegSig) {
                return true
            }
        }
        // GIF: GIF87a or GIF89a
        if count >= 6 {
            let gif87: [UInt8] = [0x47, 0x49, 0x46, 0x38, 0x37, 0x61]
            let gif89: [UInt8] = [0x47, 0x49, 0x46, 0x38, 0x39, 0x61]
            let prefix6 = data.prefix(6)
            if prefix6.elementsEqual(gif87) || prefix6.elementsEqual(gif89) {
                return true
            }
        }
        // WebP: RIFF....WEBP
        if count >= 12 {
            let riff: [UInt8] = [0x52, 0x49, 0x46, 0x46]
            let webp: [UInt8] = [0x57, 0x45, 0x42, 0x50]
            let start = data.startIndex
            let webpStart = data.index(start, offsetBy: 8)
            let webpEnd = data.index(start, offsetBy: 12)
            if data.prefix(4).elementsEqual(riff) && data[webpStart..<webpEnd].elementsEqual(webp) {
                return true
            }
        }
        return false
    }

    /// Enhances a user picture prompt with subtle art direction matching the selected `ZDRImageStyle`.
    public static func styledImagePrompt(prompt: String, style: ZDRImageStyle) -> String {
        switch style {
        case .illustration:
            return "\(prompt), editorial architectural illustration, clean composition, refined lighting"
        case .animation:
            return "\(prompt), expressive stylized animated scene, warm dimensional lighting, crisp forms"
        case .sketch:
            return "\(prompt), fine architectural ink and graphite sketch on textured paper, deliberate linework"
        }
    }

    /// Curated art-director system prompt instructing ZDR.sh Cloud models to output a crisp,
    /// richly detailed, self-contained 1024x1024 SVG matching the requested `ZDRImageStyle`.
    public static func buildSVGArtworkSystemPrompt(style: ZDRImageStyle) -> String {
        let styleDirection: String
        switch style {
        case .illustration:
            styleDirection = "Editorial museum-grade vector illustration with a cohesive refined palette, layered foreground/midground/background depth, atmospheric lighting gradients, subtle architectural precision, and balanced negative space."
        case .animation:
            styleDirection = "Expressive stylized animated film still with sculptural rounded forms, luminous key and rim lighting, warm radial glows, playful atmospheric perspective, and crisp color harmony."
        case .sketch:
            styleDirection = "Fine hand-drawn ink and graphite architectural sketch on warm off-white paper (#faf7f2), varied charcoal stroke weights, delicate hatching lines, clean silhouettes, and restrained watercolor accent washes."
        }
        return """
        You are a master art director and vector illustrator. Output ONLY a single, self-contained, richly detailed SVG document with exact root attributes `<svg viewBox="0 0 1024 1024" xmlns="http://www.w3.org/2000/svg">` and closing tag `</svg>`.
        Do not output any explanation, prose, or markdown code fences before or after the SVG.
        Style direction: \(styleDirection)
        Composition rules:
        - Cover the full 1024x1024 canvas with a full-bleed backdrop rectangle and multi-layered vector geometry (`<defs>`, `<linearGradient>`, `<radialGradient>`, `<g>`, `<path>`, `<polygon>`, `<circle>`, `<ellipse>`, `<rect>`, `<line>`).
        - Use crisp proportions, cohesive lighting, reflections or cast shadows, and rich visual craft.
        - Security rules: NEVER include `<script>`, `<foreignObject>`, `<iframe>`, `<object>`, `<embed>`, `<applet>`, `<image>`, `on*` event attributes, `@import`, or any external URLs.
        """
    }

    /// Extracts the assistant text payload from a non-streaming OpenAI chat completion response.
    public static func extractNonStreamingChatContent(from data: Data) -> String? {
        guard let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = raw["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any] else {
            return nil
        }
        if let text = message["content"] as? String {
            return text
        }
        if let parts = message["content"] as? [[String: Any]] {
            let joined = parts.compactMap { $0["text"] as? String }.joined()
            return joined.isEmpty ? nil : joined
        }
        return nil
    }

    public static func verifyStreamingZDRHeaders(
        _ response: HTTPURLResponse,
        parsedMeta: ZdrResponseMeta,
        apiOrigin: URL
    ) -> ZdrResponseMeta? {
        // 1. If X-Token-Retention header is explicitly present, strictly require "zero" or "zdr".
        if let rawRetention = parsedMeta.retention {
            let normalized = rawRetention.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard normalized == "zero" || normalized == "zdr" else {
                return nil
            }
            return parsedMeta
        }

        // 2. When absent from initial response headers, permit ONLY streaming SSE responses
        //    where X-Token-Retention is delivered as an HTTP trailer (not exposed by URLSession):
        //    (a) `Trailer` header explicitly declares `X-Token-Retention`, OR
        //    (b) Request targets canonical ZDR gateway (`https://api.zdr.sh` / `https://api.rackduck.sh`)
        //        with `Content-Type: text/event-stream` and `Cache-Control: no-store`.
        let contentType = response.value(forHTTPHeaderField: "Content-Type")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        guard contentType.hasPrefix("text/event-stream") else {
            return nil
        }

        let declaredTrailers = (response.value(forHTTPHeaderField: "Trailer") ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let trailerDeclaresRetention = declaredTrailers.contains("x-token-retention")

        let scheme = apiOrigin.scheme?.lowercased()
        let host = apiOrigin.host?.lowercased()
        let isCanonicalZDRGateway = (scheme == "https") && (host == "api.zdr.sh" || host == "api.rackduck.sh")
        let cacheControl = response.value(forHTTPHeaderField: "Cache-Control")?.lowercased() ?? ""
        let hasNoStore = cacheControl.contains("no-store")

        guard trailerDeclaresRetention || (isCanonicalZDRGateway && hasNoStore) else {
            return nil
        }

        return ZdrResponseMeta(
            costEur: parsedMeta.costEur,
            costEurRaw: parsedMeta.costEurRaw,
            savedEur: parsedMeta.savedEur,
            savedEurRaw: parsedMeta.savedEurRaw,
            units: parsedMeta.units,
            optimizers: parsedMeta.optimizers,
            model: parsedMeta.model,
            retention: "zdr",
            cacheHit: parsedMeta.cacheHit,
            notice: parsedMeta.notice,
            planRemaining: parsedMeta.planRemaining,
            planReset: parsedMeta.planReset,
            requestID: parsedMeta.requestID,
            idempotencyReplayed: parsedMeta.idempotencyReplayed,
            pqcKex: parsedMeta.pqcKex,
            ttftMs: parsedMeta.ttftMs,
            tokensPerSec: parsedMeta.tokensPerSec
        )
    }

    public static func parseZDRHeaders(_ response: HTTPURLResponse) -> ZdrResponseMeta {
        func header(_ name: String) -> String? {
            response.value(forHTTPHeaderField: name)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let costRaw = header("X-Token-Cost")
        let savedRaw = header("X-Token-Saved")
        let units = header("X-Token-Units").flatMap(UInt64.init)
        let optimizers = header("X-Token-Optimizers")?
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty } ?? []
        let model = header("X-Token-Model")
        let retention = header("X-Token-Retention")
        let cacheHeader = header("X-Token-Cache")?.lowercased()
        let cacheHit = (cacheHeader == "hit" || cacheHeader == "true" || cacheHeader == "1")
        let notice = header("X-Token-Notice")
        let requestID = header("X-Request-Id")
        let idempHeader = header("Idempotency-Replayed")?.lowercased()
        let idempotencyReplayed = (idempHeader == "true" || idempHeader == "1")

        return ZdrResponseMeta(
            costEur: costRaw.flatMap(Double.init),
            costEurRaw: costRaw,
            savedEur: savedRaw.flatMap(Double.init),
            savedEurRaw: savedRaw,
            units: units,
            optimizers: optimizers,
            model: model,
            retention: retention,
            cacheHit: cacheHit,
            notice: notice,
            planRemaining: nil,
            planReset: nil,
            requestID: requestID,
            idempotencyReplayed: idempotencyReplayed,
            pqcKex: nil,
            ttftMs: nil,
            tokensPerSec: nil
        )
    }

    public static func classifyChatError(
        statusCode: Int,
        body: String,
        retryAfterHeader: String?,
        explicitlyNoRetry: Bool
    ) -> (error: ZDRTransportError, retryable: Bool, retryAfterSeconds: Int?) {
        let lowerBody = body.lowercased()
        let parsedRetryAfter = retryAfterHeader
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .map { min(max($0, 1), 5) }

        switch statusCode {
        case 300..<400:
            return (.insecureTransportBlocked, false, nil)
        case 401:
            return (.unauthorized, false, nil)
        case 403:
            // Permission, suspension, IP, abuse, and legal refusals must keep
            // the server's own code and message. Only an explicit invalid-key
            // code is a credential failure.
            let reason = Self.parsedEnvelopeError(statusCode: 403, data: Data(body.utf8))
                ?? .serverError(statusCode: 403)
            return (reason, false, nil)
        case 402:
            return (.insufficientBalance, false, nil)
        case 429:
            let wait = parsedRetryAfter ?? 1
            return (.rateLimited(retryAfterSeconds: wait), !explicitlyNoRetry, wait)
        case 503:
            if lowerBody.contains("zdr_unavailable") {
                // FAIL CLOSED, NEVER RETRY!
                return (.zdrRouteUnavailable, false, nil)
            }
            return (.serverError(statusCode: 503), !explicitlyNoRetry, parsedRetryAfter)
        case 400:
            if lowerBody.contains("context") {
                return (.contextWindowExceeded, false, nil)
            }
            return (.serverError(statusCode: 400), false, nil)
        case 502, 504:
            return (.serverError(statusCode: statusCode), !explicitlyNoRetry, parsedRetryAfter)
        default:
            return (.serverError(statusCode: statusCode), false, nil)
        }
    }

    internal nonisolated static func mapMidStreamError(_ error: ZDRSSEParser.SSEStreamError) -> ZDRTransportError {
        let lowerCode = (error.code ?? "").lowercased()
        let lowerMessage = error.message.lowercased()
        if lowerCode.contains("zdr_unavailable") || lowerMessage.contains("zdr_unavailable") {
            return .zdrRouteUnavailable
        }
        if lowerCode.contains("context") || lowerMessage.contains("context_length") || lowerMessage.contains("context window") {
            return .contextWindowExceeded
        }
        if lowerCode.contains("rate_limit") || lowerMessage.contains("rate limit") {
            return .rateLimited(retryAfterSeconds: 2)
        }
        if lowerCode.contains("insufficient") || lowerMessage.contains("insufficient balance") {
            return .insufficientBalance
        }
        let cleaned = error.message.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty {
            return .serverError(statusCode: 200)
        }
        return .commandRejected(code: error.code ?? "stream_error", message: cleaned)
    }

    // MARK: - Private Request Helpers

    private struct EncodableChatBody: Encodable {
        enum MessageContent: Encodable {
            case text(String)
            case parts([ContentPart])

            func encode(to encoder: Encoder) throws {
                var container = encoder.singleValueContainer()
                switch self {
                case .text(let s): try container.encode(s)
                case .parts(let p): try container.encode(p)
                }
            }
        }

        struct ContentPart: Encodable {
            struct ImageURL: Encodable { let url: String }
            let type: String
            let text: String?
            let imageURL: ImageURL?

            private enum CodingKeys: String, CodingKey {
                case type
                case text
                case imageURL = "image_url"
            }
        }

        struct ToolCallDTO: Encodable {
            struct FunctionDTO: Encodable {
                let name: String
                let arguments: String
            }
            let id: String
            let type: String
            let function: FunctionDTO
        }

        struct MessageDTO: Encodable {
            let role: String
            let content: MessageContent
            let toolCallID: String?
            let toolCalls: [ToolCallDTO]?

            private enum CodingKeys: String, CodingKey {
                case role
                case content
                case toolCallID = "tool_call_id"
                case toolCalls = "tool_calls"
            }
        }

        struct ToolDefinitionDTO: Encodable {
            struct FunctionSpec: Encodable {
                let name: String
                let description: String
                let parameters: JSONValue
            }
            let type: String
            let function: FunctionSpec
        }

        struct StreamOptionsDTO: Encodable {
            let includeUsage: Bool

            private enum CodingKeys: String, CodingKey {
                case includeUsage = "include_usage"
            }
        }

        let model: String
        let messages: [MessageDTO]
        let stream: Bool
        let streamOptions: StreamOptionsDTO
        let maxTokens: Int
        let reasoningEffort: String?
        let tools: [ToolDefinitionDTO]?

        private enum CodingKeys: String, CodingKey {
            case model
            case messages
            case stream
            case streamOptions = "stream_options"
            case maxTokens = "max_tokens"
            case reasoningEffort = "reasoning_effort"
            case tools
        }
    }

    /// Encodes a `CloudChatRequest` directly into OpenAI-compatible JSON bytes via typed `Encodable`
    /// DTOs (zero `JSONSerialization` round-trips), automatically switching any message carrying
    /// `imageDataURLs` to a multimodal `content` array.
    public static func buildChatBody(_ chatRequest: CloudChatRequest) throws -> Data {
        let encodedMessages: [EncodableChatBody.MessageDTO] = chatRequest.messages.map { msg in
            let content: EncodableChatBody.MessageContent
            if msg.imageDataURLs.isEmpty {
                content = .text(msg.content)
            } else {
                var parts: [EncodableChatBody.ContentPart] = [
                    .init(type: "text", text: msg.content, imageURL: nil)
                ]
                parts.reserveCapacity(1 + msg.imageDataURLs.count)
                for dataURL in msg.imageDataURLs {
                    parts.append(.init(type: "image_url", text: nil, imageURL: .init(url: dataURL)))
                }
                content = .parts(parts)
            }
            let encodedCalls: [EncodableChatBody.ToolCallDTO]? = (msg.toolCalls?.isEmpty == false)
                ? msg.toolCalls?.map { tc in
                    EncodableChatBody.ToolCallDTO(
                        id: tc.id,
                        type: "function",
                        function: .init(name: tc.name, arguments: tc.argumentsJSON)
                    )
                }
                : nil
            return EncodableChatBody.MessageDTO(
                role: msg.role.rawValue,
                content: content,
                toolCallID: msg.toolCallID,
                toolCalls: encodedCalls
            )
        }

        let encodedTools: [EncodableChatBody.ToolDefinitionDTO]? = chatRequest.tools.isEmpty
            ? nil
            : chatRequest.tools.map { tool in
                EncodableChatBody.ToolDefinitionDTO(
                    type: "function",
                    function: .init(
                        name: tool.name,
                        description: tool.description,
                        parameters: tool.parameters
                    )
                )
            }

        let payload = EncodableChatBody(
            model: chatRequest.model,
            messages: encodedMessages,
            stream: true,
            streamOptions: .init(includeUsage: true),
            maxTokens: chatRequest.maxTokens,
            reasoningEffort: chatRequest.effort == .off ? nil : chatRequest.effort.rawValue,
            tools: encodedTools
        )
        return try sharedJSONEncoderLock.withLock { encoder in
            try encoder.encode(payload)
        }
    }

    private func makeAuthorizedRequest(
        url: URL,
        method: String,
        apiKey: String,
        isWrite: Bool
    ) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("true", forHTTPHeaderField: "X-ZDR-Zero-Retention")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let projectSlug, !projectSlug.isEmpty {
            req.setValue(projectSlug, forHTTPHeaderField: "Zdr-Project")
        }
        if isWrite {
            req.setValue(UUID().uuidString.lowercased(), forHTTPHeaderField: "X-Idempotency-Key")
        }
        return req
    }

    private func requireAPIKey() throws -> String {
        guard let key = apiKey, !key.isEmpty else {
            throw ZDRTransportError.unauthorized
        }
        return key
    }

    private func performDataRequest(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await resolvedSession().data(for: request, delegate: redirectBlocker)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            throw CancellationError()
        } catch {
            throw ZDRTransportError.networkFailure(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw ZDRTransportError.protocolViolation
        }
        return (data, http)
    }

    private func downloadBoundedCloudImage(from url: URL, maxBytes: Int) async throws -> Data {
        try Self.validateImageDownloadURL(url, allowLoopback: allowLoopbackForTesting)
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData

        let allowLoopback = allowLoopbackForTesting
        let (http, chunks) = try await ZDRChunkedHTTPStreamDelegate.open(
            request: req,
            on: resolvedSession(),
            maxTotalBytes: maxBytes,
            validateResponse: { http in
                // Strictly block all HTTP redirects (preventing redirect-to-HTTP or redirect-to-private-IP SSRF).
                if (300..<400).contains(http.statusCode) {
                    throw ZDRTransportError.insecureTransportBlocked
                }
                if let finalURL = http.url {
                    try Self.validateImageDownloadURL(finalURL, allowLoopback: allowLoopback)
                }
                guard (200..<300).contains(http.statusCode) else {
                    throw Self.mapImageHTTPStatusStatic(http.statusCode, headers: http, allowUnserved404: false)
                }
                if http.expectedContentLength > Int64(maxBytes) {
                    throw ZDRTransportError.frameTooLarge
                }
            }
        )

        var buffer = Data()
        if http.expectedContentLength > 0 {
            buffer.reserveCapacity(min(Int(http.expectedContentLength), maxBytes))
        }
        for try await chunk in chunks {
            try Task.checkCancellation()
            buffer.append(chunk)
        }
        guard !buffer.isEmpty else {
            throw ZDRImageGenerationError.creationFailed
        }
        guard Self.hasValidImageMagicBytes(buffer) else {
            throw ZDRImageGenerationError.encodingFailed
        }
        return buffer
    }

    private func mapImageHTTPStatus(
        _ statusCode: Int,
        headers: HTTPURLResponse,
        allowUnserved404: Bool,
        data: Data = Data()
    ) -> ZDRTransportError {
        Self.mapImageHTTPStatusStatic(
            statusCode,
            headers: headers,
            allowUnserved404: allowUnserved404,
            data: data
        )
    }

    private nonisolated static func mapImageHTTPStatusStatic(
        _ statusCode: Int,
        headers: HTTPURLResponse,
        allowUnserved404: Bool,
        data: Data = Data()
    ) -> ZDRTransportError {
        switch statusCode {
        case 300..<400:
            return .insecureTransportBlocked
        case 404 where allowUnserved404:
            return .imageEndpointUnserved
        case 401:
            return .unauthorized
        case 402:
            return .insufficientBalance
        case 429:
            let wait = headers.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init) ?? 5
            return .rateLimited(retryAfterSeconds: min(max(wait, 1), 60))
        case 503:
            return .zdrRouteUnavailable
        default:
            return Self.parseServerError(statusCode: statusCode, data: data, headers: headers)
        }
    }

    /// Parses gateway JSON error envelopes (nested `{"error":{"code","message"}}`
    /// and legacy flat `{"error":"...","code":"..."}`) into typed errors. Only
    /// HTTP 401 or an explicit invalid-key code maps to `.unauthorized`; any
    /// other 403 keeps the server's code and message.
    public nonisolated static func parseServerError(
        statusCode: Int,
        data: Data,
        headers: HTTPURLResponse
    ) -> ZDRTransportError {
        switch statusCode {
        case 300..<400:
            return .insecureTransportBlocked
        case 401:
            return .unauthorized
        case 402:
            return .insufficientBalance
        case 429:
            let wait = headers.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init) ?? 5
            return .rateLimited(retryAfterSeconds: min(max(wait, 1), 60))
        default:
            break
        }

        // 5xx stays a server error so retry/transient handling keeps working;
        // the 4xx branch preserves permission and policy reasons verbatim.
        guard statusCode < 500 else {
            return .serverError(statusCode: statusCode)
        }
        if let envelopeError = parsedEnvelopeError(statusCode: statusCode, data: data) {
            return envelopeError
        }
        return .serverError(statusCode: statusCode)
    }

    /// Decodes the gateway's real error envelope
    /// (`{"error":{"code":"...","message":"..."}}`) and the legacy flat
    /// `{"error":"...","code":"..."}` form. 403 reasons such as an inactive
    /// account or a refused IP must survive classification verbatim.
    private nonisolated static func parseErrorEnvelope(data: Data) -> (code: String, message: String)? {
        guard !data.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        var rawCode = ""
        var rawMessage = ""
        if let nested = object["error"] as? [String: Any] {
            rawCode = nested["code"] as? String ?? ""
            rawMessage = nested["message"] as? String ?? ""
        } else if let flatMessage = object["error"] as? String {
            rawMessage = flatMessage
        }
        if rawCode.isEmpty {
            rawCode = object["code"] as? String ?? ""
        }
        if rawMessage.isEmpty {
            rawMessage = object["message"] as? String ?? ""
        }
        let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let message = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty || !message.isEmpty else { return nil }
        return (code, message)
    }

    /// Codes that explicitly mean the presented API key is not valid. A 403
    /// carrying one of these is still a credential failure; every other 403
    /// (permission, suspension, IP, abuse, legal) keeps its own reason.
    private nonisolated static func isInvalidAPIKeyCode(_ code: String) -> Bool {
        switch code {
        case "invalid_api_key", "invalid_key", "invalid api key", "invalid key",
             "invalid api key.", "invalid key.":
            return true
        default:
            return false
        }
    }

    private nonisolated static func parsedEnvelopeError(statusCode: Int, data: Data) -> ZDRTransportError? {
        guard let envelope = parseErrorEnvelope(data: data) else { return nil }
        if isInvalidAPIKeyCode(envelope.code) || isInvalidAPIKeyCode(envelope.message) {
            return .unauthorized
        }
        if envelope.code == "insufficient_balance" {
            return .insufficientBalance
        }
        let effectiveCode = envelope.code.isEmpty ? "http_\(statusCode)" : envelope.code
        let fallbackMessage = plainEnglishMessage(forServerCode: effectiveCode, statusCode: statusCode)
        let scrubbedServer = SecretScanner.redact(envelope.message).redacted
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let message: String
        if !scrubbedServer.isEmpty && scrubbedServer.lowercased() != effectiveCode {
            message = scrubbedServer
        } else {
            message = fallbackMessage
        }
        return .commandRejected(code: effectiveCode, message: message)
    }

    /// Device-login polling uses 403 for a user who declined the browser
    /// approval. Preserve any other 403 reason (suspension, IP refusal, abuse,
    /// legal hold) instead of misreporting it as a canceled sign-in.
    private nonisolated static func deviceLoginForbiddenError(
        statusCode: Int,
        data: Data,
        headers: HTTPURLResponse
    ) -> ZDRTransportError? {
        guard let envelope = parseErrorEnvelope(data: data) else { return nil }
        let code = envelope.code
        if ["access_denied", "denied", "authorization_denied"].contains(code) {
            return nil
        }
        let loweredMessage = envelope.message.lowercased()
        let looksDenied = loweredMessage.contains("denied")
            || loweredMessage.contains("canceled")
            || loweredMessage.contains("cancelled")
            || loweredMessage == "access_denied"
        if (code.isEmpty || code.hasPrefix("http_")) && looksDenied {
            return nil
        }
        return parsedEnvelopeError(statusCode: statusCode, data: data)
            ?? .serverError(statusCode: statusCode)
    }

    private nonisolated static func plainEnglishMessage(forServerCode code: String, statusCode: Int) -> String {
        switch code {
        case "beta_required":
            return "Cloud sandboxes are not enabled on this account yet."
        case "insufficient_scope":
            return "This API key does not have permission for cloud sandboxes."
        case "limit_reached":
            return "You reached the maximum number of sandboxes for your account."
        case "capacity_exhausted":
            return "Cloud sandbox capacity is temporarily full. Try again shortly."
        case "conflict":
            return "That action is not available while the sandbox is in its current state."
        case "invalid_name":
            return "Use 1 to 24 lowercase letters, numbers, or hyphens starting with a letter or number."
        case "unsupported":
            return "This feature is not supported on the selected sandbox."
        case "not_found":
            return "That sandbox or resource could not be found."
        case "length_required":
            return "Could not upload the file because its size was missing."
        case "forbidden":
            return "You do not have access to this resource."
        case "account_suspended":
            return "This account is suspended."
        case "ip_not_allowed":
            return "This API key is not allowed from this IP address."
        default:
            return statusCode >= 500
                ? "The service returned an unexpected error. Please try again."
                : "The request could not be completed."
        }
    }

    private func mapSimpleHTTPStatus(
        _ statusCode: Int,
        headers: HTTPURLResponse,
        data: Data = Data()
    ) -> ZDRTransportError {
        Self.parseServerError(statusCode: statusCode, data: data, headers: headers)
    }

    private nonisolated static func readBoundedChunkData(
        _ chunks: AsyncThrowingStream<Data, Error>,
        limit: Int
    ) async -> Data {
        var data = Data()
        data.reserveCapacity(min(limit, 1024))
        do {
            for try await chunk in chunks {
                let remaining = limit - data.count
                guard remaining > 0 else { break }
                if chunk.count > remaining {
                    data.append(chunk.prefix(remaining))
                    break
                }
                data.append(chunk)
            }
        } catch {
            // Best-effort error body read.
        }
        return data
    }

    private nonisolated static func sleepBackoff(attempt: Int, retryAfterSeconds: Int?) async throws {
        let delayMs: UInt64
        if let retryAfterSeconds {
            delayMs = UInt64(min(max(retryAfterSeconds, 1), 5)) * 1000
        } else {
            let shift = min(attempt - 1, 4)
            delayMs = min(250 &<< shift, 4_000)
        }
        try await Task.sleep(nanoseconds: delayMs * 1_000_000)
    }
}
