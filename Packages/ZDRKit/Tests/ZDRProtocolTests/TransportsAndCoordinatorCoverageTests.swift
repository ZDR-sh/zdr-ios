import CoreGraphics
import CryptoKit
import Foundation
import Network
import Testing
#if canImport(ImagePlayground)
import ImagePlayground
#endif
@testable import ZDRProtocol
import ZDRCrypto

// MARK: - Local URLProtocol Stub for Exhaustive HTTP Coverage

private final class CovHTTPRegistry: @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    private let lock = NSLock()
    private var handlers: [String: Handler] = [:]

    func register(host: String, handler: @escaping Handler) {
        lock.withLock { handlers[host] = handler }
    }

    func unregister(host: String) {
        _ = lock.withLock { handlers.removeValue(forKey: host) }
    }

    func handler(for host: String) -> Handler? {
        lock.withLock { handlers[host] }
    }
}

private final class CovHTTPURLProtocol: URLProtocol, @unchecked Sendable {
    private static let registry = CovHTTPRegistry()

    static func register(host: String, handler: @escaping CovHTTPRegistry.Handler) {
        registry.register(host: host, handler: handler)
    }

    static func unregister(host: String) {
        registry.unregister(host: host)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return registry.handler(for: host) != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let host = request.url?.host, let handler = Self.registry.handler(for: host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        do {
            let (resp, data) = try handler(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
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

// MARK: - Scripted Mock HarnessTransport & Biometric Gate for Coordinator Coverage

private final class CovMockBiometricGate: BiometricAuthenticating, @unchecked Sendable {
    let result: Result<Bool, Error>
    init(_ result: Result<Bool, Error>) { self.result = result }
    func confirmHighRiskApproval(reason: String) async throws -> Bool {
        _ = reason
        return try result.get()
    }
}

private final class CovMockHarnessTransport: HarnessTransport, @unchecked Sendable {
    let mode: HarnessTransportMode
    let stateStream: AsyncStream<TransportConnectionState>
    let eventStream: AsyncThrowingStream<ServerEvent, Error>

    private let stateCont: AsyncStream<TransportConnectionState>.Continuation
    private let eventCont: AsyncThrowingStream<ServerEvent, Error>.Continuation
    private let lock = NSLock()
    var connectError: Error?
    var sendHandler: (@Sendable (ClientCommand, String) throws -> ServerEvent)?
    var sentCommands: [ClientCommand] = []

    init(mode: HarnessTransportMode = .remoteLAN(harnessID: "hns-mock", endpoint: "192.168.1.9:4195")) {
        self.mode = mode
        let (sStream, sCont) = AsyncStream<TransportConnectionState>.makeStream()
        let (eStream, eCont) = AsyncThrowingStream<ServerEvent, Error>.makeStream()
        self.stateStream = sStream
        self.stateCont = sCont
        self.eventStream = eStream
        self.eventCont = eCont
    }

    func connect() async throws {
        if let err = lock.withLock({ connectError }) {
            throw err
        }
        stateCont.yield(.connected(serverVersion: "0.1.0", zdrEnforced: true))
    }

    func disconnect() async {
        stateCont.yield(.disconnected)
        stateCont.finish()
        eventCont.finish()
    }

    func send(_ command: ClientCommand, requestID: String) async throws -> ServerEvent {
        let handler = lock.withLock { () -> (@Sendable (ClientCommand, String) throws -> ServerEvent)? in
            sentCommands.append(command)
            return sendHandler
        }
        if let handler {
            return try handler(command, requestID)
        }
        return .workbenchState(snapshot: WorkbenchState())
    }

    func emitState(_ state: TransportConnectionState) {
        stateCont.yield(state)
    }

    func emitEvent(_ event: ServerEvent) {
        eventCont.yield(event)
    }

    func failEvents(with error: Error) {
        eventCont.finish(throwing: error)
    }
}

// MARK: - In-Memory Remote WebSocket Pair for RemotePQC Edge Cases

private actor CovMemorySocket: RemoteWebSocketLink {
    private var incoming: [RemoteSocketMessage] = []
    private var waiters: [CheckedContinuation<RemoteSocketMessage, Error>] = []
    private var closed = false
    private weak var peer: CovMemorySocket?

    func link(_ other: CovMemorySocket) { self.peer = other }

    func enqueue(_ msg: RemoteSocketMessage) {
        guard !closed else { return }
        if !waiters.isEmpty {
            waiters.removeFirst().resume(returning: msg)
        } else {
            incoming.append(msg)
        }
    }

    func send(_ message: RemoteSocketMessage) async throws {
        guard !closed, let peer else { throw ZDRTransportError.notConnected }
        await peer.enqueue(message)
    }

    func receive() async throws -> RemoteSocketMessage {
        if !incoming.isEmpty { return incoming.removeFirst() }
        if closed { throw ZDRTransportError.notConnected }
        return try await withCheckedThrowingContinuation { waiters.append($0) }
    }

    func close() async {
        guard !closed else { return }
        closed = true
        let pending = waiters
        waiters.removeAll()
        for w in pending { w.resume(throwing: ZDRTransportError.notConnected) }
    }
}

private final class CovConnector: RemoteWebSocketConnector, @unchecked Sendable {
    let handler: @Sendable (RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink
    init(_ handler: @escaping @Sendable (RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink) {
        self.handler = handler
    }
    func connect(to candidate: RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink {
        try await handler(candidate)
    }
}

private final class CovPathMonitor: RemoteNetworkPathMonitoring, @unchecked Sendable {
    let pathStream: AsyncStream<RemoteNetworkPathSnapshot>
    private let cont: AsyncStream<RemoteNetworkPathSnapshot>.Continuation
    init() {
        let (s, c) = AsyncStream<RemoteNetworkPathSnapshot>.makeStream()
        self.pathStream = s
        self.cont = c
    }
    func start() {}
    func stop() { cont.finish() }
    func yield(_ snapshot: RemoteNetworkPathSnapshot) { cont.yield(snapshot) }
}

private func makeLargeSyntheticPNG(width: Int, height: Int) -> Data {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    // High-frequency noise pattern so PNG/JPEG stays large enough to trigger scaling loop.
    for y in stride(from: 0, to: height, by: 4) {
        for x in stride(from: 0, to: width, by: 4) {
            let r = CGFloat((x * 17 ^ y * 31) & 0xFF) / 255.0
            let g = CGFloat((x * 43 + y * 13) & 0xFF) / 255.0
            let b = CGFloat((x * 7 ^ y * 59) & 0xFF) / 255.0
            ctx.setFillColor(red: r, green: g, blue: b, alpha: 1.0)
            ctx.fill(CGRect(x: x, y: y, width: 4, height: 4))
        }
    }
    let img = ctx.makeImage()!
    return (try? OnDeviceImageGenerator.encodePNG(from: img)) ?? Data()
}

// MARK: - Suite

@Suite("Transports, Bonjour, ImageGenerator & Coordinator Deep Branch Coverage")
struct TransportsAndCoordinatorCoverageTests {

    // MARK: - BonjourHarnessDiscovery Coverage

    @Test("BonjourHarnessDiscovery covers TXT extraction, validation edge cases, sorting, peer lookup, start/stop")
    func bonjourFullCoverage() async {
        #expect(DiscoveredHarnessKind.cli.displayName == "CLI")
        #expect(DiscoveredHarnessKind.desktop.displayName == "Desktop")

        let hid16 = Data(0..<16)
        let hidB64 = hid16.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")

        // NWTXTRecord extraction
        var txtRecord = NWTXTRecord()
        txtRecord["v"] = "1"
        txtRecord["hid"] = hidB64
        txtRecord["fp8"] = "DEADBEEF"
        txtRecord["kind"] = "desktop"
        txtRecord["name"] = "Studio"
        let extracted = BonjourHarnessDiscovery.extractTXTDictionary(from: txtRecord)
        #expect(extracted["v"] == "1")
        #expect(extracted["kind"] == "desktop")

        // Validation rejections
        #expect(BonjourHarnessDiscovery.parseTXTRecord(["v": "2", "hid": hidB64, "fp8": "deadbeef", "kind": "cli"]) == nil)
        #expect(BonjourHarnessDiscovery.parseTXTRecord(["v": "1", "hid": "", "fp8": "deadbeef", "kind": "cli"]) == nil)
        #expect(BonjourHarnessDiscovery.parseTXTRecord(["v": "1", "hid": "abc=", "fp8": "deadbeef", "kind": "cli"]) == nil)
        #expect(BonjourHarnessDiscovery.parseTXTRecord(["v": "1", "hid": "a", "fp8": "deadbeef", "kind": "cli"]) == nil)
        #expect(BonjourHarnessDiscovery.parseTXTRecord(["v": "1", "hid": "AAAA", "fp8": "deadbeef", "kind": "cli"]) == nil)
        #expect(BonjourHarnessDiscovery.parseTXTRecord(["v": "1", "hid": hidB64, "fp8": "short", "kind": "cli"]) == nil)
        #expect(BonjourHarnessDiscovery.parseTXTRecord(["v": "1", "hid": hidB64, "fp8": "zzzzzzzz", "kind": "cli"]) == nil)
        #expect(BonjourHarnessDiscovery.parseTXTRecord(["v": "1", "hid": hidB64, "fp8": "deadbeef", "kind": "mobile"]) == nil)

        // Name sanitization: strips controls, bidi, zero-width, Unicode tags, and caps at 32 scalars; fallback to default
        let dirtyName = "\u{0007}\u{202E}\u{200E}\u{200B}\u{E0001}VeryLongComputerNameThatExceedsThirtyTwoScalarsEasily"
        let parsedDirty = BonjourHarnessDiscovery.parseTXTRecord(
            ["v": "1", "hid": hidB64, "fp8": "ABCDEF01", "kind": "cli", "name": dirtyName],
            serviceName: "svc",
            endpoint: .hostPort(host: "127.0.0.1", port: 4195)
        )
        #expect(parsedDirty?.displayName.unicodeScalars.count == 32)
        #expect(parsedDirty?.fingerprintPrefix8 == "abcdef01")

        let fallbackPeer = BonjourHarnessDiscovery.parseTXTRecord(
            ["v": "1", "hid": hidB64, "fp8": "01234567", "kind": "desktop", "name": "\u{200B}"],
            serviceName: ""
        )
        #expect(fallbackPeer?.displayName == "Paired computer")

        // Actor peer store, sorting (different names + tie-breaker by harnessID), start/stop
        let discovery = BonjourHarnessDiscovery()
        let p1 = DiscoveredHarnessPeer(
            harnessID: "hns-2", harnessIDBase64URL: "a", fingerprintPrefix8: "00000001",
            kind: .cli, displayName: "Zeta", serviceName: "Zeta", endpointDescription: "1.1.1.1"
        )
        let p2 = DiscoveredHarnessPeer(
            harnessID: "hns-1", harnessIDBase64URL: "b", fingerprintPrefix8: "00000002",
            kind: .desktop, displayName: "Alpha", serviceName: "Alpha", endpointDescription: "1.1.1.2"
        )
        let p3 = DiscoveredHarnessPeer(
            harnessID: "hns-0", harnessIDBase64URL: "c", fingerprintPrefix8: "00000003",
            kind: .cli, displayName: "Alpha", serviceName: "Alpha", endpointDescription: "1.1.1.3"
        )
        #expect(p1.id == "hns-2")
        #expect(p1 == p1)
        #expect(p1 != p2)

        await discovery.replacePeers([p1, p2, p3])
        let sorted = await discovery.currentPeers()
        #expect(sorted.map(\.harnessID) == ["hns-0", "hns-1", "hns-2"])
        #expect(await discovery.peer(forHarnessID: "hns-1") == p2)

        await discovery.start()
        await discovery.start() // idempotent
        await discovery.handleStopped()
        await discovery.stop()
        #expect(await discovery.currentPeers().isEmpty)
    }

    // MARK: - OnDeviceImageGenerator Coverage

    @Test("OnDeviceImageGenerator covers style/error mapping, JPEG scaling, Codable defaults, and empty prompt guard")
    func imageGeneratorFullCoverage() async throws {
        #expect(ZDRImageStyle.illustration.id == "illustration")

        // GeneratedImageItem Codable defaults
        let minItemJSON = "{\"id\":\"img-1\",\"prompt\":\"Lake\"}"
        let decodedItem = try JSONDecoder().decode(GeneratedImageItem.self, from: Data(minItemJSON.utf8))
        #expect(decodedItem.style == .illustration)
        #expect(decodedItem.isGenerating == false)

        // AttachedPhotoItem boundedJPEGData: empty -> nil, small -> passthrough, large real PNG -> scaled JPEG, impossible limit -> nil
        #expect(AttachedPhotoItem.boundedJPEGData(from: Data()) == nil)
        let small = Data([0xFF, 0xD8, 0xFF, 0xD9])
        #expect(AttachedPhotoItem.boundedJPEGData(from: small) == small)

        let largePNG = makeLargeSyntheticPNG(width: 900, height: 900)
        #expect(largePNG.count > 2_000)
        let targetBudget = max(4_000, largePNG.count - 500)
        // Use an oversized raw payload or real PNG with budget < raw size to force scaling/JPEG re-encoding.
        let sampleLandscape = OnDeviceImageGenerator.makeSampleArchitecturalLandscapePNG(size: 768)
        let scaled = AttachedPhotoItem.boundedJPEGData(from: sampleLandscape, maxBytes: max(10_000, sampleLandscape.count / 2))
        #expect(scaled != nil && (scaled?.count ?? Int.max) <= max(10_000, sampleLandscape.count / 2))
        _ = targetBudget
        #expect(AttachedPhotoItem.boundedJPEGData(from: largePNG, maxBytes: 10) == nil)

        // Empty prompt throws .emptyPrompt
        let generator = OnDeviceImageGenerator()
        do {
            _ = try await generator.generatePNG(prompt: "   ", style: .sketch)
            Issue.record("Expected emptyPrompt")
        } catch let err as ZDRImageGenerationError {
            #expect(err == .emptyPrompt)
        }

        // Calling live generatePNG in Simulator gracefully maps unavailable / error without crashing
        do {
            _ = try await generator.generatePNG(prompt: "A stone bridge", style: .illustration)
        } catch let err as ZDRImageGenerationError {
            #expect(!err.localizedDescription.isEmpty)
        } catch {
            // Acceptable if system throws another error
        }

        #if canImport(ImagePlayground)
        #expect(OnDeviceImageGenerator.mapStyle(.illustration) == .illustration)
        #expect(OnDeviceImageGenerator.mapStyle(.animation) == .animation)
        #expect(OnDeviceImageGenerator.mapStyle(.sketch) == .sketch)

        #expect(OnDeviceImageGenerator.mapCreatorError(.notSupported) == .unavailableOnDevice)
        #expect(OnDeviceImageGenerator.mapCreatorError(.unavailable) == .unavailableOnDevice)
        #expect(OnDeviceImageGenerator.mapCreatorError(.creationCancelled) == .cancelled)
        #expect(OnDeviceImageGenerator.mapCreatorError(.unsupportedLanguage) == .unsupportedLanguage)
        #expect(OnDeviceImageGenerator.mapCreatorError(.backgroundCreationForbidden) == .backgroundForbidden)
        #expect(OnDeviceImageGenerator.mapCreatorError(.faceInImageTooSmall) == .unsupportedPromptContent)
        #expect(OnDeviceImageGenerator.mapCreatorError(.unsupportedInputImage) == .unsupportedPromptContent)
        #expect(OnDeviceImageGenerator.mapCreatorError(.conceptsRequirePersonIdentity) == .unsupportedPromptContent)
        #expect(OnDeviceImageGenerator.mapCreatorError(.creationFailed) == .creationFailed)
        #endif
    }

    // MARK: - ZDRCloudTransport Deep Coverage

    @Test("ZDRSSEParser, URL/URI validators, classifyChatError, and buildChatBody cover every branch")
    func cloudTransportPureHelpersCoverage() throws {
        // SSE parser: comments, non-data lines, empty data, \r\n, reasoning, tool_calls, all finish reasons, usage, flush
        var parser = ZDRSSEParser()
        let rawSSE = """
        : keepalive comment\r
        event: message\r
        data:   \r
        data: not-json\r
        data: {"choices":[{"index":0,"delta":{"reasoning":"R1","content":"C1","tool_calls":[{"index":0,"id":"tc1","function":{"name":"read","arguments":"{\\"p\\":\\"a\\"}"}}]},"finish_reason":"stop"}]}\r
        data: {"choices":[{"finish_reason":"tool-calls"}]}\r
        data: {"choices":[{"finish_reason":"max_tokens"}]}\r
        data: {"choices":[{"finish_reason":"cancelled"}]}\r
        data: {"choices":[{"finish_reason":"error"}]}\r
        data: {"choices":[{"finish_reason":"unknown_reason"}]}\r
        data: {"usage":{"prompt_tokens":100,"completion_tokens":50,"prompt_tokens_details":{"cached_tokens":20},"completion_tokens_details":{"reasoning_tokens":10}}}\r
        data: {"choices":[{"delta":{"content":"tail"}}]}
        """
        let (chunks1, done1) = parser.ingest(Data(rawSSE.utf8))
        #expect(!done1)
        #expect(chunks1.contains(.reasoningDelta(index: 0, delta: "R1")))
        #expect(chunks1.contains(.textDelta(index: 0, delta: "C1")))
        #expect(chunks1.contains(.finish(reason: .stop)))
        #expect(chunks1.contains(.finish(reason: .toolCalls)))
        #expect(chunks1.contains(.finish(reason: .maxTokens)))
        #expect(chunks1.contains(.finish(reason: .aborted)))
        #expect(chunks1.contains(.finish(reason: .error)))
        #expect(chunks1.contains(.usage(usage: TokenUsage(inputUncached: 80, cacheRead: 20, cacheWrite: 0, outputTokens: 50, reasoningTokens: 10))))

        let (flushed, _) = parser.flush()
        #expect(flushed == [.textDelta(index: 0, delta: "tail")])
        #expect(parser.flush().chunks.isEmpty)

        // validateOriginURL
        #expect(throws: ZDRTransportError.invalidEndpointURL) {
            try ZDRCloudTransport.validateOriginURL(URL(string: "/relative/only")!)
        }
        #expect(throws: ZDRTransportError.insecureTransportBlocked) {
            try ZDRCloudTransport.validateOriginURL(URL(string: "http://api.zdr.sh")!)
        }
        try ZDRCloudTransport.validateOriginURL(URL(string: "http://127.0.0.1:8080")!, allowLoopback: true)

        // validateVerificationURI anti-phishing rejections
        let badURIs = [
            "",
            String(repeating: "a", count: 2050),
            "https://zdr.sh/app/\u{0007}device",
            "https://zdr.sh/app/\u{202E}device",
            "https://zdr.sh/app/\u{200B}device",
            "https://zdr.sh/app/\u{E0001}device",
            "https://user:pass@zdr.sh/app/device",
            "https://zdr.sh:8443/app/device",
            "https://zdr.sh/app/device/../admin",
            "https://zdr.sh/app/device/%2e%2e/admin",
            "https://zdr.sh/app/device\\foo",
            "https://zdr.sh/other/path",
            "https://evil.example/app/device"
        ]
        for uri in badURIs {
            #expect(throws: ZDRTransportError.invalidVerificationURL) {
                _ = try ZDRCloudTransport.validateVerificationURI(uri, allowLoopback: false)
            }
        }
        _ = try ZDRCloudTransport.validateVerificationURI("https://zdr.sh/app/device/confirm?code=123")
        _ = try ZDRCloudTransport.validateVerificationURI("http://127.0.0.1:9000/app/device", allowLoopback: true)

        // normalizeBaseURLString
        #expect(ZDRCloudTransport.normalizeBaseURLString("https://api.zdr.sh/v1///") == "https://api.zdr.sh")

        // classifyChatError all status codes
        #expect(ZDRCloudTransport.classifyChatError(statusCode: 401, body: "", retryAfterHeader: nil, explicitlyNoRetry: false).error == .unauthorized)
        #expect(ZDRCloudTransport.classifyChatError(statusCode: 402, body: "", retryAfterHeader: nil, explicitlyNoRetry: false).error == .insufficientBalance)
        let r429 = ZDRCloudTransport.classifyChatError(statusCode: 429, body: "", retryAfterHeader: "3", explicitlyNoRetry: false)
        #expect(r429.error == .rateLimited(retryAfterSeconds: 3) && r429.retryable == true)
        let r503 = ZDRCloudTransport.classifyChatError(statusCode: 503, body: "upstream busy", retryAfterHeader: nil, explicitlyNoRetry: false)
        #expect(r503.error == .serverError(statusCode: 503) && r503.retryable == true)
        #expect(ZDRCloudTransport.classifyChatError(statusCode: 400, body: "context length exceeded", retryAfterHeader: nil, explicitlyNoRetry: false).error == .contextWindowExceeded)
        #expect(ZDRCloudTransport.classifyChatError(statusCode: 400, body: "bad input", retryAfterHeader: nil, explicitlyNoRetry: false).error == .serverError(statusCode: 400))
        #expect(ZDRCloudTransport.classifyChatError(statusCode: 504, body: "", retryAfterHeader: nil, explicitlyNoRetry: true).retryable == false)
        #expect(ZDRCloudTransport.classifyChatError(statusCode: 418, body: "", retryAfterHeader: nil, explicitlyNoRetry: false).error == .serverError(statusCode: 418))

        // buildChatBody with effort, toolCallID, and tools
        let req = CloudChatRequest(
            model: "glm-5.3",
            messages: [CloudChatMessage(role: .tool, content: "ok", toolCallID: "tc-9")],
            effort: .high,
            maxTokens: 2048,
            fallbackModels: ["deepseek-dgx"],
            tools: [CloudToolDefinition(name: "read", description: "Read", parameters: .object(["type": .string("object")]))]
        )
        let body = try ZDRCloudTransport.buildChatBody(req)
        let obj = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(obj["reasoning_effort"] as? String == "high")
        #expect((obj["tools"] as? [[String: Any]])?.count == 1)
    }

    @Test("ZDRCloudTransport covers device login errors/404 fallback, logout, account, usage, models, and streaming headers")
    func cloudTransportHTTPMatrix() async throws {
        let host = "cov-cloud-\(UUID().uuidString.lowercased()).test"
        defer { CovHTTPURLProtocol.unregister(host: host) }

        let statusBox = LockedValue<Int>(200)
        let fallbackStatusBox = LockedValue<Int>(200)

        CovHTTPURLProtocol.register(host: host) { req in
            let url = req.url!
            let path = url.path
            let code = statusBox.get()
            let fbCode = fallbackStatusBox.get()

            if path.hasSuffix("/api/cli/device") {
                let resp = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: ["Retry-After": "4"])!
                return (resp, Data("{}".utf8))
            }
            if path.hasSuffix("/v1/cli/login") {
                let resp = HTTPURLResponse(url: url, statusCode: fbCode, httpVersion: "HTTP/1.1", headerFields: nil)!
                let payload = "{\"device_code\":\"d1\",\"user_code\":\"ABCD-1234\",\"verify_url\":\"https://zdr.sh/app/device\"}"
                return (resp, Data(payload.utf8))
            }
            if path.hasSuffix("/api/cli/device/token") {
                let resp = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: ["Retry-After": "7"])!
                return (resp, Data("{\"api_key\":\"zdr_k\"}".utf8))
            }
            if path.hasSuffix("/v1/cli/tokens") {
                let resp = HTTPURLResponse(url: url, statusCode: fbCode, httpVersion: "HTTP/1.1", headerFields: ["Retry-After": "8"])!
                return (resp, Data("{\"token\":\"zdr_fb_tok\"}".utf8))
            }
            if path.hasSuffix("/v1/cli/logout") {
                let resp = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (resp, Data("{}".utf8))
            }
            if path.hasSuffix("/v1/me") {
                let resp = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (resp, Data("{\"email\":\"u@zdr.sh\",\"name\":\"User\",\"balance_micros\":1000000}".utf8))
            }
            if path.hasSuffix("/v1/usage") {
                let resp = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: ["Retry-After": "9"])!
                return (resp, Data("{\"balance_eur\":\"1.00\",\"today\":{\"spend_eur\":\"0.10\",\"tokens\":10,\"requests\":1}}".utf8))
            }
            if path.hasSuffix("/v1/models") {
                let resp = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: nil)!
                if code == 200 {
                    return (resp, Data("{\"data\":[{\"id\":\"embed-1\",\"output_modalities\":[\"embedding\"]}]}".utf8))
                }
                return (resp, Data("{}".utf8))
            }
            if path.hasSuffix("/v1/chat/completions") {
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: code,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "text/event-stream",
                        "X-Token-Retention": "zdr",
                        "X-Token-Cost": "0.001",
                        "X-Token-Saved": "0.0005",
                        "X-Token-Units": "10",
                        "X-Token-Optimizers": "cache, trim",
                        "X-Token-Model": "glm-5.3",
                        "X-Token-Cache": "hit",
                        "X-Token-Notice": "ok",
                        "X-Request-Id": "req-hdr",
                        "Idempotency-Replayed": "true",
                        "x-should-retry": "false"
                    ]
                )!
                let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"Hi\"}}]}\n\ndata: {\"usage\":{\"prompt_tokens\":5,\"completion_tokens\":8}}\n\ndata: [DONE]\n\n"
                return (resp, Data(sse.utf8))
            }
            return (HTTPURLResponse(url: url, statusCode: 500, httpVersion: "HTTP/1.1", headerFields: nil)!, Data())
        }

