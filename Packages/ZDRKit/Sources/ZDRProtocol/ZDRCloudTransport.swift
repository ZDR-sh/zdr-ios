import Foundation

// MARK: - SSE Frame Parser & Line Accumulator

/// Pure, chunk-boundary-safe SSE parser for ZDR Cloud OpenAI-compatible chat streams.
public struct ZDRSSEParser: Sendable {
    private var buffer = Data()

    public init() {}

    /// Appends raw UTF-8 bytes and returns parsed `StreamChunk`s plus whether `[DONE]` was reached.
    public mutating func ingest(_ data: Data) -> (chunks: [StreamChunk], reachedDone: Bool) {
        buffer.append(data)
        var emitted: [StreamChunk] = []
        var done = false

        while let newlineIndex = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer[buffer.startIndex..<newlineIndex]
            buffer.removeSubrange(buffer.startIndex...newlineIndex)

            guard var line = String(data: lineData, encoding: .utf8) else {
                continue
            }
            if line.hasSuffix("\r") {
                line.removeLast()
            }
            line = line.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("data:") else {
                continue
            }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload.isEmpty { continue }
            if payload == "[DONE]" {
                done = true
                break
            }
            emitted.append(contentsOf: Self.parsePayload(payload))
        }

        return (emitted, done)
    }

    /// Flushes any trailing line without a terminating newline at EOF.
    public mutating func flush() -> (chunks: [StreamChunk], reachedDone: Bool) {
        guard !buffer.isEmpty else { return ([], false) }
        buffer.append(0x0A)
        return ingest(Data())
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
                    if let reasoning = (delta["reasoning_content"] as? String)
                        ?? (delta["reasoning"] as? String),
                       !reasoning.isEmpty {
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
            let promptTokens = UInt64((usageObj["prompt_tokens"] as? NSNumber)?.int64Value ?? 0)
            let completionTokens = UInt64((usageObj["completion_tokens"] as? NSNumber)?.int64Value ?? 0)
            let promptDetails = usageObj["prompt_tokens_details"] as? [String: Any]
            let cachedTokens = UInt64((promptDetails?["cached_tokens"] as? NSNumber)?.int64Value ?? 0)
            let completionDetails = usageObj["completion_tokens_details"] as? [String: Any]
            let reasoningTokens = UInt64((completionDetails?["reasoning_tokens"] as? NSNumber)?.int64Value ?? 0)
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
    private let decoder = JSONDecoder()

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
            self.session = ZDRURLSessionFactory.makeLocalEphemeralSession()
            self.ownsSession = true
        } else {
            self.session = ZDRURLSessionFactory.makeEphemeralTLS13Session()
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
            fallbackReq.httpBody = Data("{}".utf8)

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
            let encodedCode = native.userCode.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? native.userCode
            let complete = "\(native.verifyURL)?code=\(encodedCode)"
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
        guard (200..<300).contains(http.statusCode) else {
            return ZDRModelCatalog.builtinModels
        }

        struct ModelsEnvelope: Decodable {
            struct RawModel: Decodable {
                let id: String
                let name: String?
                let contextWindow: UInt64?
                let contextLength: UInt64?
                let maxOutputTokens: UInt64?
                let outputModalities: [String]?
                let inputEurPer1m: Double?
                let outputEurPer1m: Double?
                let supportedReasoningEfforts: [String]?

                private enum CodingKeys: String, CodingKey {
                    case id
                    case name
                    case contextWindow = "context_window"
                    case contextLength = "context_length"
                    case maxOutputTokens = "max_output_tokens"
                    case outputModalities = "output_modalities"
                    case inputEurPer1m = "input_eur_per_1m"
                    case outputEurPer1m = "output_eur_per_1m"
                    case supportedReasoningEfforts = "supported_reasoning_efforts"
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
            if let liveName = item.name?.trimmingCharacters(in: .whitespacesAndNewlines), !liveName.isEmpty {
                resolvedName = liveName
            } else {
                resolvedName = existing?.displayName ?? item.id
            }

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
                    supportedReasoningEfforts: item.supportedReasoningEfforts
                        ?? existing?.supportedReasoningEfforts
                        ?? [],
                    outputModalities: item.outputModalities
                        ?? existing?.outputModalities
                        ?? ["text"]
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
            guard let decodedBytes = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
                  !decodedBytes.isEmpty else {
                throw ZDRImageGenerationError.encodingFailed
            }
            guard decodedBytes.count <= Self.maxCloudImageDownloadBytes else {
                throw ZDRTransportError.frameTooLarge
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
                (asyncBytes, response) = try await session.bytes(for: urlRequest)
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

            for try await byte in asyncBytes {
                try Task.checkCancellation()
                chunkBuffer.append(byte)

                // Process immediately at each newline or when buffer reaches 4 KiB.
                if byte == 0x0A || chunkBuffer.count >= 4096 {
                    let (chunks, reachedDone) = parser.ingest(chunkBuffer)
                    chunkBuffer.removeAll(keepingCapacity: true)

                    for chunk in chunks {
                        if ttftMs == nil {
                            let elapsed = ContinuousClock.now - startedAt
                            ttftMs = UInt64(max(0, elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000))
                        }
                        if case .usage(let u) = chunk {
                            totalOutputTokens = u.outputTokens
                        }
                        continuation.yield(.chunk(chunk))
                    }
                    if reachedDone {
                        break
                    }
                }
            }

            if !chunkBuffer.isEmpty {
                let (tailChunks, _) = parser.ingest(chunkBuffer)
                for chunk in tailChunks {
                    continuation.yield(.chunk(chunk))
                }
            }
            let (flushedChunks, _) = parser.flush()
            for chunk in flushedChunks {
                continuation.yield(.chunk(chunk))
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

    /// Strict HTTPS validator for remote image download URLs returned by `/v1/images/generations`.
    public static func validateImageDownloadURL(_ url: URL, allowLoopback: Bool = false) throws {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil,
              components.password == nil,
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              !host.isEmpty else {
            throw ZDRTransportError.insecureTransportBlocked
        }
        if scheme == "https" {
            return
        }
        if scheme == "http" && allowLoopback && isLoopbackHost(host) {
            return
        }
        throw ZDRTransportError.insecureTransportBlocked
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
            return try await session.data(for: request)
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
            (asyncBytes, response) = try await session.bytes(for: req)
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
        return buffer
    }

    private func mapImageHTTPStatus(
        _ statusCode: Int,
        headers: HTTPURLResponse,
        allowUnserved404: Bool
    ) -> ZDRTransportError {
        switch statusCode {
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
