import Darwin
import Foundation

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

    public let maxLineBytes: Int
    public private(set) var droppedOversizedLineCount: Int = 0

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
        guard lineData.count <= maxLineBytes else {
            droppedOversizedLineCount += 1
            return ([], false)
        }
        var emitted: [StreamChunk] = []
        let done = processLine(lineData, into: &emitted)
        return (emitted, done)
    }

    private mutating func processLine(_ rawLine: Data, into emitted: inout [StreamChunk]) -> Bool {
        // Foundation's `String(data:encoding:.utf8)` automatically strips a leading UTF-8 BOM (EF BB BF).
        guard var line = String(data: rawLine, encoding: .utf8) else {
            return false
        }
        if line.hasSuffix("\r") {
            line.removeLast()
        }
        line = line.trimmingCharacters(in: .whitespaces)
        guard line.hasPrefix("data:") else {
            return false
        }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload.isEmpty { return false }
        if payload == "[DONE]" {
            return true
        }
        let parsed = Self.parsePayload(payload)
        for chunk in parsed {
            toolCallAccumulator.ingest(chunk)
        }
        emitted.append(contentsOf: parsed)
        return false
    }

    /// Parses a single JSON `data:` payload into zero or more `StreamChunk` values.
    public static func parsePayload(_ jsonString: String) -> [StreamChunk] {
        guard let data = jsonString.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }

        var chunks: [StreamChunk] = []

        if let choices = raw["choices"] as? [[String: Any]] {
            for choice in choices {
                let choiceIndex = choice["index"] as? Int ?? 0

                if let delta = choice["delta"] as? [String: Any] {
                    let reasoningText: String? = {
                        if let rc = delta["reasoning_content"] as? String, !rc.isEmpty {
                            return rc
                        }
                        if let r = delta["reasoning"] as? String, !r.isEmpty {
                            return r
                        }
                        return nil
                    }()
                    if let reasoning = reasoningText {
                        chunks.append(.reasoningDelta(index: choiceIndex, delta: reasoning))
                    }

                    if let content = delta["content"] as? String, !content.isEmpty {
                        chunks.append(.textDelta(index: choiceIndex, delta: content))
                    }

                    if let toolCalls = delta["tool_calls"] as? [[String: Any]] {
                        for tc in toolCalls {
                            let tcIndex = tc["index"] as? Int ?? choiceIndex
                            let id = tc["id"] as? String
                            let fn = tc["function"] as? [String: Any]
                            let name = fn?["name"] as? String
                            let argsDelta = fn?["arguments"] as? String ?? ""
                            chunks.append(
                                .toolCallDelta(
                                    index: tcIndex,
                                    id: id,
                                    name: name,
                                    argumentsDelta: argsDelta
                                )
                            )
                        }
                    }
                }

                if let finishStr = choice["finish_reason"] as? String {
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

        if let usageObj = raw["usage"] as? [String: Any] {
            let promptTokens = UInt64(max(0, (usageObj["prompt_tokens"] as? NSNumber)?.int64Value ?? 0))
            let completionTokens = UInt64(max(0, (usageObj["completion_tokens"] as? NSNumber)?.int64Value ?? 0))
            let promptDetails = usageObj["prompt_tokens_details"] as? [String: Any]
            let cachedTokens = UInt64(max(0, (promptDetails?["cached_tokens"] as? NSNumber)?.int64Value ?? 0))
            let completionDetails = usageObj["completion_tokens_details"] as? [String: Any]
            let reasoningTokens = UInt64(max(0, (completionDetails?["reasoning_tokens"] as? NSNumber)?.int64Value ?? 0))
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

        return chunks
    }
}

// MARK: - Mode C: ZDRCloudTransport (Strict TLS 1.3 + Mandatory Fail-Closed ZDR Gate)

public typealias ZDRCloudModel = ZdrModelInfo

public actor ZDRCloudTransport: CloudInferenceTransport {
    public static let defaultAppOrigin = URL(string: "https://zdr.sh")!
    public static let defaultAPIOrigin = URL(string: "https://api.zdr.sh")!
    public static let maxRetryAttempts = 3
    public static let maxCloudImageDownloadBytes = 16 * 1024 * 1024 // 16 MiB

    private let appOrigin: URL
    private let apiOrigin: URL
    private let allowLoopbackForTesting: Bool
    private var apiKey: String?
    private let projectSlug: String?
    private let session: URLSession
    private let ownsSession: Bool
    private let redirectBlocker = ZDRRedirectBlockingDelegate()
    private let decoder = JSONDecoder()

    internal var sessionConfigurationForTesting: URLSessionConfiguration {
        session.configuration
    }

    internal var hasRedirectBlockingDelegateForTesting: Bool {
        session.delegate is ZDRRedirectBlockingDelegate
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
            self.session = session
            self.ownsSession = false
        } else if allowLoopbackForTesting && Self.isLoopbackHost(apiOrigin.host) {
            self.session = ZDRURLSessionFactory.makeLocalEphemeralSession(delegate: redirectBlocker)
            self.ownsSession = true
        } else {
            self.session = ZDRURLSessionFactory.makeEphemeralTLS13Session(delegate: redirectBlocker)
            self.ownsSession = true
        }
    }

    deinit {
        if ownsSession {
            session.invalidateAndCancel()
        }
    }

    public func updateAPIKey(_ newKey: String?) {
        let trimmed = newKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiKey = (trimmed?.isEmpty == false) ? trimmed : nil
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

    private static func isLoopbackHost(_ host: String?) -> Bool {
        guard let h = host?.lowercased() else { return false }
        return h == "127.0.0.1" || h == "localhost"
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

        let (data, response) = try await performDataRequest(req)
        guard let http = response as? HTTPURLResponse else {
            throw ZDRTransportError.protocolViolation
        }

        if http.statusCode == 404 {
            // Native gateway fallback: POST https://api.zdr.sh/v1/cli/login
            let fallbackURL = apiOrigin.appendingPathComponent("v1/cli/login")
            try Self.validateOriginURL(fallbackURL, allowLoopback: allowLoopbackForTesting)
            var fallbackReq = URLRequest(url: fallbackURL)
            fallbackReq.httpMethod = "POST"
            fallbackReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            fallbackReq.setValue("application/json", forHTTPHeaderField: "Accept")
            fallbackReq.httpBody = try JSONSerialization.data(withJSONObject: ["client_name": cleanName])

            let (fbData, fbResp) = try await performDataRequest(fallbackReq)
            guard let fbHTTP = fbResp as? HTTPURLResponse else {
                throw ZDRTransportError.protocolViolation
            }
            guard (200..<300).contains(fbHTTP.statusCode) else {
                throw mapSimpleHTTPStatus(fbHTTP.statusCode, headers: fbHTTP)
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
            throw mapSimpleHTTPStatus(http.statusCode, headers: http)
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

        let (data, response) = try await performDataRequest(req)
        guard let http = response as? HTTPURLResponse else {
            throw ZDRTransportError.protocolViolation
        }

        switch http.statusCode {
        case 200:
            struct TokenOK: Decodable {
                let apiKey: String
                let accountName: String?
                let baseURL: String?

                private enum CodingKeys: String, CodingKey {
                    case apiKey = "api_key"
                    case accountName = "account_name"
                    case baseURL = "base_url"
                }
            }
            let ok = try decoder.decode(TokenOK.self, from: data)
            let normalizedBase = Self.normalizeBaseURLString(ok.baseURL ?? apiOrigin.absoluteString)
            return .approved(
                apiKey: ok.apiKey,
                accountName: ok.accountName ?? "zdr.sh",
                baseURL: normalizedBase
            )
        case 428:
            return .pending
        case 429:
            let retry = http.value(forHTTPHeaderField: "Retry-After").flatMap(UInt64.init) ?? 6
            return .slowDown(intervalSeconds: max(retry, 1))
        case 403:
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

            let (fbData, fbResp) = try await performDataRequest(fbReq)
            guard let fbHTTP = fbResp as? HTTPURLResponse else {
                throw ZDRTransportError.protocolViolation
            }
            switch fbHTTP.statusCode {
            case 200:
                struct NativeToken: Decodable { let token: String }
                let tok = try decoder.decode(NativeToken.self, from: fbData)
                return .approved(
                    apiKey: tok.token,
                    accountName: "zdr.sh",
                    baseURL: apiOrigin.absoluteString
                )
            case 428:
                return .pending
            case 429:
                let retry = fbHTTP.value(forHTTPHeaderField: "Retry-After").flatMap(UInt64.init) ?? 6
                return .slowDown(intervalSeconds: max(retry, 1))
            case 403:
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
                throw mapSimpleHTTPStatus(fbHTTP.statusCode, headers: fbHTTP)
            }
        default:
            throw mapSimpleHTTPStatus(http.statusCode, headers: http)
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
        let (_, response) = try await performDataRequest(req)
        guard let http = response as? HTTPURLResponse else {
            throw ZDRTransportError.protocolViolation
        }
        guard (200..<300).contains(http.statusCode) || http.statusCode == 401 else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http)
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
        let (_, response) = try await performDataRequest(req)
        guard let http = response as? HTTPURLResponse else {
            throw ZDRTransportError.protocolViolation
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw ZDRTransportError.unauthorized
        }
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http)
        }
    }

    public func fetchModels() async throws -> [ZdrModelInfo] {
        guard let key = apiKey, !key.isEmpty else {
            return ZDRModelCatalog.builtinModels
        }
        let url = apiOrigin.appendingPathComponent("v1/models")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)
        let req = makeAuthorizedRequest(url: url, method: "GET", apiKey: key, isWrite: false)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await performDataRequest(req)
        } catch {
            return ZDRModelCatalog.builtinModels
        }

        guard let http = response as? HTTPURLResponse else {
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

        let builtins = ZDRModelCatalog.builtinModels
        var merged: [ZdrModelInfo] = []
        for item in rawList {
            let isEmbedding = item.outputModalities?.contains(where: { $0.lowercased() == "embedding" }) == true
                || item.id.lowercased().contains("embedding")
            if isEmbedding {
                continue
            }
            let existing = builtins.first(where: { $0.id == item.id })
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
        return merged.isEmpty ? builtins : merged
    }

    public func fetchAccount() async throws -> ZdrAccountProfile {
        guard let key = apiKey, !key.isEmpty else {
            throw ZDRTransportError.unauthorized
        }
        let url = apiOrigin.appendingPathComponent("v1/me")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)
        let req = makeAuthorizedRequest(url: url, method: "GET", apiKey: key, isWrite: false)

        let (data, response) = try await performDataRequest(req)
        guard let http = response as? HTTPURLResponse else {
            throw ZDRTransportError.protocolViolation
        }
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http)
        }
        return try decoder.decode(ZdrAccountProfile.self, from: data)
    }

    public func fetchUsage() async throws -> ZdrUsageSummary {
        guard let key = apiKey, !key.isEmpty else {
            throw ZDRTransportError.unauthorized
        }
        let url = apiOrigin.appendingPathComponent("v1/usage")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)
        let req = makeAuthorizedRequest(url: url, method: "GET", apiKey: key, isWrite: false)

        let (data, response) = try await performDataRequest(req)
        guard let http = response as? HTTPURLResponse else {
            throw ZDRTransportError.protocolViolation
        }
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http)
        }
        return try decoder.decode(ZdrUsageSummary.self, from: data)
    }

    // MARK: - Cloud Sandboxes & Platform Tools (`api.zdr.sh/v1`)

    public static func validateSandboxName(_ rawName: String) throws -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ZDRBrandedID.isValid(trimmed),
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains("..") else {
            throw ZDRTransportError.validationFailed(.invalidIdentifier("sandbox"))
        }
        return trimmed
    }

    public func fetchBetaStatus() async throws -> CloudBetaStatus {
        guard let key = apiKey, !key.isEmpty else {
            throw ZDRTransportError.unauthorized
        }
        let url = apiOrigin.appendingPathComponent("v1/beta")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)
        let req = makeAuthorizedRequest(url: url, method: "GET", apiKey: key, isWrite: false)

        let (data, response) = try await performDataRequest(req)
        guard let http = response as? HTTPURLResponse else {
            throw ZDRTransportError.protocolViolation
        }
        if http.statusCode == 403 || http.statusCode == 404 {
            return CloudBetaStatus(enabled: false)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http)
        }
        return (try? decoder.decode(CloudBetaStatus.self, from: data)) ?? CloudBetaStatus(enabled: false)
    }

    public func listCloudSandboxes() async throws -> [CloudSandboxSummary] {
        guard let key = apiKey, !key.isEmpty else {
            throw ZDRTransportError.unauthorized
        }
        let url = apiOrigin.appendingPathComponent("v1/boxes")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)
        let req = makeAuthorizedRequest(url: url, method: "GET", apiKey: key, isWrite: false)

        let (data, response) = try await performDataRequest(req)
        guard let http = response as? HTTPURLResponse else {
            throw ZDRTransportError.protocolViolation
        }
        if http.statusCode == 403 {
            throw ZDRTransportError.commandRejected(
                code: "beta_required",
                message: "Cloud sandboxes are not enabled on this account yet."
            )
        }
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http)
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

    public func performCloudSandboxAction(
        name: String,
        action: CloudSandboxLifecycleAction
    ) async throws {
        guard let key = apiKey, !key.isEmpty else {
            throw ZDRTransportError.unauthorized
        }
        let boxName = try Self.validateSandboxName(name)
        let url = apiOrigin
            .appendingPathComponent("v1/boxes")
            .appendingPathComponent(boxName)
            .appendingPathComponent(action.rawValue)
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)

        var req = makeAuthorizedRequest(url: url, method: "POST", apiKey: key, isWrite: true)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("{}".utf8)

        let (_, response) = try await performDataRequest(req)
        guard let http = response as? HTTPURLResponse else {
            throw ZDRTransportError.protocolViolation
        }
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http)
        }
    }

    public func execCloudSandboxCommand(
        name: String,
        command: String,
        timeoutSeconds: Int? = nil
    ) async throws -> CloudSandboxExecResult {
        guard let key = apiKey, !key.isEmpty else {
            throw ZDRTransportError.unauthorized
        }
        let boxName = try Self.validateSandboxName(name)
        let trimmedCmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCmd.isEmpty else {
            throw ZDRTransportError.validationFailed(.emptyPrompt)
        }
        guard trimmedCmd.utf8.count <= 64 * 1024 else {
            throw ZDRTransportError.validationFailed(.promptTooLarge)
        }

        let url = apiOrigin
            .appendingPathComponent("v1/boxes")
            .appendingPathComponent(boxName)
            .appendingPathComponent("exec")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)

        var payload: [String: Any] = ["command": trimmedCmd]
        if let timeoutSeconds, timeoutSeconds > 0 {
            payload["timeout_s"] = min(timeoutSeconds, 300)
        }

        var req = makeAuthorizedRequest(url: url, method: "POST", apiKey: key, isWrite: true)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await performDataRequest(req)
        guard let http = response as? HTTPURLResponse else {
            throw ZDRTransportError.protocolViolation
        }
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http)
        }
        return try decoder.decode(CloudSandboxExecResult.self, from: data)
    }

    public func readCloudSandboxFile(name: String, path: String) async throws -> String {
        guard let key = apiKey, !key.isEmpty else {
            throw ZDRTransportError.unauthorized
        }
        let boxName = try Self.validateSandboxName(name)
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty, trimmedPath.utf8.count <= 2048, !trimmedPath.contains("\0") else {
            throw ZDRTransportError.validationFailed(.invalidIdentifier("path"))
        }

        let baseURL = apiOrigin
            .appendingPathComponent("v1/boxes")
            .appendingPathComponent(boxName)
            .appendingPathComponent("files")
        var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        comps?.queryItems = [URLQueryItem(name: "path", value: trimmedPath)]
        guard let url = comps?.url else {
            throw ZDRTransportError.invalidEndpointURL
        }
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)

        let req = makeAuthorizedRequest(url: url, method: "GET", apiKey: key, isWrite: false)
        let (data, response) = try await performDataRequest(req)
        guard let http = response as? HTTPURLResponse else {
            throw ZDRTransportError.protocolViolation
        }
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http)
        }
        guard data.count <= 2 * 1024 * 1024 else {
            throw ZDRTransportError.frameTooLarge
        }

        struct FileJSONResponse: Decodable {
            let content: String?
            let data: String?
            let encoding: String?
        }
        let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        if contentType.contains("application/json"),
           let parsed = try? decoder.decode(FileJSONResponse.self, from: data),
           let rawBody = parsed.content ?? parsed.data {
            if parsed.encoding?.lowercased() == "base64",
               let decoded = Data(base64Encoded: rawBody),
               let text = String(data: decoded, encoding: .utf8) {
                return text
            }
            return rawBody
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw ZDRTransportError.protocolViolation
        }
        return text
    }

    public func writeCloudSandboxFile(name: String, path: String, content: String) async throws {
        guard let key = apiKey, !key.isEmpty else {
            throw ZDRTransportError.unauthorized
        }
        let boxName = try Self.validateSandboxName(name)
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty, trimmedPath.utf8.count <= 2048, !trimmedPath.contains("\0") else {
            throw ZDRTransportError.validationFailed(.invalidIdentifier("path"))
        }
        let bodyData = Data(content.utf8)
        guard bodyData.count <= 2 * 1024 * 1024 else {
            throw ZDRTransportError.frameTooLarge
        }

        let baseURL = apiOrigin
            .appendingPathComponent("v1/boxes")
            .appendingPathComponent(boxName)
            .appendingPathComponent("files")
        var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        comps?.queryItems = [URLQueryItem(name: "path", value: trimmedPath)]
        guard let url = comps?.url else {
            throw ZDRTransportError.invalidEndpointURL
        }
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)

        var req = makeAuthorizedRequest(url: url, method: "PUT", apiKey: key, isWrite: true)
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.httpBody = bodyData

        let (_, response) = try await performDataRequest(req)
        guard let http = response as? HTTPURLResponse else {
            throw ZDRTransportError.protocolViolation
        }
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http)
        }
    }

    public func webSearch(queries: [String]) async throws -> [CloudWebSearchResult] {
        guard let key = apiKey, !key.isEmpty else {
            throw ZDRTransportError.unauthorized
        }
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

        let (data, response) = try await performDataRequest(req)
        guard let http = response as? HTTPURLResponse else {
            throw ZDRTransportError.protocolViolation
        }
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http)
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
        guard let key = apiKey, !key.isEmpty else {
            throw ZDRTransportError.unauthorized
        }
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

        let (data, response) = try await performDataRequest(req)
        guard let http = response as? HTTPURLResponse else {
            throw ZDRTransportError.protocolViolation
        }
        guard (200..<300).contains(http.statusCode) else {
            throw mapSimpleHTTPStatus(http.statusCode, headers: http)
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
        guard let key = apiKey, !key.isEmpty else {
            throw ZDRTransportError.unauthorized
        }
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

        let (data, response) = try await performDataRequest(req)
        guard let http = response as? HTTPURLResponse else {
            throw ZDRTransportError.protocolViolation
        }
        guard (200..<300).contains(http.statusCode) else {
            throw mapImageHTTPStatus(http.statusCode, headers: http, allowUnserved404: true)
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
        guard let key = apiKey, !key.isEmpty else {
            throw ZDRTransportError.unauthorized
        }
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

        let (data, response) = try await performDataRequest(req)
        guard let http = response as? HTTPURLResponse else {
            throw ZDRTransportError.protocolViolation
        }
        guard (200..<300).contains(http.statusCode) else {
            throw mapImageHTTPStatus(http.statusCode, headers: http, allowUnserved404: false)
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
                    try await self.runStreamingChat(request, continuation: continuation)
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

    private func runStreamingChat(
        _ chatRequest: CloudChatRequest,
        continuation: AsyncThrowingStream<CloudStreamEvent, Error>.Continuation
    ) async throws {
        guard let key = apiKey, !key.isEmpty else {
            throw ZDRTransportError.unauthorized
        }

        let url = apiOrigin.appendingPathComponent("v1/chat/completions")
        try Self.validateOriginURL(url, allowLoopback: allowLoopbackForTesting)

        let idempotencyKey = "zdr-req-\(UUID().uuidString.lowercased())"
        let bodyData = try buildChatBody(chatRequest)

        var attempt = 0
        while true {
            try Task.checkCancellation()

            var urlRequest = URLRequest(url: url)
            urlRequest.httpMethod = "POST"
            urlRequest.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            urlRequest.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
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
            if let projectSlug, !projectSlug.isEmpty {
                urlRequest.setValue(projectSlug, forHTTPHeaderField: "Zdr-Project")
            }
            urlRequest.httpBody = bodyData

            let startedAt = ContinuousClock.now
            let asyncBytes: URLSession.AsyncBytes
            let response: URLResponse
            do {
                (asyncBytes, response) = try await session.bytes(for: urlRequest, delegate: redirectBlocker)
            } catch {
                if attempt < Self.maxRetryAttempts {
                    attempt += 1
                    try await sleepBackoff(attempt: attempt, retryAfterSeconds: nil)
                    continue
                }
                throw ZDRTransportError.networkFailure(error.localizedDescription)
            }

            guard let http = response as? HTTPURLResponse else {
                throw ZDRTransportError.protocolViolation
            }

            let shouldRetryHeader = http.value(forHTTPHeaderField: "x-should-retry")?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let explicitlyNoRetry = (shouldRetryHeader == "false")

            if http.statusCode != 200 {
                let errorBody = await readBoundedErrorBody(asyncBytes, limit: 8192)
                let (mappedError, isRetryableStatus, retryAfterSec) = Self.classifyChatError(
                    statusCode: http.statusCode,
                    body: errorBody,
                    retryAfterHeader: http.value(forHTTPHeaderField: "Retry-After"),
                    explicitlyNoRetry: explicitlyNoRetry
                )
                if isRetryableStatus && attempt < Self.maxRetryAttempts {
                    attempt += 1
                    try await sleepBackoff(attempt: attempt, retryAfterSeconds: retryAfterSec)
                    continue
                }
                throw mappedError
            }

            // MANDATORY FAIL-CLOSED ZDR RETENTION CHECK BEFORE READING OR YIELDING A SINGLE BYTE!
            // Note: api.zdr.sh emits `X-Token-Retention: zdr` as a post-stream HTTP trailer on SSE
            // responses (`Trailer: ..., X-Token-Retention, ...`), which Foundation `URLSession` does
            // not surface on `HTTPURLResponse` (and HTTP/2 proxies such as Caddy may omit the
            // hop-by-hop `Trailer` header). Always fail closed if a non-ZDR `X-Token-Retention`
            // value is present, or if a non-SSE / non-canonical response lacks explicit ZDR proof.
            let parsedMeta = Self.parseZDRHeaders(http)
            guard let initialMeta = Self.verifyStreamingZDRHeaders(
                http,
                parsedMeta: parsedMeta,
                apiOrigin: apiOrigin
            ) else {
                // Abort immediately without reading or yielding any SSE bytes.
                throw ZDRTransportError.zdrRetentionUnverified
            }

            continuation.yield(.meta(initialMeta))

            var parser = ZDRSSEParser()
            var ttftMs: UInt64?
            var totalOutputTokens: UInt64 = 0
            var chunkBuffer = Data()
            chunkBuffer.reserveCapacity(4096)

            func emit(_ chunk: StreamChunk) {
                if ttftMs == nil {
                    let elapsed = ContinuousClock.now - startedAt
                    ttftMs = UInt64(max(0, elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000))
                }
                if case .usage(let u) = chunk {
                    totalOutputTokens = u.outputTokens
                }
                continuation.yield(.chunk(chunk))
            }

            for try await byte in asyncBytes {
                try Task.checkCancellation()
                chunkBuffer.append(byte)

                // Process immediately at each newline or when buffer reaches 4 KiB.
                if byte == 0x0A || chunkBuffer.count >= 4096 {
                    let (chunks, reachedDone) = parser.ingest(chunkBuffer)
                    chunkBuffer.removeAll(keepingCapacity: true)

                    for chunk in chunks {
                        emit(chunk)
                    }
                    if reachedDone {
                        break
                    }
                }
            }

            if !chunkBuffer.isEmpty {
                let (tailChunks, _) = parser.ingest(chunkBuffer)
                for chunk in tailChunks {
                    emit(chunk)
                }
            }
            let (flushedChunks, _) = parser.flush()
            for chunk in flushedChunks {
                emit(chunk)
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

    // MARK: - Private Request Helpers

    /// Encodes a `CloudChatRequest` into OpenAI-compatible JSON bytes, automatically switching
    /// any message carrying `imageDataURLs` to a multimodal `content` array.
    public static func buildChatBody(_ chatRequest: CloudChatRequest) throws -> Data {
        let encodedMessages: [[String: Any]] = chatRequest.messages.map { msg in
            var dict: [String: Any] = [
                "role": msg.role.rawValue
            ]
            if msg.imageDataURLs.isEmpty {
                dict["content"] = msg.content
            } else {
                var parts: [[String: Any]] = [
                    [
                        "type": "text",
                        "text": msg.content
                    ]
                ]
                for dataURL in msg.imageDataURLs {
                    parts.append([
                        "type": "image_url",
                        "image_url": [
                            "url": dataURL
                        ]
                    ])
                }
                dict["content"] = parts
            }
            if let toolCallID = msg.toolCallID {
                dict["tool_call_id"] = toolCallID
            }
            if let toolCalls = msg.toolCalls, !toolCalls.isEmpty {
                dict["tool_calls"] = toolCalls.map { tc in
                    [
                        "id": tc.id,
                        "type": "function",
                        "function": [
                            "name": tc.name,
                            "arguments": tc.argumentsJSON
                        ]
                    ] as [String: Any]
                }
            }
            return dict
        }

        var body: [String: Any] = [
            "model": chatRequest.model,
            "messages": encodedMessages,
            "stream": true,
            "max_tokens": chatRequest.maxTokens
        ]

        // Omit reasoning_effort when effort == .off.
        if chatRequest.effort != .off {
            body["reasoning_effort"] = chatRequest.effort.rawValue
        }

        if !chatRequest.tools.isEmpty {
            let encoder = JSONEncoder()
            let toolsArray: [[String: Any]] = try chatRequest.tools.map { tool in
                let paramsData = try encoder.encode(tool.parameters)
                let paramsObj = try JSONSerialization.jsonObject(with: paramsData)
                return [
                    "type": "function",
                    "function": [
                        "name": tool.name,
                        "description": tool.description,
                        "parameters": paramsObj
                    ]
                ]
            }
            body["tools"] = toolsArray
        }

        return try JSONSerialization.data(withJSONObject: body)
    }

    private func buildChatBody(_ chatRequest: CloudChatRequest) throws -> Data {
        try Self.buildChatBody(chatRequest)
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

    private func performDataRequest(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: request, delegate: redirectBlocker)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            throw CancellationError()
        } catch {
            throw ZDRTransportError.networkFailure(error.localizedDescription)
        }
    }

    private func downloadBoundedCloudImage(from url: URL, maxBytes: Int) async throws -> Data {
        try Self.validateImageDownloadURL(url, allowLoopback: allowLoopbackForTesting)
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData

        let asyncBytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (asyncBytes, response) = try await session.bytes(for: req, delegate: redirectBlocker)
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
        // Strictly block all HTTP redirects (preventing redirect-to-HTTP or redirect-to-private-IP SSRF).
        if (300..<400).contains(http.statusCode) {
            throw ZDRTransportError.insecureTransportBlocked
        }
        if let finalURL = http.url {
            try Self.validateImageDownloadURL(finalURL, allowLoopback: allowLoopbackForTesting)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw mapImageHTTPStatus(http.statusCode, headers: http, allowUnserved404: false)
        }
        if http.expectedContentLength > Int64(maxBytes) {
            throw ZDRTransportError.frameTooLarge
        }

        var buffer = Data()
        if http.expectedContentLength > 0 {
            buffer.reserveCapacity(min(Int(http.expectedContentLength), maxBytes))
        }
        for try await byte in asyncBytes {
            try Task.checkCancellation()
            if buffer.count >= maxBytes {
                throw ZDRTransportError.frameTooLarge
            }
            buffer.append(byte)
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
        allowUnserved404: Bool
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
            return .serverError(statusCode: statusCode)
        }
    }

    private func mapSimpleHTTPStatus(_ statusCode: Int, headers: HTTPURLResponse) -> ZDRTransportError {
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
            return .serverError(statusCode: statusCode)
        }
    }

    private func readBoundedErrorBody(_ bytes: URLSession.AsyncBytes, limit: Int) async -> String {
        var data = Data()
        data.reserveCapacity(min(limit, 1024))
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count >= limit { break }
            }
        } catch {
            // Best-effort error body read.
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func sleepBackoff(attempt: Int, retryAfterSeconds: Int?) async throws {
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