        let session = ZDRURLSessionFactory.makeEphemeralTLS13Session(protocolClasses: [CovHTTPURLProtocol.self])
        let origin = URL(string: "https://\(host)")!
        let cloud = try ZDRCloudTransport(
            appOrigin: origin,
            apiOrigin: origin,
            apiKey: nil,
            projectSlug: "proj-1",
            session: session
        )

        // Unauthenticated guards
        #expect(await (try? cloud.fetchModels()) == ZDRModelCatalog.builtinModels)
        try await cloud.logout() // nil key -> no-op
        do { _ = try await cloud.fetchAccount(); Issue.record("Expected unauthorized") } catch let e as ZDRTransportError { #expect(e == .unauthorized) }
        do { _ = try await cloud.fetchUsage(); Issue.record("Expected unauthorized") } catch let e as ZDRTransportError { #expect(e == .unauthorized) }
        do { try await cloud.verifyAPIKey("   "); Issue.record("Expected unauthorized") } catch let e as ZDRTransportError { #expect(e == .unauthorized) }
        do {
            for try await _ in cloud.streamChatCompletion(CloudChatRequest(messages: [CloudChatMessage(role: .user, content: "hi")])) {}
            Issue.record("Expected unauthorized")
        } catch let e as ZDRTransportError {
            #expect(e == .unauthorized)
        }

        // Invalid device login client name
        do { _ = try await cloud.startDeviceLogin(clientName: "   "); Issue.record("Expected protocolViolation") } catch let e as ZDRTransportError { #expect(e == .protocolViolation) }

        // startDeviceLogin errors & 404 fallback failure
        statusBox.set(429)
        do { _ = try await cloud.startDeviceLogin(); Issue.record("Expected rateLimited") } catch let e as ZDRTransportError { #expect(e == .rateLimited(retryAfterSeconds: 4)) }
        statusBox.set(404)
        fallbackStatusBox.set(500)
        do { _ = try await cloud.startDeviceLogin(); Issue.record("Expected serverError") } catch let e as ZDRTransportError { #expect(e == .serverError(statusCode: 500)) }

        // pollDeviceLogin primary codes (428, 429, 403, 400, 409, 500) & 404 fallback codes (200, 428, 429, 403, 400, 409, 500)
        statusBox.set(428); #expect(try await cloud.pollDeviceLogin(deviceCode: "d") == .pending)
        statusBox.set(429); #expect(try await cloud.pollDeviceLogin(deviceCode: "d") == .slowDown(intervalSeconds: 7))
        statusBox.set(403); #expect(try await cloud.pollDeviceLogin(deviceCode: "d") == .denied)
        statusBox.set(400); #expect(try await cloud.pollDeviceLogin(deviceCode: "d") == .expired)
        statusBox.set(409); #expect(try await cloud.pollDeviceLogin(deviceCode: "d") == .keyLimitReached)
        statusBox.set(500)
        do { _ = try await cloud.pollDeviceLogin(deviceCode: "d"); Issue.record("Expected 500") } catch let e as ZDRTransportError { #expect(e == .serverError(statusCode: 500)) }

        statusBox.set(404)
        fallbackStatusBox.set(200)
        if case .approved(let k, _, _) = try await cloud.pollDeviceLogin(deviceCode: "d") { #expect(k == "zdr_fb_tok") } else { Issue.record("Expected approved") }
        fallbackStatusBox.set(428); #expect(try await cloud.pollDeviceLogin(deviceCode: "d") == .pending)
        fallbackStatusBox.set(429); #expect(try await cloud.pollDeviceLogin(deviceCode: "d") == .slowDown(intervalSeconds: 8))
        fallbackStatusBox.set(403); #expect(try await cloud.pollDeviceLogin(deviceCode: "d") == .denied)
        fallbackStatusBox.set(400); #expect(try await cloud.pollDeviceLogin(deviceCode: "d") == .expired)
        fallbackStatusBox.set(409); #expect(try await cloud.pollDeviceLogin(deviceCode: "d") == .keyLimitReached)
        fallbackStatusBox.set(502)
        do { _ = try await cloud.pollDeviceLogin(deviceCode: "d"); Issue.record("Expected 502") } catch let e as ZDRTransportError { #expect(e == .serverError(statusCode: 502)) }

        // Authenticated calls: logout, account, usage, verifyAPIKey, fetchModels (all-embedding -> fallback builtins, 401, 500)
        await cloud.updateAPIKey("zdr_valid_test_key_0123456789")
        statusBox.set(200)
        try await cloud.logout()
        #expect((try await cloud.fetchAccount()).email == "u@zdr.sh")
        #expect((try await cloud.fetchUsage()).balanceEur == "1.00")
        #expect(try await cloud.fetchModels() == ZDRModelCatalog.builtinModels)

        statusBox.set(401)
        try await cloud.logout() // 401 allowed on logout
        do { _ = try await cloud.fetchModels(); Issue.record("Expected 401") } catch let e as ZDRTransportError { #expect(e == .unauthorized) }
        do { _ = try await cloud.fetchAccount(); Issue.record("Expected 401") } catch let e as ZDRTransportError { #expect(e == .unauthorized) }

        statusBox.set(402)
        do { _ = try await cloud.fetchUsage(); Issue.record("Expected 402") } catch let e as ZDRTransportError { #expect(e == .insufficientBalance) }
        statusBox.set(500)
        do { try await cloud.logout(); Issue.record("Expected 500") } catch let e as ZDRTransportError { #expect(e == .serverError(statusCode: 500)) }
        do { try await cloud.verifyAPIKey("zdr_valid_test_key_0123456789"); Issue.record("Expected 500") } catch let e as ZDRTransportError { #expect(e == .serverError(statusCode: 500)) }
        #expect(try await cloud.fetchModels() == ZDRModelCatalog.builtinModels)

        // Streaming chat with fallbackModels, projectSlug, full ZDR headers, and usage -> tokensPerSec
        statusBox.set(200)
        var gotCompleted = false
        var lastMeta: ZdrResponseMeta?
        for try await ev in cloud.streamChatCompletion(
            CloudChatRequest(
                model: "glm-5.3",
                messages: [CloudChatMessage(role: .user, content: "hello")],
                fallbackModels: ["deepseek-dgx"]
            )
        ) {
            if case .meta(let m) = ev { lastMeta = m }
            if case .completed = ev { gotCompleted = true }
        }
        #expect(gotCompleted)
        #expect(lastMeta?.cacheHit == true)
        #expect(lastMeta?.idempotencyReplayed == true)
        #expect(lastMeta?.optimizers == ["cache", "trim"])
        #expect(lastMeta?.tokensPerSec != nil)

        // Localhost init uses local ephemeral session cleanly
        let localCloud = try ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:8080")!,
            apiOrigin: URL(string: "http://127.0.0.1:8080")!,
            allowLoopbackForTesting: true
        )
        _ = localCloud
    }

    // MARK: - LoopbackHarnessTransport Coverage

    @Test("LoopbackHarnessTransport covers init guards, HTTP error statuses, health failures, and 4096-key dedup eviction")
    func loopbackTransportFullCoverage() async throws {
        let validToken = String(repeating: "t", count: 40)

        #expect(throws: ZDRTransportError.nonLoopbackHostRejected) {
            _ = try LoopbackHarnessTransport(host: "192.168.1.5", port: 8080, authToken: validToken)
        }
        #expect(throws: ZDRTransportError.invalidEndpointURL) {
            _ = try LoopbackHarnessTransport(host: "127.0.0.1", port: 0, authToken: validToken)
        }
        #expect(throws: ZDRTransportError.validationFailed(.invalidAuthToken)) {
            _ = try LoopbackHarnessTransport(host: "localhost", port: 8080, authToken: "short")
        }

        let statusBox = LockedValue<Int>(200)
        let bodyBox = LockedValue<Data>(Data())
        let throwNetBox = LockedValue<Bool>(false)

        let session = ZDRURLSessionFactory.makeLocalEphemeralSession(protocolClasses: [CovHTTPURLProtocol.self])
        CovHTTPURLProtocol.register(host: "localhost") { req in
            if throwNetBox.get() {
                throw URLError(.cannotConnectToHost)
            }
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: statusBox.get(),
                httpVersion: "HTTP/1.1",
                headerFields: ["Retry-After": "3"]
            )!
            return (resp, bodyBox.get())
        }
        defer { CovHTTPURLProtocol.unregister(host: "localhost") }

        let transport = try LoopbackHarnessTransport(host: "localhost", port: 19999, authToken: validToken, session: session)

        // Health check error codes
        statusBox.set(403)
        do { _ = try await transport.verifyDaemonHealth(); Issue.record("Expected 403") } catch let e as ZDRTransportError { #expect(e == .untrustedHost) }
        statusBox.set(429)
        do { _ = try await transport.verifyDaemonHealth(); Issue.record("Expected 429") } catch let e as ZDRTransportError { #expect(e == .rateLimited(retryAfterSeconds: 3)) }
        statusBox.set(500)
        do { _ = try await transport.verifyDaemonHealth(); Issue.record("Expected 500") } catch let e as ZDRTransportError { #expect(e == .serverHealthCheckFailed) }
        statusBox.set(200); bodyBox.set(Data("not json".utf8))
        do { _ = try await transport.verifyDaemonHealth(); Issue.record("Expected decode fail") } catch let e as ZDRTransportError { #expect(e == .serverHealthCheckFailed) }
        throwNetBox.set(true)
        do { _ = try await transport.verifyDaemonHealth(); Issue.record("Expected net fail") } catch let e as ZDRTransportError {
            if case .networkFailure = e {} else { Issue.record("Expected networkFailure") }
        }
        throwNetBox.set(false)

        // connect() fail-closed when health status != ok or zdrEnforced == false
        statusBox.set(200)
        bodyBox.set(try JSONEncoder().encode(DaemonHealthResponse(status: "degraded", version: "0.1.0", zdrEnforced: true)))
        do { try await transport.connect(); Issue.record("Expected health fail") } catch let e as ZDRTransportError { #expect(e == .serverHealthCheckFailed) }
        bodyBox.set(try JSONEncoder().encode(DaemonHealthResponse(status: "ok", version: "0.1.0", zdrEnforced: false)))
        do { try await transport.connect(); Issue.record("Expected zdr fail") } catch let e as ZDRTransportError { #expect(e == .zdrRetentionUnverified) }

        // send() validation & HTTP status codes
        do { _ = try await transport.send(.ping, requestID: ""); Issue.record("Expected validationFailed") } catch let e as ZDRTransportError { #expect(e == .validationFailed(.invalidRequestID)) }

        statusBox.set(200)
        bodyBox.set(try JSONEncoder().encode(ServerEvent.commandRejected(requestID: "r1", code: "denied", message: "Blocked")))
        do { _ = try await transport.send(.ping, requestID: "r1"); Issue.record("Expected commandRejected") } catch let e as ZDRTransportError { #expect(e == .commandRejected(code: "denied", message: "Blocked")) }

        bodyBox.set(Data("bad json".utf8))
        do { _ = try await transport.send(.ping, requestID: "r2"); Issue.record("Expected protocolViolation") } catch let e as ZDRTransportError { #expect(e == .protocolViolation) }

        statusBox.set(401)
        do { _ = try await transport.send(.ping, requestID: "r3"); Issue.record("Expected 401") } catch let e as ZDRTransportError { #expect(e == .unauthorized) }
        statusBox.set(403)
        do { _ = try await transport.send(.ping, requestID: "r4"); Issue.record("Expected 403") } catch let e as ZDRTransportError { #expect(e == .untrustedHost) }
        statusBox.set(429)
        do { _ = try await transport.send(.ping, requestID: "r5"); Issue.record("Expected 429") } catch let e as ZDRTransportError { #expect(e == .rateLimited(retryAfterSeconds: 3)) }
        statusBox.set(422); bodyBox.set(try JSONEncoder().encode(ServerEvent.commandRejected(requestID: "r6", code: "bad", message: "Invalid")))
        do { _ = try await transport.send(.ping, requestID: "r6"); Issue.record("Expected 422 rejected") } catch let e as ZDRTransportError { #expect(e == .commandRejected(code: "bad", message: "Invalid")) }
        statusBox.set(400); bodyBox.set(Data("{}".utf8))
        do { _ = try await transport.send(.ping, requestID: "r7"); Issue.record("Expected 400") } catch let e as ZDRTransportError { #expect(e == .serverError(statusCode: 400)) }
        statusBox.set(503)
        do { _ = try await transport.send(.ping, requestID: "r8"); Issue.record("Expected 503") } catch let e as ZDRTransportError { #expect(e == .serverError(statusCode: 503)) }
        throwNetBox.set(true)
        do { _ = try await transport.send(.ping, requestID: "r9"); Issue.record("Expected net fail") } catch let e as ZDRTransportError {
            if case .networkFailure = e {} else { Issue.record("Expected networkFailure") }
        }

        // Durable event dedup FIFO eviction beyond 4096 keys
        #expect(await transport.shouldForwardEvent(.workspaceFiles(files: [])))
        for seq in UInt64(1)...4097 {
            let ev = ServerEvent.durableEvent(sessionID: "s1", event: SessionEvent(seq: seq, timeMs: 1, data: .sessionTitleChanged(title: "T")))
            #expect(await transport.shouldForwardEvent(ev))
        }
        // seq 2 is still in cache -> false; seq 1 was evicted -> true!
        let dup2 = ServerEvent.durableEvent(sessionID: "s1", event: SessionEvent(seq: 2, timeMs: 1, data: .sessionTitleChanged(title: "T")))
        #expect(!(await transport.shouldForwardEvent(dup2)))
        let evicted1 = ServerEvent.durableEvent(sessionID: "s1", event: SessionEvent(seq: 1, timeMs: 1, data: .sessionTitleChanged(title: "T")))
        #expect(await transport.shouldForwardEvent(evicted1))

        await transport.disconnect()
    }

    // MARK: - RemotePQCHarnessTransport & RemotePairingClient Coverage

    @Test("RemotePQCHarnessTransport, NWRemoteNetworkPathMonitor, URLSessionRemoteWebSocketConnector & RemotePairingClient edge cases")
    func remotePQCAndPairingEdgeCases() async throws {
        #expect(RemoteConnectionPreference.privateRelayOnly == .relayOnly)
        #expect(RemoteConnectionPreference.automatic.displayName == "Automatic")
        #expect(RemoteConnectionPreference.relayOnly.displayName == "Private relay only")

        let pathSnap = RemoteNetworkPathSnapshot(isSatisfied: true, usesWiFi: true, usesCellular: true, usesWiredEthernet: true)
        #expect(pathSnap.interfaceSignature == "satisfied:wifi:cellular:wired")
        let unsatSnap = RemoteNetworkPathSnapshot(isSatisfied: false)
        #expect(unsatSnap.interfaceSignature == "unsatisfied")

        let nwMonitor = NWRemoteNetworkPathMonitor()
        nwMonitor.start()
        nwMonitor.start() // idempotent
        nwMonitor.stop()

        // URLSessionRemoteWebSocketConnector TLS13 guard
        let wsConnector = URLSessionRemoteWebSocketConnector()
        do {
            _ = try await wsConnector.connect(to: RemoteCarrierCandidate(
                mode: .remoteBlindRelay(harnessID: "h1", roomID: "r1"),
                url: URL(string: "ws://evil.example/v1/remote/ws")!,
                requiresTLS13: true
            ))
            Issue.record("Expected insecureTransportBlocked")
        } catch let e as ZDRTransportError {
            #expect(e == .insecureTransportBlocked)
        }
        let liveLink = try await wsConnector.connect(to: RemoteCarrierCandidate(
            mode: .remoteLAN(harnessID: "h1", endpoint: "127.0.0.1:4195"),
            url: URL(string: "ws://127.0.0.1:4195/v1/remote/ws")!,
            bearerToken: "tok",
            requiresTLS13: false
        ))
        await liveLink.close()

        // Tailscale classification
        let tsMode = RemotePQCHarnessTransport.classifyDirectMode(harnessID: "h1", endpoint: "100.88.1.2:4195")
        if case .remoteTailscale = tsMode {} else { Issue.record("Expected remoteTailscale") }

        let keychain = InMemoryKeychainStorage()
        let identityStore = DeviceIdentityStore(keychain: keychain)
        let pairedStore = PairedHarnessStore(keychain: keychain)
        let harnessSig = try MLDSA65.PrivateKey()
        let record = PairedHarnessRecord(
            harnessIDRaw: Data(repeating: 0x11, count: 16),
            displayName: "test-mac",
            harnessSigPK: harnessSig.publicKey.rawRepresentation,
            harnessStaticKemPK: Data(repeating: 0x22, count: 1216),
            pairPSK: Data(repeating: 0x33, count: 32),
            lanHint: "100.64.1.10:4195",
            relayAccountBound: true,
            pairedAtMs: 1000
        )

        // Empty candidates -> .notConnected
        let emptyTransport = RemotePQCHarnessTransport(
            pairedHarness: record,
            identityStore: identityStore,
            cloudAPIKey: nil,
            connectionPreference: .relayOnly
        )
        do { try await emptyTransport.connect(); Issue.record("Expected notConnected") } catch let e as ZDRTransportError { #expect(e == .notConnected) }
        do { _ = try await emptyTransport.send(.ping); Issue.record("Expected notConnected") } catch let e as ZDRTransportError { #expect(e == .notConnected) }
        do { try await emptyTransport.triggerRekey(); Issue.record("Expected notConnected") } catch let e as ZDRTransportError { #expect(e == .notConnected) }
        #expect(await emptyTransport.currentEpoch() == nil)
        #expect(await emptyTransport.lastKeepalivePong() == nil)
        try await emptyTransport.sendRevokePairing()

        // Carrier candidates: bonjour + tailscale lanHint + blind relay
        let multiTransport = RemotePQCHarnessTransport(
            pairedHarness: record,
            identityStore: identityStore,
            bonjourEndpointHint: "192.168.1.50:4195",
            cloudAPIKey: "zdr_test_key_0123456789abcdef",
            connectionPreference: .automatic
        )
        let candidates = await multiTransport.buildCarrierCandidates(deviceID: "dev-1")
        #expect(candidates.count == 3)

        // RemotePairingClient error paths (confirmPairing without session, beginPairing with no candidates)
        let pairingClient = RemotePairingClient(
            identityStore: identityStore,
            pairedStore: pairedStore,
            connector: CovConnector { _ in throw ZDRTransportError.notConnected },
            allowLoopbackForTesting: true
        )
        do { _ = try await pairingClient.confirmPairing(); Issue.record("Expected protocolViolation") } catch let e as ZDRTransportError { #expect(e == .protocolViolation) }
        await pairingClient.cancelPairing()

        // Handshake failure cases: bad ServerHello JSON, then peer-initiated ping/rekey/sessionClose/maxReconnectAttempts
        let badHelloTransport = RemotePQCHarnessTransport(
            pairedHarness: record,
            identityStore: identityStore,
            bonjourEndpointHint: "127.0.0.1:4195",
            connector: CovConnector { _ in
                let a = CovMemorySocket()
                let b = CovMemorySocket()
                await a.link(b)
                await b.link(a)
                Task {
                    _ = try? await b.receive()
                    try? await b.send(.text("not-valid-server-hello"))
                }
                return a
            },
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false
        )
        do {
            try await badHelloTransport.connect()
            Issue.record("Expected handshakeFailed")
        } catch let e as ZDRTransportError {
            #expect(e == .handshakeFailed)
        }
        await badHelloTransport.disconnect()
    }

    // MARK: - HarnessCoordinator Deep Coverage

    @Test("HarnessCoordinator covers all QA scenes, computed helpers, tool/model/mode commands, approvals, pairing, cloud auth, and errors")
    @MainActor
    func coordinatorDeepBranchCoverage() async throws {
        let keychain = InMemoryKeychainStorage()
        let suiteName = "sh.zdr.tests.cov.coord.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let vaultDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-cov-vault-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: vaultDir)
        }

        // Pre-seed UserDefaults so loadPreferences exercises every key branch!
        defaults.set("glm-5.3", forKey: "zdr.pref.selectedModelID")
        defaults.set("high", forKey: "zdr.pref.reasoningEffort")
        defaults.set("auto-burn-24h", forKey: "zdr.pref.historyPolicy")
        defaults.set("light", forKey: "zdr.pref.appearance")
        defaults.set(false, forKey: "zdr.pref.hapticsEnabled")
        defaults.set(true, forKey: "zdr.pref.lockWithFaceID")
        defaults.set(false, forKey: "zdr.pref.requireBiometricsForHighRisk")
        defaults.set(false, forKey: "zdr.pref.disableKeyboardLearning")
        defaults.set(["hns-1": "relay-only"], forKey: "zdr.pref.connectionPreferencesByHarness")

        let coord = HarnessCoordinator(
            keychain: keychain,
            userDefaults: defaults,
            biometricGate: CovMockBiometricGate(.success(true)),
            vaultDirectoryURL: vaultDir
        )
        #expect(coord.selectedModelID == "glm-5.3")
        #expect(coord.reasoningEffort == .high)
        #expect(coord.historyPolicy == .autoBurn24Hours)
        #expect(coord.appearance == .light)
        #expect(coord.hapticsEnabled == false)
        #expect(coord.lockWithFaceID == true)
        #expect(coord.requireBiometricsForHighRisk == false)
        #expect(coord.disableKeyboardLearning == false)

        // Exercise all model/helper computed properties
        #expect(TargetSelection.zdrCloud.isHarness == false)
        #expect(TargetSelection.loopback(port: 1, token: "x").isHarness == true)
        #expect(ActiveCoordinatorSheet.settings.id == "settings")
        #expect(CloudAuthState.signedOut.isSignedIn == false)
        #expect(CloudAuthState.signedIn(email: "a@b.c", accountName: "a", balanceEur: 1).isSignedIn == true)
        for app in AppAppearancePreference.allCases { #expect(!app.displayName.isEmpty) }

        #expect(PairedHarnessStatus(id: "1", displayName: "A", cwd: "/repo", gitBranch: "main").locationLine == "/repo · main")
        #expect(PairedHarnessStatus(id: "1", displayName: "A", cwd: "/repo", gitBranch: nil).locationLine == "/repo")
        #expect(PairedHarnessStatus(id: "1", displayName: "A", cwd: nil, gitBranch: "dev").locationLine == "dev")
        #expect(PairedHarnessStatus(id: "1", displayName: "A", cwd: nil, gitBranch: nil).locationLine == nil)

        #expect(ToolCallItem(id: "1", name: "bash", title: "", summary: "").sfSymbolName == "terminal")
        #expect(ToolCallItem(id: "1", name: "read", title: "", summary: "").sfSymbolName == "doc.text")
        #expect(ToolCallItem(id: "1", name: "edit", title: "", summary: "").sfSymbolName == "pencil")
        #expect(ToolCallItem(id: "1", name: "grep", title: "", summary: "").sfSymbolName == "magnifyingglass")
        #expect(ToolCallItem(id: "1", name: "custom", title: "", summary: "").sfSymbolName == "wrench")

        // ConversationSession.previewSnippet variants
        let longText = "### Title\n```swift\nlet x = 1\n```\n" + String(repeating: "word  ", count: 40)
        #expect(ConversationSession(messages: [ChatMessage(role: .user, text: longText)]).previewSnippet.count <= 120)
        #expect(ConversationSession(messages: [ChatMessage(role: .assistant, text: "", generatedImages: [GeneratedImageItem(prompt: "Sunset")])]).previewSnippet == "Sunset")
        #expect(ConversationSession(messages: [ChatMessage(role: .assistant, text: "", generatedImages: [GeneratedImageItem(prompt: "   ")])]).previewSnippet == "Generated picture")
        #expect(ConversationSession(messages: [ChatMessage(role: .user, text: "", attachedPhotos: [AttachedPhotoItem(filename: "p.jpg", jpegData: Data([1]))])]).previewSnippet == "Photo message")
        #expect(ConversationSession(messages: []).previewSnippet == "")

        // Exercise EVERY ZDRQAScene case + fromArguments
        #expect(ZDRQAScene.fromArguments(["app", "--qa-scene", "settings"]) == .settings)
        #expect(ZDRQAScene.fromArguments(["app"]) == nil)
        for scene in ZDRQAScene.allCases {
            coord.applyQAScene(scene)
            _ = coord.targetDisplayName
            _ = coord.targetSubtitle
            _ = coord.composerPlaceholder
            _ = coord.starterPrompts
            _ = coord.activeModelDisplayName
            _ = coord.isHarnessConnected
            _ = coord.isHarnessOffline
            _ = coord.sanitizedApprovalCommand
            _ = coord.sanitizedApprovalHeadline
            _ = coord.sanitizedApprovalCwd
        }

        // Attachments & photos helpers
        coord.addAttachment(name: "A.swift", textContent: "let a = 1")
        coord.addAttachment(name: "A.swift", textContent: "let a = 2")
        coord.removeAttachment("A.swift")
        coord.clearAttachments()
        coord.addPhoto(filename: "   ", jpegData: Data([0xFF, 0xD8, 0xFF]))
        #expect(coord.pendingPhotos.first?.filename == "photo.jpg")
        coord.clearPhotos()
        #expect(coord.pendingPhotos.isEmpty)

        // Effective reasoning effort branches
        coord.selectedModelID = "glm-5.3-flash"
        #expect(coord.activeModelSupportedReasoningEfforts.isEmpty)
        #expect(coord.effectiveCloudReasoningEffort(for: "glm-5.3-flash") == .off)
        coord.selectedModelID = "deepseek-v4.1-flash"
        coord.reasoningEffort = .medium
        #expect(coord.effectiveCloudReasoningEffort(for: "deepseek-v4.1-flash") == .high)
        coord.reasoningEffort = .off
        #expect(coord.effectiveCloudReasoningEffort(for: "deepseek-v4.1-flash") == .off)

        // Attach mock harness transport to exercise harness RPC commands, server events, tool calls, and errors!
        let mockTransport = CovMockHarnessTransport()
        mockTransport.sendHandler = { cmd, _ in
            switch cmd {
            case .createSession:
                return .sessionCreated(header: SessionHeader(id: "session-h1", createdAt: 1000, cwd: "/repo"))
            case .submitPrompt:
                return .durableEvent(sessionID: "session-h1", event: SessionEvent(seq: 1, timeMs: 1000, data: .turnEnd(turnID: "t1", reason: .completed)))
            default:
                return .workbenchState(snapshot: WorkbenchState(
                    activeSession: ActiveSessionView(
                        id: "session-h1",
                        title: "Harness Work",
                        cwd: "/repo",
                        gitBranch: "main",
                        model: "deepseek-v4.1-flash",
                        transcript: [
                            .user(text: "Check files", attachments: ["A.swift"], tsMs: 1000),
                            .tool(callID: "t0", name: "glob", arguments: .object(["pattern": .string("*.swift")]), sandbox: .readOnlyVfs, output: "A.swift", isError: false, durationMs: 25, diff: nil, tsMs: 1500),
                            .assistant(model: "deepseek-v4.1-flash", reasoning: "Done", text: "Checked.", tsMs: 2000),
                            .tool(callID: "t1", name: "edit", arguments: .object(["path": .string("/repo/A.swift")]), sandbox: .seatbeltOrLandlock, output: "ok", isError: false, durationMs: 50, diff: FileDiffRecord(path: "A.swift", addedLines: 1, removedLines: 0, unifiedDiff: "+x", afterBlake3: "ab"), tsMs: 2500),
                            .notice(title: "Saved", text: "Checkpoint", tsMs: 3000)
                        ]
                    )
                ))
            }
        }

        coord.activeTarget = .loopback(port: 4195, token: String(repeating: "a", count: 40))
        try await coord.attachAndConnect(transport: mockTransport, pairedHarnessID: nil, hydrateStateOnConnect: true)
        #expect(coord.activeHarnessSessionID == "session-h1")
        #expect(coord.messages.count == 4)

        // Toggle tool call expansion
        if let msgWithTool = coord.messages.first(where: { !$0.toolCalls.isEmpty }),
           let toolID = msgWithTool.toolCalls.first?.id {
            coord.toggleToolCallExpanded(messageID: msgWithTool.id, toolCallID: toolID)
            #expect(coord.messages.first(where: { $0.id == msgWithTool.id })?.toolCalls.first?.isExpanded == true)
        }

        // Harness mode/model/effort commands
        await coord.setReasoningEffort(.high)
        await coord.setExecutionMode(.plan)
        await coord.setPermissionMode(.readOnly)
        await coord.selectModel("glm-5.3")

        // ServerEvent branches: ready(false), ready(true), toolCallStarted/Completed (all tool names), approvalRequested/Resolved, commandRejected, ignored events
        coord.handleServerEvent(.ready(serverVersion: "0.1.0", pqcSuite: "xwing", zdrEnforced: false))
        #expect(coord.bannerError?.kind == .zdrBlocked)
        coord.handleServerEvent(.ready(serverVersion: "0.1.0", pqcSuite: "xwing", zdrEnforced: true))
        coord.handleServerEvent(.streamDelta(sessionID: "session-h1", chunk: .toolCallDelta(index: 0, id: "c1", name: "bash", argumentsDelta: "{}")))
        #expect(coord.activeStatusVerb == "Running bash")
        coord.handleServerEvent(.streamDelta(sessionID: "session-h1", chunk: .meta(meta: ZdrResponseMeta(retention: "zdr"))))
        coord.handleServerEvent(.durableEvent(sessionID: "session-h1", event: SessionEvent(seq: 10, timeMs: 1, data: .toolCallStarted(callID: "tc-r", name: "read", arguments: .object(["path": .string("/a/B.swift")]), sandbox: .readOnlyVfs))))
        coord.handleServerEvent(.durableEvent(sessionID: "session-h1", event: SessionEvent(seq: 11, timeMs: 2, data: .toolCallCompleted(callID: "tc-r", name: "read", output: "body", isError: false, durationMs: 120, diff: nil))))
        coord.handleServerEvent(.durableEvent(sessionID: "session-h1", event: SessionEvent(seq: 12, timeMs: 3, data: .toolCallStarted(callID: "tc-b", name: "bash", arguments: .object(["command": .string("swift test")]), sandbox: .seatbeltOrLandlock))))
        coord.handleServerEvent(.durableEvent(sessionID: "session-h1", event: SessionEvent(seq: 13, timeMs: 4, data: .toolCallStarted(callID: "tc-b2", name: "bash", arguments: .object([:]), sandbox: .seatbeltOrLandlock))))
        coord.handleServerEvent(.durableEvent(sessionID: "session-h1", event: SessionEvent(seq: 14, timeMs: 5, data: .toolCallStarted(callID: "tc-x", name: "custom_tool", arguments: .object([:]), sandbox: .seatbeltOrLandlock))))
        coord.handleServerEvent(.durableEvent(sessionID: "session-h1", event: SessionEvent(seq: 15, timeMs: 6, data: .sessionTitleChanged(title: "Updated Title"))))
        coord.handleServerEvent(.durableEvent(sessionID: "session-h1", event: SessionEvent(seq: 16, timeMs: 7, data: .unknown(eventType: "noop"))))
        coord.handleServerEvent(.commandRejected(requestID: "r1", code: "err", message: "Denied with sk-123456789012345678901234"))
        #expect(coord.bannerError?.message.contains("[REDACTED:") == true)
        coord.handleServerEvent(.workspaceFiles(files: ["A.swift"]))

        // Approval minimize / restore / resolve (allowOnce, allowWithRule, deny, expired, invalid rule, biometric failure)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let liveChallenge = ApprovalChallenge(
            challengeID: "appr-live", sessionID: "session-h1", toolCallID: "c1", toolName: "read",
            consequenceHeadline: "Read secret", commandPreview: "cat README.md", cwd: "/repo",
            riskTier: .low, sandboxKind: .readOnlyVfs, argsBlake3: "aa",
            issuedAtMs: nowMs, expiresAtMs: nowMs + 60_000, minHoldMs: 0, macHex: "bb"
        )
        coord.handleServerEvent(.durableEvent(sessionID: "session-h1", event: SessionEvent(seq: 17, timeMs: 8, data: .approvalRequested(challenge: liveChallenge))))
        coord.minimizeApproval()
        #expect(coord.isApprovalMinimized == true)
        coord.restoreMinimizedApproval()
        #expect(coord.isApprovalMinimized == false && coord.activeSheet == .approval)
        await coord.resolvePendingApproval(decision: .allowWithRule, ruleGrant: .toolOnly(toolName: "bash")) // invalid rule
        #expect(coord.approvalErrorMessage != nil)
        await coord.resolvePendingApproval(decision: .allowWithRule, ruleGrant: .toolOnly(toolName: "read"))
        if case .approved = coord.approvalState {} else { Issue.record("Expected approved") }
        coord.handleServerEvent(.durableEvent(sessionID: "session-h1", event: SessionEvent(seq: 18, timeMs: 9, data: .approvalResolved(challengeID: "appr-live", approved: false, ruleSaved: nil))))
        coord.clearApprovalState()

        let expiredChallenge = ApprovalChallenge(
            challengeID: "appr-exp", sessionID: "session-h1", toolCallID: "c2", toolName: "bash",
            consequenceHeadline: "Old", commandPreview: "ls", cwd: "/repo",
            riskTier: .low, sandboxKind: .seatbeltOrLandlock, argsBlake3: "aa",
            issuedAtMs: nowMs - 20_000, expiresAtMs: nowMs - 10_000, minHoldMs: 0, macHex: "bb"
        )
        coord.presentApproval(expiredChallenge)
        #expect(coord.approvalState == .expired)
        await coord.resolvePendingApproval(decision: .allowOnce)
        #expect(coord.approvalState == .expired)
        coord.clearApprovalState()

        // Let background refresh task from approvalResolved settle before switching to cloud.
        try? await Task.sleep(nanoseconds: 25_000_000)

        // selectCloudModel switches back from harness to cloud
        await coord.selectCloudModel("deepseek-dgx")
        #expect(coord.activeTarget == .zdrCloud)
        #expect(coord.selectedModelID == "deepseek-dgx")

        // Pairing sheet helpers & preferences
        coord.beginPairingSheet()
        #expect(coord.activeSheet == .pairing)
        await coord.submitPairingURI("not-a-valid-uri")
        if case .failed = coord.pairingState {} else { Issue.record("Expected failed pairing") }
        await coord.cancelPendingPairing()
        #expect(coord.activeSheet == nil)
        coord.setConnectionPreference(.relayOnly, forHarnessID: "hns-1")
        await coord.revokePairedHarness(id: "hns-1")

        // Retry connection when on cloud vs missing paired harness
        await coord.retryConnection()
        coord.activeTarget = .pairedHarness(id: "hns-missing")
        await coord.retryConnection()
        #expect(coord.bannerError?.kind == .offline)
        coord.activeTarget = .zdrCloud

        // Invalid API key validation & cancelCloudDeviceLogin
        do {
            try await coord.signInWithAPIKey("short")
            Issue.record("Expected unauthorized")
        } catch let e as ZDRTransportError {
            #expect(e == .unauthorized)
        }
        coord.cloudAuthState = .authorizing(userCode: "1234", verificationURL: URL(string: "https://zdr.sh/app/device")!, expiresAt: Date().addingTimeInterval(60))
        coord.cancelCloudDeviceLogin()
        #expect(coord.cloudAuthState == .signedOut)

        // Auto-burn 24h pruning & vault status refresh & burnAllAndSignOut
        let staleSession = ConversationSession(
            id: "session-stale",
            title: "Stale",
            createdAt: Date().addingTimeInterval(-100_000),
            updatedAt: Date().addingTimeInterval(-100_000),
            messages: [ChatMessage(role: .user, text: "Old")]
        )
        coord.sessions = [staleSession]
        coord.historyPolicy = .autoBurn24Hours
        await coord.syncVaultMode()
        #expect(!coord.sessions.contains(where: { $0.id == "session-stale" }))
        await coord.refreshVaultProtectionStatus()
        await coord.burnAllAndSignOut()
        #expect(coord.sessions.isEmpty)
        #expect(coord.cloudAuthState == .signedOut)
    }
}

private final class LockedValue<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ initial: T) { self.value = initial }
    func get() -> T { lock.withLock { value } }
    func set(_ newValue: T) { lock.withLock { value = newValue } }
}
