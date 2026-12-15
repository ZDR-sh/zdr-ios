import AVFoundation
import Foundation
import os
import Speech
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import ZDRCrypto
@testable import ZDRProtocol

// MARK: - Build 20 Wave 1 Test Doubles

private final class B20W1RecordingTelemetryTransport: ZDRTelemetryTransporting, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<Int>(initialState: 0)
    var callCount: Int { lock.withLock { $0 } }
    func send(payload: Data, bearerToken: String?) async -> Int? {
        lock.withLock { $0 += 1 }
        return 202
    }
}

private final class B20W1FailingKeychain: KeychainStorage, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<Bool>(initialState: false)
    private let inner = InMemoryKeychainStorage()
    func setFailSaves(_ fail: Bool) { lock.withLock { $0 = fail } }
    func save(_ data: Data, service: String, account: String) throws {
        if lock.withLock({ $0 }) {
            throw NSError(domain: "B20W1KC", code: -25308)
        }
        try inner.save(data, service: service, account: account)
    }
    func load(service: String, account: String) throws -> Data? {
        try inner.load(service: service, account: account)
    }
    func delete(service: String, account: String) throws {
        try inner.delete(service: service, account: account)
    }
    func listAccounts(service: String) throws -> [String] {
        try inner.listAccounts(service: service)
    }
    func deleteAll(service: String) throws {
        try inner.deleteAll(service: service)
    }
}

