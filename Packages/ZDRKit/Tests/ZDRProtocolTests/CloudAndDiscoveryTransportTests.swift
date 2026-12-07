import Foundation
import Testing
@testable import ZDRProtocol
import ZDRCrypto

// MARK: - Deterministic URLProtocol Stub for ZDRCloudTransport Tests

private final class MockHandlerRegistry: @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private let lock = NSLock()
    private var handlers: [String: Handler] = [:]

    func register(id: String, handler: @escaping Handler) {
        lock.lock()
        defer { lock.unlock() }
        handlers[id] = handler
    }

    func unregister(id: String) {
        lock.lock()
        defer { lock.unlock() }
        handlers.removeValue(forKey: id)
    }

    func handler(for host: String) -> Handler? {
        lock.lock()
        defer { lock.unlock() }
        return handlers[host]
    }
}

private final class MockCloudURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = MockHandlerRegistry.Handler

    private static let registry = MockHandlerRegistry()

    static func register(id: String, handler: @escaping Handler) {
        registry.register(id: id, handler: handler)
    }

    static func unregister(id: String) {
        registry.unregister(id: id)
    }

    private static func handler(for request: URLRequest) -> Handler? {
        guard let host = request.url?.host else { return nil }
        return registry.handler(for: host)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        handler(for: request) != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.handler(for: request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty {
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class CounterBox: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var recordedIdempotencyKeys: [String] = []

    func increment(idempotencyKey: String? = nil) -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        if let idempotencyKey {
            recordedIdempotencyKeys.append(idempotencyKey)
        }
        return count
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    var idempotencyKeys: [String] {
        lock.lock()
        defer { lock.unlock() }
        return recordedIdempotencyKeys
    }
}

@Suite("ZDRCloudTransport, SSE Parser & Bonjour Discovery")
struct CloudAndDiscoveryTransportTests {
    private func makeMockedTransport(
        hostID: String,
        handler: @escaping MockCloudURLProtocol.Handler
    ) throws -> ZDRCloudTransport {
        MockCloudURLProtocol.register(id: hostID, handler: handler)
        let session = ZDRURLSessionFactory.makeEphemeralTLS13Session(
            protocolClasses: [MockCloudURLProtocol.self]
        )
        let origin = URL(string: "https://\(hostID)")!
        return try ZDRCloudTransport(
            appOrigin: origin,
            apiOrigin: origin,
            apiKey: "zdr_test_key_0123456789abcdef0123456789",
            session: session
        )
    }

    @Test("Rejects cleartext HTTP off-loopback")
    func rejectsCleartextHTTP() {
        #expect(throws: ZDRTransportError.insecureTransportBlocked) {
            _ = try ZDRCloudTransport(
                appOrigin: URL(string: "http://zdr.sh")!,
                apiOrigin: URL(string: "https://api.zdr.sh")!
            )
        }
    }

    @Test("Fail-closed X-Token-Retention gate blocks missing and standard headers before yielding any byte")
    func failClosedRetentionGate() async throws {
        let sseBody = Data(
            "data: {\"choices\":[{\"delta\":{\"content\":\"Secret leak if yielded!\"}}]}\n\ndata: [DONE]\n\n".utf8
        )

        // 1. Missing X-Token-Retention
        let hostMissing = "zdr-missing-\(UUID().uuidString.lowercased()).test"
        defer { MockCloudURLProtocol.unregister(id: hostMissing) }
        let transportMissing = try makeMockedTransport(hostID: hostMissing) { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/event-stream"]
            )!
            return (resp, sseBody)
        }

        var receivedMissing: [CloudStreamEvent] = []
        do {
            for try await ev in transportMissing.streamChatCompletion(
                CloudChatRequest(messages: [CloudChatMessage(role: .user, content: "Hi")])
            ) {
                receivedMissing.append(ev)
            }
            Issue.record("Expected zdrRetentionUnverified error when header is missing")
        } catch let err as ZDRTransportError {
            #expect(err == .zdrRetentionUnverified)
        }
        #expect(receivedMissing.isEmpty)

        // 2. X-Token-Retention: standard
        let hostStandard = "zdr-std-\(UUID().uuidString.lowercased()).test"
        defer { MockCloudURLProtocol.unregister(id: hostStandard) }
        let transportStandard = try makeMockedTransport(hostID: hostStandard) { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "text/event-stream",
                    "X-Token-Retention": "standard"
                ]
            )!
            return (resp, sseBody)
        }

        var receivedStd: [CloudStreamEvent] = []
        do {
            for try await ev in transportStandard.streamChatCompletion(
                CloudChatRequest(messages: [CloudChatMessage(role: .user, content: "Hi")])
            ) {
                receivedStd.append(ev)
            }
            Issue.record("Expected zdrRetentionUnverified error for standard retention")
        } catch let err as ZDRTransportError {
            #expect(err == .zdrRetentionUnverified)
        }
        #expect(receivedStd.isEmpty)

        // 3. X-Token-Retention: zero & zdr succeed
        for allowedValue in ["zero", "zdr"] {
            let hostOK = "zdr-ok-\(allowedValue)-\(UUID().uuidString.lowercased()).test"
            defer { MockCloudURLProtocol.unregister(id: hostOK) }
            let transportOK = try makeMockedTransport(hostID: hostOK) { req in
                #expect(req.value(forHTTPHeaderField: "X-ZDR-Zero-Retention") == "true")
                #expect(req.value(forHTTPHeaderField: "Idempotency-Key")?.hasPrefix("zdr-req-") == true)
                let resp = HTTPURLResponse(
                    url: req.url!,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "text/event-stream",
                        "X-Token-Retention": allowedValue,
                        "X-Token-Cost": "0.0012",
                        "X-Token-Saved": "0.0004"
                    ]
                )!
                return (resp, sseBody)
            }

            var chunks: [StreamChunk] = []
            var verifiedMeta = false
            for try await ev in transportOK.streamChatCompletion(
                CloudChatRequest(messages: [CloudChatMessage(role: .user, content: "Hi")])
            ) {
                if case .meta(let m) = ev, m.isVerifiedZDR {
                    verifiedMeta = true
                } else if case .chunk(let c) = ev {
                    chunks.append(c)
                }
            }
            #expect(verifiedMeta)
            #expect(chunks.contains(.textDelta(index: 0, delta: "Secret leak if yielded!")))
        }
    }

    @Test("Streaming SSE accepts Trailer-declared X-Token-Retention and canonical api.zdr.sh no-store SSE while failing closed on non-ZDR or non-SSE")
    func streamingTrailerAndCanonicalGatewayRetention() async throws {
        let sseBody = Data(
            "data: {\"choices\":[{\"delta\":{\"content\":\"Streamed cleanly\"}}]}\n\ndata: [DONE]\n\n".utf8
        )

        // 1. Streaming SSE with Trailer: X-Token-Retention (matches rackduckai Go gateway relay.go)
        let hostTrailer = "zdr-trailer-\(UUID().uuidString.lowercased()).test"
        defer { MockCloudURLProtocol.unregister(id: hostTrailer) }
        let transportTrailer = try makeMockedTransport(hostID: hostTrailer) { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "text/event-stream",
                    "Cache-Control": "no-store",
                    "Trailer": "X-Token-Cost, X-Token-Units, X-Token-Retention, X-Token-Model"
                ]
            )!
            return (resp, sseBody)
        }

        var trailerText = ""
        var trailerVerified = false
        for try await ev in transportTrailer.streamChatCompletion(
            CloudChatRequest(messages: [CloudChatMessage(role: .user, content: "Hi")])
        ) {
            if case .meta(let m) = ev, m.isVerifiedZDR { trailerVerified = true }
            if case .chunk(.textDelta(_, let d)) = ev { trailerText.append(d) }
        }
        #expect(trailerVerified)
        #expect(trailerText == "Streamed cleanly")

        // 2. Canonical https://api.zdr.sh SSE with Cache-Control: no-store (HTTP/2 Caddy stripped Trailer)
        let canonicalOrigin = URL(string: "https://api.zdr.sh")!
        let canonicalOKResp = HTTPURLResponse(
            url: canonicalOrigin.appendingPathComponent("v1/chat/completions"),
            statusCode: 200,
            httpVersion: "HTTP/2",
            headerFields: [
                "Content-Type": "text/event-stream",
                "Cache-Control": "no-store"
            ]
        )!
        let verifiedCanonical = ZDRCloudTransport.verifyStreamingZDRHeaders(
            canonicalOKResp,
            parsedMeta: ZDRCloudTransport.parseZDRHeaders(canonicalOKResp),
            apiOrigin: canonicalOrigin
        )
        #expect(verifiedCanonical?.isVerifiedZDR == true)

        // 3. Canonical https://api.zdr.sh with explicit non-ZDR header STILL fails closed
        let canonicalBadHeaderResp = HTTPURLResponse(
            url: canonicalOrigin.appendingPathComponent("v1/chat/completions"),
            statusCode: 200,
            httpVersion: "HTTP/2",
            headerFields: [
                "Content-Type": "text/event-stream",
                "Cache-Control": "no-store",
                "X-Token-Retention": "standard"
            ]
        )!
        #expect(
            ZDRCloudTransport.verifyStreamingZDRHeaders(
                canonicalBadHeaderResp,
                parsedMeta: ZDRCloudTransport.parseZDRHeaders(canonicalBadHeaderResp),
                apiOrigin: canonicalOrigin
            ) == nil
        )

        // 4. Canonical https://api.zdr.sh non-SSE JSON response missing X-Token-Retention STILL fails closed
        let canonicalJSONResp = HTTPURLResponse(
            url: canonicalOrigin.appendingPathComponent("v1/chat/completions"),
            statusCode: 200,
            httpVersion: "HTTP/2",
            headerFields: [
                "Content-Type": "application/json",
                "Cache-Control": "no-store"
            ]
        )!
        #expect(
            ZDRCloudTransport.verifyStreamingZDRHeaders(
                canonicalJSONResp,
                parsedMeta: ZDRCloudTransport.parseZDRHeaders(canonicalJSONResp),
                apiOrigin: canonicalOrigin
            ) == nil
        )
    }

    @Test("fetchModels parses live 1M context_window and filters embedding models")
    func fetchModelsParsesLiveContextWindow() async throws {
        let host = "zdr-models-\(UUID().uuidString.lowercased()).test"
        defer { MockCloudURLProtocol.unregister(id: host) }

        let json = """
        {
          "object": "list",
          "data": [
            {
              "id": "deepseek-dgx",
              "name": "DeepSeek DGX",
              "context_window": 1048576,
              "context_length": 1048576,
              "max_output_tokens": 393216,
              "output_modalities": [],
              "input_eur_per_1m": 0.06,
              "output_eur_per_1m": 0.24
            },
            {
              "id": "text-embedding-3-small",
              "name": "Text Embedding 3 Small",
              "context_window": 8191,
              "output_modalities": ["embedding"]
            }
          ]
        }
        """
        let transport = try makeMockedTransport(hostID: host) { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (resp, Data(json.utf8))
        }

        let models = try await transport.fetchModels()
        #expect(models.count == 1)
        #expect(models[0].id == "deepseek-dgx")
        #expect(models[0].displayName == "DeepSeek DGX")
        #expect(models[0].contextWindow == 1_048_576)
        #expect(models[0].maxOutputTokens == 393_216)
    }

    @Test("verifyAPIKey rejects 401 and accepts 200; reasoning effort normalizes cleanly per model")
    @MainActor
    func apiKeyVerificationAndReasoningEffortNormalization() async throws {
        let host = "zdr-verifykey-\(UUID().uuidString.lowercased()).test"
        defer { MockCloudURLProtocol.unregister(id: host) }

        let transport = try makeMockedTransport(hostID: host) { req in
            let auth = req.value(forHTTPHeaderField: "Authorization") ?? ""
            if auth == "Bearer zdr_valid_key_1234567890" {
                return (
                    HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!,
                    Data("{\"data\":[]}".utf8)
                )
            }
            return (
                HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: "HTTP/1.1", headerFields: nil)!,
                Data("{\"error\":\"unauthorized\"}".utf8)
            )
        }

        do {
            try await transport.verifyAPIKey("zdr_invalid_key_00000000")
            Issue.record("Expected unauthorized for invalid API key")
        } catch let err as ZDRTransportError {
            #expect(err == .unauthorized)
        }

        try await transport.verifyAPIKey("zdr_valid_key_1234567890")

        let coordinator = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            cloudTransport: transport
        )
        coordinator.reasoningEffort = .medium
        #expect(coordinator.effectiveCloudReasoningEffort(for: "deepseek-dgx") == .high)
        #expect(coordinator.effectiveCloudReasoningEffort(for: "glm-5.3-flash") == .off)
        coordinator.reasoningEffort = .low
        #expect(coordinator.effectiveCloudReasoningEffort(for: "deepseek-dgx") == .low)
        coordinator.reasoningEffort = .off
        #expect(coordinator.effectiveCloudReasoningEffort(for: "deepseek-dgx") == .off)
    }

    @Test("503 zdr_unavailable fails closed immediately without retrying")
    func status503ZdrUnavailableNeverRetries() async throws {
        let counter = CounterBox()
        let host = "zdr-503-\(UUID().uuidString.lowercased()).test"
        defer { MockCloudURLProtocol.unregister(id: host) }

        let transport = try makeMockedTransport(hostID: host) { req in
            _ = counter.increment()
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 503,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            let body = Data("{\"error\":{\"code\":\"zdr_unavailable\",\"message\":\"No ZDR route\"}}".utf8)
            return (resp, body)
        }

        do {
            for try await _ in transport.streamChatCompletion(
                CloudChatRequest(messages: [CloudChatMessage(role: .user, content: "Hi")])
            ) {}
            Issue.record("Expected zdrRouteUnavailable")
        } catch let err as ZDRTransportError {
            #expect(err == .zdrRouteUnavailable)
        }
        #expect(counter.value == 1)
    }

    @Test("x-should-retry: false prevents retry while transient 502 retries with identical Idempotency-Key")
    func retryPolicyAndIdempotencyKey() async throws {
        // 1. x-should-retry: false on 503 does not retry
        let noRetryCounter = CounterBox()
        let hostNoRetry = "zdr-noretry-\(UUID().uuidString.lowercased()).test"
        defer { MockCloudURLProtocol.unregister(id: hostNoRetry) }
        let noRetryTransport = try makeMockedTransport(hostID: hostNoRetry) { req in
            _ = noRetryCounter.increment()
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 503,
                httpVersion: "HTTP/1.1",
                headerFields: ["x-should-retry": "false"]
            )!
            return (resp, Data("temporary error".utf8))
        }
        do {
            for try await _ in noRetryTransport.streamChatCompletion(
                CloudChatRequest(messages: [CloudChatMessage(role: .user, content: "Hi")])
            ) {}
            Issue.record("Expected serverError")
        } catch let err as ZDRTransportError {
            #expect(err == .serverError(statusCode: 503))
        }
        #expect(noRetryCounter.value == 1)

        // 2. Transient 502 retries with same Idempotency-Key and succeeds on attempt 2
        let retryCounter = CounterBox()
        let hostRetry = "zdr-retry-\(UUID().uuidString.lowercased()).test"
        defer { MockCloudURLProtocol.unregister(id: hostRetry) }
        let retryTransport = try makeMockedTransport(hostID: hostRetry) { req in
            let attempt = retryCounter.increment(idempotencyKey: req.value(forHTTPHeaderField: "Idempotency-Key"))
            if attempt == 1 {
                let resp = HTTPURLResponse(url: req.url!, statusCode: 502, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (resp, Data("bad gateway".utf8))
            }
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["X-Token-Retention": "zero"]
            )!
            return (resp, Data("data: {\"choices\":[{\"delta\":{\"content\":\"Recovered\"}}]}\n\ndata: [DONE]\n\n".utf8))
        }

        var gotText = ""
        for try await ev in retryTransport.streamChatCompletion(
            CloudChatRequest(messages: [CloudChatMessage(role: .user, content: "Hi")])
        ) {
            if case .chunk(.textDelta(_, let delta)) = ev {
                gotText.append(delta)
            }
        }
        #expect(gotText == "Recovered")
        #expect(retryCounter.value == 2)
        #expect(retryCounter.idempotencyKeys.count == 2)
        #expect(retryCounter.idempotencyKeys[0] == retryCounter.idempotencyKeys[1])
    }

    @Test("SSE parser handles reasoning_content, content, tool_calls, usage, [DONE], and split UTF-8 chunks")
    func sseParserComprehensive() {
        var parser = ZDRSSEParser()
        let fullStream = """
        data: {"choices":[{"index":0,"delta":{"reasoning_content":"Thinking..."}}]}

        data: {"choices":[{"index":0,"delta":{"content":"Hello 🌍"}}]}

        data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_1","function":{"name":"read","arguments":"{\\"path\\":"}}]}}]}

        data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\\"README.md\\"}"}}]}}]}

        data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":100,"completion_tokens":25,"prompt_tokens_details":{"cached_tokens":40},"completion_tokens_details":{"reasoning_tokens":10}}}

        data: [DONE]

        """
        let rawBytes = Data(fullStream.utf8)

        // Feed in tiny 7-byte slices to split multi-byte UTF-8 and JSON lines across packets!
        var collected: [StreamChunk] = []
        var sawDone = false
        var offset = 0
        while offset < rawBytes.count {
            let end = min(offset + 7, rawBytes.count)
            let slice = rawBytes.subdata(in: offset..<end)
            let (chunks, done) = parser.ingest(slice)
            collected.append(contentsOf: chunks)
            if done { sawDone = true }
            offset = end
        }

        #expect(sawDone)
        #expect(collected.contains(.reasoningDelta(index: 0, delta: "Thinking...")))
        #expect(collected.contains(.textDelta(index: 0, delta: "Hello 🌍")))
        #expect(collected.contains(.toolCallDelta(index: 0, id: "call_1", name: "read", argumentsDelta: "{\"path\":")))
        #expect(collected.contains(.toolCallDelta(index: 0, id: nil, name: nil, argumentsDelta: "\"README.md\"}")))
        #expect(collected.contains(.finish(reason: .toolCalls)))
        #expect(
            collected.contains(
                .usage(
                    usage: TokenUsage(
                        inputUncached: 60,
                        cacheRead: 40,
                        cacheWrite: 0,
                        outputTokens: 25,
                        reasoningTokens: 10
                    )
                )
            )
        )
    }

    @Test("Device Login enforces strict https://zdr.sh/app/device verification URI and handles 404 fallback + polling")
    func deviceLoginSecurityAndFallback() async throws {
        // Phishing, traversal, userinfo, custom port, and Bidi/control URI rejections (F-05)
        let badVerificationURIs = [
            "https://evil.example/app/device?code=1234",
            "http://zdr.sh/app/device?code=1234",
            "https://zdr.sh/phish",
            "https://zdr.sh/app/device-evil?code=1234",
            "https://zdr.sh/app/device/../../evil?code=1234",
            "https://zdr.sh/app/device/%2e%2e/evil",
            "https://zdr.sh/app/device/%2E%2E/evil",
            "https://user:pass@zdr.sh/app/device?code=1234",
            "https://user@zdr.sh/app/device?code=1234",
            "https://zdr.sh:8443/app/device?code=1234",
            "https://zdr.sh/app/device%5cevil",
            "https://zdr.sh/app/device?code=A\u{202E}B"
        ]
        for bad in badVerificationURIs {
            #expect(throws: ZDRTransportError.invalidVerificationURL) {
                _ = try ZDRCloudTransport.validateVerificationURI(bad)
            }
        }
        let valid = try ZDRCloudTransport.validateVerificationURI("https://zdr.sh/app/device?code=ZDRX-9912")
        #expect(valid.host == "zdr.sh")
        let validSub = try ZDRCloudTransport.validateVerificationURI("https://zdr.sh/app/device/confirm?code=ZDRX-9912")
        #expect(validSub.path == "/app/device/confirm")

        // 404 fallback + polling status codes
        let pollStep = CounterBox()
        let host = "zdr-devlogin-\(UUID().uuidString.lowercased()).test"
        defer { MockCloudURLProtocol.unregister(id: host) }

        let transport = try makeMockedTransport(hostID: host) { req in
            let path = req.url?.path ?? ""
            if path == "/api/cli/device" {
                return (HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!, Data())
            }
            if path == "/v1/cli/login" {
                let body = """
                {"device_code":"dev_1","user_code":"ZDRX-4411","verify_url":"https://zdr.sh/app/device","expires_in":600,"interval_s":3}
                """
                return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data(body.utf8))
            }
            if path == "/api/cli/device/token" {
                let step = pollStep.increment()
                switch step {
                case 1:
                    return (HTTPURLResponse(url: req.url!, statusCode: 428, httpVersion: "HTTP/1.1", headerFields: nil)!, Data())
                case 2:
                    return (HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: "HTTP/1.1", headerFields: ["Retry-After": "9"])!, Data())
                case 3:
                    return (HTTPURLResponse(url: req.url!, statusCode: 409, httpVersion: "HTTP/1.1", headerFields: nil)!, Data())
                default:
                    let body = """
                    {"api_key":"zdr_live_token_123456","account_name":"alessandro","base_url":"https://api.zdr.sh/v1/"}
                    """
                    return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data(body.utf8))
                }
            }
            return (HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!, Data())
        }

        let started = try await transport.startDeviceLogin(clientName: "ZDR iOS")
        #expect(started.userCode == "ZDRX-4411")
        #expect(started.verificationURIComplete == "https://zdr.sh/app/device?code=ZDRX-4411")

        #expect(try await transport.pollDeviceLogin(deviceCode: "dev_1") == .pending)
        #expect(try await transport.pollDeviceLogin(deviceCode: "dev_1") == .slowDown(intervalSeconds: 9))
        #expect(try await transport.pollDeviceLogin(deviceCode: "dev_1") == .keyLimitReached)
        #expect(
            try await transport.pollDeviceLogin(deviceCode: "dev_1")
                == .approved(apiKey: "zdr_live_token_123456", accountName: "alessandro", baseURL: "https://api.zdr.sh")
        )
    }

    @Test("BonjourHarnessDiscovery parses valid TXT records and rejects spoofed or malformed entries")
    func bonjourTXTParsing() {
        let hidBytes = Data((0..<16).map { UInt8($0 + 1) })
        let hidB64 = ZDRBase64URL.encode(hidBytes)

        let peer = BonjourHarnessDiscovery.parseTXTRecord(
            [
                "v": "1",
                "hid": hidB64,
                "fp8": "A1B2C3D4",
                "kind": "desktop",
                "name": "MacBook\u{202E} Pro"
            ],
            serviceName: "macbook"
        )
        #expect(peer != nil)
        #expect(peer?.harnessID == "hns-0102030405060708090a0b0c0d0e0f10")
        #expect(peer?.fingerprintPrefix8 == "a1b2c3d4")
        #expect(peer?.kind == .desktop)
        #expect(peer?.displayName == "MacBook Pro") // Bidi override stripped!

        // Reject wrong version, bad fp8, unknown kind, wrong hid length
        #expect(BonjourHarnessDiscovery.parseTXTRecord(["v": "2", "hid": hidB64, "fp8": "a1b2c3d4", "kind": "cli"]) == nil)
        #expect(BonjourHarnessDiscovery.parseTXTRecord(["v": "1", "hid": hidB64, "fp8": "zzzzzzzz", "kind": "cli"]) == nil)
        #expect(BonjourHarnessDiscovery.parseTXTRecord(["v": "1", "hid": hidB64, "fp8": "a1b2c3d4", "kind": "unknown"]) == nil)
        #expect(BonjourHarnessDiscovery.parseTXTRecord(["v": "1", "hid": "AQID", "fp8": "a1b2c3d4", "kind": "cli"]) == nil)
    }
}