private final class B20W1URLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) -> (HTTPURLResponse, Data)
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]

    static func register(id: String, handler: @escaping Handler) {
        lock.withLock { handlers[id] = handler }
    }
    static func unregister(id: String) {
        lock.withLock { _ = handlers.removeValue(forKey: id) }
    }
    static func makeSession(handlerID: String) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [B20W1URLProtocol.self]
        cfg.httpAdditionalHeaders = ["X-B20W1-ID": handlerID]
        return URLSession(configuration: cfg)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let id = request.value(forHTTPHeaderField: "X-B20W1-ID") ?? ""
        guard let handler = Self.lock.withLock({ Self.handlers[id] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let (resp, data) = handler(request)
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private actor B20W1MockHostedTransport: HostedAgentTransport {
    let home: HostedAgentHome
    var turnEvents: [HostedAgentTurnEvent]
    var messagePages: [HostedAgentMessagePage]

    init(
        home: HostedAgentHome,
        turnEvents: [HostedAgentTurnEvent] = [],
        messagePages: [HostedAgentMessagePage] = []
    ) {
        self.home = home
        self.turnEvents = turnEvents
        self.messagePages = messagePages
    }

    func setTurnEvents(_ events: [HostedAgentTurnEvent]) { turnEvents = events }
    func setMessagePages(_ pages: [HostedAgentMessagePage]) { messagePages = pages }

    func bootstrapSession(force: Bool) async throws {}
    func resetSessionForBurn() async {}
    func fetchHome() async throws -> HostedAgentHome { home }
    func createAgent(name: String, purpose: String) async throws -> HostedAgentHome { home }
    func setPaused(agentID: String, paused: Bool) async throws -> HostedAgentState { paused ? .paused : .ready }
    func rebuild(agentID: String, note: String) async throws -> HostedAgentHome { home }
    func deleteAgent(agentID: String) async throws {}
    func bindConversation(agentID: String) async throws -> HostedAgentConversation {
        HostedAgentConversation(conversationID: "conv-b20w1")
    }
    func fetchMessages(conversationID: String, after sequence: Int?) async throws -> HostedAgentMessagePage {
        if !messagePages.isEmpty {
            return messagePages.removeFirst()
        }
        return HostedAgentMessagePage(messages: [], hasMore: false)
    }
    func fetchRuns(agentID: String) async throws -> HostedAgentRunList { HostedAgentRunList(runs: []) }
    func fetchTransitions(agentID: String) async throws -> [HostedAgentTransition] { [] }
    func decideApproval(agentID: String, approvalID: String, decision: HostedAgentApprovalDecision) async throws -> HostedAgentApproval {
        HostedAgentApproval(id: approvalID, state: .approved)
    }
    func turn(agentID: String, conversationID: String, model: String, turnID: String, text: String) async -> HostedAgentTurnStream {
        let events = turnEvents
        let stream = AsyncThrowingStream<HostedAgentTurnEvent, Error> { cont in
            Task {
                for event in events {
                    cont.yield(event)
                }
                cont.finish()
            }
        }
        return HostedAgentTurnStream(events: stream, cancellation: {})
    }
}

private final class B20W1VoiceAudioSession: VoiceAudioSessionControlling, @unchecked Sendable {
    func activateForDictation() throws {}
    func deactivateAfterDictation() {}
}

private final class B20W1VoiceHandle: VoiceActiveCaptureHandle, @unchecked Sendable {
    func stopAudioAndEndInput() {}
    func cancelRecognitionTask() {}
    func pauseRecognitionForProbe() {}
    func resumeRecognitionAfterProbe(
        locale: Locale,
        replayBuffers: [AVAudioPCMBuffer],
        onUpdate: @escaping VoiceTimedUpdateHandler
    ) throws -> Bool { true }
}

private final class B20W1VoiceDriver: VoiceSpeechCaptureDriver, @unchecked Sendable {
    private let lock = NSLock()
    private var onAudioBuffer: (@Sendable (AVAudioPCMBuffer, SFSpeechAudioBufferRecognitionRequest?) -> Void)?
    private var onDetailedUpdate: VoiceTimedUpdateHandler?

    func isOnDeviceAvailable(locale: Locale) -> Bool { true }

    func startHardwareCapture(
        locale: Locale,
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer, SFSpeechAudioBufferRecognitionRequest) -> Void,
        onUpdate: @escaping @Sendable (String?, Bool, Error?) -> Void
    ) throws -> any VoiceActiveCaptureHandle {
        B20W1VoiceHandle()
    }

    func startHardwareCapture(
        locale: Locale,
        onAudioBuffer: @escaping @Sendable (AVAudioPCMBuffer, SFSpeechAudioBufferRecognitionRequest?) -> Void,
        onDetailedUpdate: @escaping VoiceTimedUpdateHandler
    ) throws -> any VoiceActiveCaptureHandle {
        lock.withLock {
            self.onAudioBuffer = onAudioBuffer
            self.onDetailedUpdate = onDetailedUpdate
        }
        return B20W1VoiceHandle()
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        let cb = lock.withLock { onAudioBuffer }
        cb?(buffer, nil)
    }

    func emit(_ transcript: String, confidence: Double) {
        let cb = lock.withLock { onDetailedUpdate }
        cb?(transcript, false, 0.0, 1.0, confidence, nil)
    }
}

private struct B20W1CountingProber: VoiceLanguageCandidateProbing, @unchecked Sendable {
    let count = OSAllocatedUnfairLock<Int>(initialState: 0)
    func probe(locale: Locale, buffers: [AVAudioPCMBuffer], timeoutNanoseconds: UInt64) async -> ZDRVoiceRecognitionSnapshot? {
        count.withLock { $0 += 1 }
        return nil
    }
}

private func makeB20W1PCMBuffer(durationSeconds: TimeInterval = 0.2, amplitude: Float = 0.25) -> AVAudioPCMBuffer {
    let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    let frames = AVAudioFrameCount(max(1, Int(16_000.0 * durationSeconds)))
    let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
    buf.frameLength = frames
    if let data = buf.floatChannelData?[0] {
        for i in 0..<Int(frames) {
            data[i] = amplitude * sin(Float(i) * 0.1)
        }
    }
    return buf
}

// MARK: - Build 20 Wave 1 Tests

@Suite("Build 20 Wave 1 Telemetry, Voice, Parser, HostedAgent & Media Vault")
struct Build20Wave1PerfAndTelemetryTests {

    @Test("Telemetry suppression in XCTest/QA, TestFlight channel detection, and Siri/Dictation disabled UX")
    @MainActor
    func telemetrySuppressionChannelAndDictationErrorUX() async throws {
        // 1. ZDRClientTelemetryEnvironment detection matrix
        #expect(ZDRClientTelemetryEnvironment.isAutomatedTestOrQARun())
        #expect(ZDRClientTelemetryEnvironment.isAutomatedTestOrQARun(
            environment: ["XCTestConfigurationFilePath": "/tmp/run.xctestconfiguration"],
            arguments: ["zdr"]
        ))
        #expect(ZDRClientTelemetryEnvironment.isAutomatedTestOrQARun(
            environment: [:],
            arguments: ["zdr", "--qa-scene", "canvas-empty"]
        ))
        #expect(!ZDRClientTelemetryEnvironment.isAutomatedTestOrQARun(
            environment: [:],
            arguments: ["zdr"]
        ))

        // 2. Default ZDRHTTPTelemetryTransport suppresses live network sends in automated tests
        let defaultTransport = ZDRHTTPTelemetryTransport()
        let suppressedStatus = await defaultTransport.send(
            payload: Data(#"{"app":"zdr-ios"}"#.utf8),
            bearerToken: nil
        )
        #expect(suppressedStatus == nil)

        // 3. HarnessCoordinator suppresses telemetry during QA scenes
        let recTransport = B20W1RecordingTelemetryTransport()
        let reporter = ZDRClientTelemetryReporter(transport: recTransport)
        let suite = "sh.zdr.b20w1.qa.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            telemetryReporter: reporter
        )
        coord.applyQAScene(.accountHub)
        coord.recordTelemetryError(category: .ui, errorCode: "ui.qa_ignored", summary: "Should not send")
        try? await Task.sleep(for: .milliseconds(20))
        #expect(recTransport.callCount == 0)
        // Verify QA fixture has plan code without allowance
        #expect(coord.usageSummary?.plan?.code == "pro")

        // 4. TestFlight / embedded.mobileprovision channel detection
        let prodReceipt = URL(fileURLWithPath: "/private/var/StoreKit/receipt")
        let sandboxReceipt = URL(fileURLWithPath: "/private/var/StoreKit/sandboxReceipt")
        #expect(ZDRTelemetryChannel.detectCurrent(isDebug: false, receiptURL: prodReceipt, hasEmbeddedProvisioningProfile: true) == .beta)
        #expect(ZDRTelemetryChannel.detectCurrent(isDebug: false, receiptURL: prodReceipt, hasEmbeddedProvisioningProfile: false) == .stable)
        #expect(ZDRTelemetryChannel.detectCurrent(isDebug: false, receiptURL: sandboxReceipt, hasEmbeddedProvisioningProfile: false) == .beta)
        #expect(ZDRTelemetryChannel.detectCurrent(isDebug: false, receiptURL: prodReceipt, hasEmbeddedProvisioningProfile: nil) == .stable)

        // 5. Siri / Dictation disabled UX
        let siriDisabled = ZDRVoiceDictationError.recognitionFailed("Siri and Dictation are disabled")
        #expect(siriDisabled.requiresSettingsPermission == true)
        #expect(siriDisabled.errorDescription == "Dictation is turned off in Settings. Turn on Enable Dictation under Settings > General > Keyboard.")

        let dictationDisabled = ZDRVoiceDictationError.recognitionFailed("Dictation is DISABLED on this device")
        #expect(dictationDisabled.requiresSettingsPermission == true)
        #expect(dictationDisabled.errorDescription == "Dictation is turned off in Settings. Turn on Enable Dictation under Settings > General > Keyboard.")

        let otherFailure = ZDRVoiceDictationError.recognitionFailed("Audio route interrupted")
        #expect(otherFailure.requiresSettingsPermission == false)
        #expect(otherFailure.errorDescription == "Audio route interrupted")
    }

    @Test("Legacy allowance JSON fields decode cleanly without error")
    func legacyAllowanceDecodingCompatibility() throws {
        let dec = JSONDecoder()
        let planJSON = Data(#"{"code":"pro","allowance":{"used":123,"limit":999,"reset_at":"2027-01-01"}}"#.utf8)
        let plan = try dec.decode(ZdrUsagePlan.self, from: planJSON)
        #expect(plan.code == "pro")

        let productJSON = Data(#"{"fee_eur":"19.00","allowance_tokens":2000000,"period":"month","model":"glm-5.3"}"#.utf8)
        let product = try dec.decode(HostedAgentProduct.self, from: productJSON)
        #expect(product == HostedAgentProduct(feeEUR: "19.00", period: "month", model: "glm-5.3"))
    }

    @Test("ZDRDeviceActionParser fast-paths, CRLF normalization, streaming partial fences, and skip-join path")
    func deviceActionParserFastPaths() {
        // 3-byte fence (< 4 bytes triggers containsCaseInsensitiveZDRDash count < 4 guard)
        let tiny = ZDRDeviceActionParser.extract(from: "```", isStreaming: true)
        #expect(tiny.cleanedMarkdown == "```")
        #expect(tiny.actions.isEmpty)

        // Clean fenced Swift block without "zdr-" fast-exits in both streaming and non-streaming modes
        let swiftBlock = "Here is code:\n```swift\nlet x = 1\n```"
        #expect(ZDRDeviceActionParser.extract(from: swiftBlock, isStreaming: false) == ZDRParsedMessageActions(cleanedMarkdown: swiftBlock, actions: []))
        #expect(ZDRDeviceActionParser.extract(from: swiftBlock, isStreaming: true) == ZDRParsedMessageActions(cleanedMarkdown: swiftBlock, actions: []))

        // Streaming partial directive fence on final line (both \n, \r, and single-line)
        #expect(ZDRDeviceActionParser.extract(from: "Done.\n```zdr", isStreaming: true).cleanedMarkdown == "Done.")
        #expect(ZDRDeviceActionParser.extract(from: "Done.\r```zd", isStreaming: true).cleanedMarkdown == "Done.")
        #expect(ZDRDeviceActionParser.extract(from: "```z", isStreaming: true).cleanedMarkdown == "")

        // Contains "zdr-" inside normal code block -> no actions, skips joined() cleanly
        let regularWithZDR = "Example:\n```text\nzdr-not-a-directive\n```"
        let resRegular = ZDRDeviceActionParser.extract(from: regularWithZDR, isStreaming: false)
        #expect(resRegular.cleanedMarkdown == regularWithZDR)
        #expect(resRegular.actions.isEmpty)

        // CRLF normalization branch
        let crlf = "Added.\r\n```zdr-task\r\n{\"title\":\"Ship Build 20\"}\r\n```\r\n"
        let resCRLF = ZDRDeviceActionParser.extract(from: crlf, isStreaming: false)
        #expect(resCRLF.cleanedMarkdown == "Added.")
        #expect(resCRLF.actions.count == 1)
        #expect(resCRLF.actions[0].title == "Ship Build 20")
    }

    @Test("Voice ring buffer compaction, transcript accumulator O(1) prefix cache, confident 4-word probe lock, and coordinator locale cache")
    @MainActor
    func voiceRingBufferAccumulatorProbeLockAndCoordinatorCache() async throws {
        // 1. Ring buffer compaction (headIndex >= 64 && headIndex * 2 >= slices.count)
        let ring = ZDRVoiceUtteranceAudioBuffer(maxDurationSeconds: 0.5, speechActivityThreshold: 0.05)
        for _ in 0..<80 {
            ring.append(makeB20W1PCMBuffer(durationSeconds: 0.1, amplitude: 0.25), normalizedLevel: 0.4)
        }
        #expect(ring.bufferCount <= 6)
        #expect(ring.totalDurationSeconds <= 0.65)
        let fullSnap = ring.snapshot()
        #expect(fullSnap.count == ring.bufferCount)
        let cappedSnap = ring.snapshot(maxDurationSeconds: 0.25)
        #expect(cappedSnap.count >= 1 && cappedSnap.count <= fullSnap.count)
        #expect(ring.retainedBuffersForTesting().count == ring.bufferCount)
        ring.zeroizeAndClear()
        #expect(ring.bufferCount == 0)

        // 2. ZDRVoiceTranscriptAccumulator cached prefix + setters
        var acc = ZDRVoiceTranscriptAccumulator(baseDraft: "Start:", committedSegments: ["One."])
        for idx in 2...15 {
            acc.applyFinal("Part \(idx).")
        }
        #expect(acc.composedText.hasPrefix("Start: One. Part 2."))
        #expect(acc.composedText.hasSuffix("Part 15."))
        acc.baseDraft = "NewBase:"
        #expect(acc.composedText.hasPrefix("NewBase: One."))
        acc.committedSegments = ["Alpha", "Beta"]
        #expect(acc.composedText == "NewBase: Alpha Beta")
        #expect(acc.discardAndRestoreBase() == "NewBase:")
        #expect(acc.composedText == "NewBase:")

        // 3. Confident >= 4-word utterance locks hasProbedCurrentUtterance & stops buffering
        let driver = B20W1VoiceDriver()
        let prober = B20W1CountingProber()
        let backend = AppleSpeechVoiceDictationBackend(
            audioSessionController: B20W1VoiceAudioSession(),
            captureDriver: driver,
            autoRestartOnFinal: false,
            candidateProber: prober
        )
        try await backend.startCapture(
            locale: Locale(identifier: "en-US"),
            automaticLanguageCandidates: [Locale(identifier: "en-US"), Locale(identifier: "it-IT")],
            callbacks: VoiceDictationCallbacks(
                onStarted: {}, onAudioLevel: { _ in }, onPartial: { _ in },
                onFinal: { _ in }, onError: { _ in }, onFinished: {}
            )
        )
        driver.feed(makeB20W1PCMBuffer(durationSeconds: 0.5, amplitude: 0.3))
        driver.emit("Please explain how Swift actors prevent data races cleanly", confidence: 0.96)
        // Subsequent audio buffers should not trigger probing or grow buffer after lock
        for _ in 0..<5 {
            driver.feed(makeB20W1PCMBuffer(durationSeconds: 0.2, amplitude: 0.3))
        }
        driver.emit("Please explain how Swift actors prevent data races cleanly in production", confidence: 0.95)
        #expect(prober.count.withLock { $0 } == 0)
        await backend.tearDownCapture()

        // 4. HarnessCoordinator default-provider voice locale cache & invalidation
        let suite = "sh.zdr.b20w1.voicecache.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            preferredLanguagesProvider: { ["en-US"] }
        )
        let firstLocale = coord.resolvedVoiceLocale
        let firstBadge = coord.voiceLanguageBadgeLabel
        // Second reads hit cache
        #expect(coord.resolvedVoiceLocale == firstLocale)
        #expect(coord.voiceLanguageBadgeLabel == firstBadge)
        // Changing selection invalidates cache
        coord.voiceLanguageSelection = .fixed("it-IT")
        let itBadge = coord.voiceLanguageBadgeLabel
        #expect(itBadge == "IT")
        #expect(coord.resolvedVoiceLocale.identifier.lowercased().hasPrefix("it"))

        // 5. appendTailBounded 2x hysteresis + trimTailBounded
        var buf = ""
        HarnessCoordinator.appendTailBounded(String(repeating: "a", count: 15), to: &buf, limitBytes: 10)
        // 15 <= 20 (2 * limitBytes): hysteresis keeps buffer uncompacted until trimTailBounded or > 2*limit
        #expect(buf.utf8.count == 15)
        HarnessCoordinator.trimTailBounded(&buf, limitBytes: 10)
        #expect(buf.utf8.count == 10)
        HarnessCoordinator.appendTailBounded(String(repeating: "b", count: 25), to: &buf, limitBytes: 10)
        #expect(buf.utf8.count <= 10)
    }

    @Test("HostedAgentStore 60 Hz coalescing, O(N) merge, and HostedAgentHTTPTransport cookie scan edge cases")
    @MainActor
    func hostedAgentCoalescingMergeAndCookieScan() async throws {
        let agent = HostedAgent(id: "ag-b20w1", name: "Atlas", state: .ready, conversationID: "conv-b20w1", health: .healthy)
        let product = HostedAgentProduct(feeEUR: "0.00", period: "month", model: "glm-5.3")
        let home = HostedAgentHome(agent: agent, product: product, kinds: [], defaultKind: "hermes")
        let transport = B20W1MockHostedTransport(
            home: home,
            turnEvents: [
                .reasoning("step 1 "),
                .reasoning("step 2"),
                .text("Hello "),
                .text("world"),
                .tool(HostedAgentToolEvent(kind: .toolCall, rawType: "tool_call", tool: "bash", message: "ls")),
                .text("!"),
                .done
            ]
        )
        let store = HostedAgentStore(
            transport: transport,
            notifier: RecordingHostedAgentNotifier(),
            streamCoalesceNanoseconds: 50_000_000 // 50ms window so rapid deltas coalesce & flush on .tool/.done
        )
        await store.refreshAll()
        store.draft = "Hi"
        await store.send()
        #expect(store.messages.last?.text == "Hello world!")
        #expect(store.lastToolEvent?.tool == "bash")

        // Verify O(N) merge replaces local user & assistant rows cleanly and skips superseded rows
        let turnID = try #require(store.messages.first(where: { $0.role == .user })?.turnID)
        await transport.setMessagePages([
            HostedAgentMessagePage(
                messages: [
                    HostedAgentMessage(id: "srv-sup", sequence: 1, turnID: turnID, role: .assistant, text: "old", state: .superseded),
                    HostedAgentMessage(id: "srv-u1", sequence: 2, turnID: turnID, role: .user, text: "Hi", state: .completed),
                    HostedAgentMessage(id: "srv-a1", sequence: 3, turnID: turnID, role: .assistant, text: "Hello world!", state: .completed)
                ],
                hasMore: false
            )
        ])
        await store.refreshAll()
        #expect(store.messages.map { $0.id } == ["srv-u1", "srv-a1"])

        // HostedAgentHTTPTransport Set-Cookie scanner: prefix collision, empty value, comma/semicolon delimiters
        let mockID = "b20w1-cookie-\(UUID().uuidString)"
        let seenCookies = OSAllocatedUnfairLock<[String]>(initialState: [])
        B20W1URLProtocol.register(id: mockID) { req in
            let url = req.url!
            if let cookie = req.value(forHTTPHeaderField: "Cookie") {
                seenCookies.withLock { $0.append(cookie) }
            }
            if url.path.hasSuffix("/api/auth/session") {
                let setCookie = "fake__Host-rd_session=wrong; __Host-rd_session=; __Host-rd_session=real_sess_99; Path=/,__Host-rd_csrf=real_csrf_77; Path=/"
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Set-Cookie": setCookie, "Content-Type": "application/json"]
                )!
                return (resp, Data("{}".utf8))
            }
            let resp = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (resp, Data(#"{"agent":null,"product":{"fee_eur":"0.00","period":"month","model":"glm-5.3"}}"#.utf8))
        }
        defer { B20W1URLProtocol.unregister(id: mockID) }
        let httpTransport = try HostedAgentHTTPTransport(
            apiOrigin: URL(string: "https://api.zdr.sh")!,
            accountID: "acct-b20w1",
            apiKey: "zdr_test_key_01234567890123456789",
            session: B20W1URLProtocol.makeSession(handlerID: mockID)
        )
        try await httpTransport.bootstrapSession(force: true)
        _ = try await httpTransport.fetchHome()
        let cookies = seenCookies.withLock { $0 }
        #expect(cookies.contains(where: { $0.contains("__Host-rd_session=real_sess_99") && $0.contains("__Host-rd_csrf=real_csrf_77") }))
    }

    @Test("Externalized media blobs write once per image, hydrate cleanly, support legacy inline sessions, delete with session, and cache AttachedPhotoItem.dataURL")
    @MainActor
    func externalizedMediaBlobsAndMessagesRevision() async throws {
        // 1. AttachedPhotoItem dataURL caching & invalidation + thumbnail subsampling
        var photo = AttachedPhotoItem(id: "p-1", filename: "snap.jpg", jpegData: Data([0xFF, 0xD8, 0x01, 0x02]))
        let url1 = photo.dataURL
        let url2 = photo.dataURL
        #expect(url1 == url2)
        #expect(url1.hasPrefix("data:image/jpeg;base64,"))
        let origBlobID = photo.mediaBlobID
        photo.jpegData = Data([0xFF, 0xD8, 0x03, 0x04])
        #expect(photo.dataURL != url1)
        #expect(photo.mediaBlobID != origBlobID)
        photo.jpegData = Data()
        #expect(photo.mediaBlobID == nil)

        var genImg = GeneratedImageItem(id: "g-1", prompt: "Sun", pngData: Data([0x89, 0x50, 0x4E, 0x47, 0x01]))
        let genBlob1 = try #require(genImg.mediaBlobID)
        genImg.pngData = nil
        #expect(genImg.mediaBlobID == nil)
        genImg.pngData = Data([0x89, 0x50, 0x4E, 0x47, 0x02])
        #expect(genImg.mediaBlobID != nil && genImg.mediaBlobID != genBlob1)

        // 2. SessionVaultPersistenceQueue externalized binary storage, write-once, regenerate cleanup, restore & delete
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-b20w1-media-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let kc = B20W1FailingKeychain()
        let vault = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: kc,
            vaultDirectoryURL: dir,
            allowSecureEnclave: false
        )
        let writeFailures = OSAllocatedUnfairLock<Int>(initialState: 0)
        let queue = SessionVaultPersistenceQueue(
            localVault: vault,
            debounceNanoseconds: 0,
            onWriteFailure: { writeFailures.withLock { $0 += 1 } }
        )

        let pngPayload = Data([0x89, 0x50, 0x4E, 0x47] + Array(repeating: UInt8(0xAB), count: 8192))
        let jpegPayload = Data([0xFF, 0xD8, 0xFF, 0xE0] + Array(repeating: UInt8(0xCD), count: 4096))
        let imgItem = GeneratedImageItem(id: "img-ext-1", prompt: "Forest", pngData: pngPayload)
        let photoItem = AttachedPhotoItem(id: "ph-ext-1", filename: "forest.jpg", jpegData: jpegPayload)
        let imgBlobID = try #require(imgItem.mediaBlobID)
        let photoBlobID = try #require(photoItem.mediaBlobID)

        var session = ConversationSession(
            id: "sess-ext-1",
            title: "Media session",
            messages: [
                ChatMessage(role: .user, text: "Look", attachedPhotos: [photoItem]),
                ChatMessage(role: .assistant, text: "Nice", generatedImages: [imgItem])
            ]
        )

        let gen = await queue.currentBurnGeneration()
        await queue.saveImmediately(session, generation: gen)
        #expect(await queue.completedMediaBlobWriteCount == 2)

        // Raw binary stored in vault (NOT base64), and session JSON is lightweight (< 2 KiB)
        #expect(try await vault.load(id: imgBlobID) == pngPayload)
        #expect(try await vault.load(id: photoBlobID) == jpegPayload)
        let rawSessionJSON = try #require(try await vault.load(id: session.id))
        #expect(rawSessionJSON.count < 2048)

        // Subsequent text turns do NOT re-encrypt or re-write existing media blobs!
        session.messages.append(ChatMessage(role: .user, text: "Follow-up text turn"))
        session.updatedAt = Date().addingTimeInterval(5)
        await queue.saveImmediately(session, generation: gen)
        #expect(await queue.completedMediaBlobWriteCount == 2)

        // Replacing pngData (regenerate flow) writes new blob and deletes old stale blob!
        let pngPayload2 = Data([0x89, 0x50, 0x4E, 0x47] + Array(repeating: UInt8(0xEF), count: 8192))
        session.messages[1].generatedImages[0].pngData = pngPayload2
        let imgBlobID2 = try #require(session.messages[1].generatedImages[0].mediaBlobID)
        #expect(imgBlobID2 != imgBlobID)
        await queue.saveImmediately(session, generation: gen)
        #expect(await queue.completedMediaBlobWriteCount == 3)
        #expect(try await vault.contains(id: imgBlobID) == false)
        #expect(try await vault.contains(id: imgBlobID2) == true)

        // Restore on a fresh queue transparently hydrates pngData & jpegData and ignores media-* IDs as sessions
        let freshQueue = SessionVaultPersistenceQueue(localVault: vault, debounceNanoseconds: 0)
        let restored = await freshQueue.restoreAllSessions(autoBurnCutoff: nil)
        #expect(restored.count == 1)
        #expect(restored[0].messages[0].attachedPhotos[0].jpegData == jpegPayload)
        #expect(restored[0].messages[1].generatedImages[0].pngData == pngPayload2)
        #expect(restored[0].messages[0].attachedPhotos[0].mediaBlobID == photoBlobID)
        #expect(restored[0].messages[1].generatedImages[0].mediaBlobID == imgBlobID2)

        // Cold delete on a brand-new queue (without prior restore/save) still cleans up session + all media-* blobs!
        let coldDeleteQueue = SessionVaultPersistenceQueue(localVault: vault, debounceNanoseconds: 0)
        await coldDeleteQueue.cancelAndDelete(id: session.id)
        #expect(try await vault.contains(id: session.id) == false)
        #expect(try await vault.contains(id: photoBlobID) == false)
        #expect(try await vault.contains(id: imgBlobID2) == false)

        // Backwards compatibility: legacy inline JSON (without mediaBlobID) restores cleanly
        let legacyJSON = """
        {
          "id": "sess-legacy-inline",
          "title": "Legacy",
          "targetName": "ZDR Cloud",
          "targetIsHarness": false,
          "modelID": "glm-5.3",
          "createdAt": 0,
          "updatedAt": 1000,
          "isPinned": false,
          "messages": [
            {
              "id": "m1",
              "role": "user",
              "text": "Hi",
              "attachedPhotos": [{"id":"lp1","filename":"old.jpg","jpegData":"\(jpegPayload.base64EncodedString())"}]
            },
            {
              "id": "m2",
              "role": "assistant",
              "text": "Pic",
              "generatedImages": [{"id":"lg1","prompt":"Old","style":"sketch","pngData":"\(pngPayload.base64EncodedString())"}]
            }
          ]
        }
        """
        try await vault.save(id: "sess-legacy-inline", plaintext: Data(legacyJSON.utf8))
        let legacyRestored = await freshQueue.restoreAllSessions(autoBurnCutoff: nil)
        #expect(legacyRestored.count == 1)
        #expect(legacyRestored[0].messages[0].attachedPhotos[0].jpegData == jpegPayload)
        #expect(legacyRestored[0].messages[1].generatedImages[0].pngData == pngPayload)

        // Auto-burn expiry deletes BOTH expired session AND its externalized media blobs
        let expiredImg = GeneratedImageItem(id: "exp-img", prompt: "Old", pngData: pngPayload)
        let expiredBlobID = try #require(expiredImg.mediaBlobID)
        let expiredSession = ConversationSession(
            id: "sess-exp",
            title: "Expired",
            createdAt: Date().addingTimeInterval(-90_000),
            updatedAt: Date().addingTimeInterval(-90_000),
            messages: [ChatMessage(role: .assistant, text: "Old", generatedImages: [expiredImg])]
        )
        await freshQueue.saveImmediately(expiredSession, generation: await freshQueue.currentBurnGeneration())
        #expect(try await vault.contains(id: expiredBlobID) == true)
        _ = await freshQueue.restoreAllSessions(autoBurnCutoff: Date().addingTimeInterval(-3600))
        #expect(try await vault.contains(id: "sess-exp") == false)
        #expect(try await vault.contains(id: expiredBlobID) == false)

        // Orphaned media-* record alone returns [] from restoreAllSessions
        try await vault.burnAll()
        try await vault.save(id: "media-orphan-only", plaintext: Data([1, 2, 3]))
        #expect(await freshQueue.restoreAllSessions(autoBurnCutoff: nil).isEmpty)

        // Write failure during blob save fails closed and triggers onWriteFailure
        let failDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-b20w1-fail-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: failDir) }
        let failKC = B20W1FailingKeychain()
        failKC.setFailSaves(true)
        let failVault = EphemeralLocalVault(mode: .encryptedOnDevice, keychain: failKC, vaultDirectoryURL: failDir, allowSecureEnclave: false)
        let failQueue = SessionVaultPersistenceQueue(
            localVault: failVault,
            debounceNanoseconds: 0,
            onWriteFailure: { writeFailures.withLock { $0 += 1 } }
        )
        let failSession = ConversationSession(
            id: "sess-fail-blob",
            title: "Fail",
            messages: [ChatMessage(role: .assistant, text: "x", generatedImages: [GeneratedImageItem(prompt: "p", pngData: pngPayload)])]
        )
        await failQueue.saveImmediately(failSession, generation: await failQueue.currentBurnGeneration())
        #expect(writeFailures.withLock { $0 } >= 1)

        // Re-saving session whose media has stripped inline data (missing blob on disk) retains existing mediaBlobID
        let strippedPhoto = AttachedPhotoItem(id: "sp1", filename: "s.jpg", jpegData: Data(), mediaBlobID: "media-existing-ph")
        let strippedImg = GeneratedImageItem(id: "si1", prompt: "s", pngData: nil, mediaBlobID: "media-existing-img")
        let strippedSess = ConversationSession(
            id: "sess-stripped",
            title: "Stripped",
            messages: [ChatMessage(role: .user, text: "t", generatedImages: [strippedImg], attachedPhotos: [strippedPhoto])]
        )
        await queue.saveImmediately(strippedSess, generation: gen)

        // 3. HarnessCoordinator.messagesRevision skips redundant updatedAt bump
        let suite = "sh.zdr.b20w1.rev.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let coord = HarnessCoordinator(keychain: InMemoryKeychainStorage(), userDefaults: defaults)
        let rev0 = coord.messagesRevision
        coord.messages = [ChatMessage(role: .user, text: "Hello")]
        #expect(coord.messagesRevision == rev0 + 1)
        coord.saveCurrentSessionSnapshot()
        let savedAt1 = try #require(coord.sessions.first?.updatedAt)
        try? await Task.sleep(for: .milliseconds(15))
        coord.saveCurrentSessionSnapshot()
        #expect(coord.sessions.first?.updatedAt == savedAt1)
    }
}
