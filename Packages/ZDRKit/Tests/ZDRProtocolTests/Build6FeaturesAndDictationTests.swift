import AVFoundation
import Foundation
import Speech
import Testing
@testable import ZDRProtocol
import ZDRCrypto

// MARK: - Deterministic Voice Dictation Test Doubles

private final class MockVoiceDictationBackend: VoiceDictationBackend, @unchecked Sendable {
    private let lock = NSLock()
    var available: Bool
    var speechGranted: Bool
    var micGranted: Bool
    var startError: Error?
    var startCaptureCalls = 0
    var finishAudioCalls = 0
    var tearDownCalls = 0
    private var callbacks: VoiceDictationCallbacks?

    init(
        available: Bool = true,
        speechGranted: Bool = true,
        micGranted: Bool = true,
        startError: Error? = nil
    ) {
        self.available = available
        self.speechGranted = speechGranted
        self.micGranted = micGranted
        self.startError = startError
    }

    func isOnDeviceAvailable(locale: Locale) -> Bool {
        _ = locale
        return lock.withLock { available }
    }

    func requestSpeechAuthorization() async -> Bool {
        lock.withLock { speechGranted }
    }

    func requestMicrophoneAuthorization() async -> Bool {
        lock.withLock { micGranted }
    }

    func startCapture(locale: Locale, callbacks: VoiceDictationCallbacks) async throws {
        _ = locale
        let err = lock.withLock { () -> Error? in
            startCaptureCalls += 1
            self.callbacks = callbacks
            // Emit .started before the call count becomes observable to the
            // test, so events emitted immediately after startCaptureCalls > 0
            // can never race ahead of the lifecycle's first event.
            if startError == nil {
                callbacks.onStarted()
            }
            return startError
        }
        if let err {
            throw err
        }
    }

    func finishAudioInput() async {
        lock.withLock { finishAudioCalls += 1 }
    }

    func tearDownCapture() async {
        lock.withLock {
            tearDownCalls += 1
            callbacks = nil
        }
    }

    func emitAudioLevel(_ level: Double) {
        lock.withLock { callbacks }?.onAudioLevel(level)
    }

    func emitPartial(_ text: String) {
        lock.withLock { callbacks }?.onPartial(text)
    }

    func emitFinal(_ text: String) {
        lock.withLock { callbacks }?.onFinal(text)
    }

    func emitError(_ error: ZDRVoiceDictationError) {
        lock.withLock { callbacks }?.onError(error)
    }

    func emitFinished() {
        lock.withLock { callbacks }?.onFinished()
    }
}

private final class ScriptedVoiceDictationEngine: ZDRVoiceDictationEngine, @unchecked Sendable {
    private let lock = NSLock()
    let isOnDeviceRecognitionAvailable: Bool
    var stopCalls = 0
    var cancelCalls = 0
    private let script: @Sendable (AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation) -> Void

    init(
        available: Bool = true,
        script: @escaping @Sendable (AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation) -> Void
    ) {
        self.isOnDeviceRecognitionAvailable = available
        self.script = script
    }

    func startDictation(locale: Locale) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        _ = locale
        return AsyncThrowingStream { continuation in
            self.script(continuation)
        }
    }

    func stopDictation() async {
        lock.withLock { stopCalls += 1 }
    }

    func cancelDictation() async {
        lock.withLock { cancelCalls += 1 }
    }

    var recordedStopCalls: Int { lock.withLock { stopCalls } }
    var recordedCancelCalls: Int { lock.withLock { cancelCalls } }
}

// MARK: - Build 6 Stub URLProtocol for Streaming Coalescing & Telemetry Tests

private final class Build6CloudRegistry: @unchecked Sendable {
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

private final class Build6CloudURLProtocol: URLProtocol, @unchecked Sendable {
    private static let registry = Build6CloudRegistry()

    static func register(host: String, handler: @escaping Build6CloudRegistry.Handler) {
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

// MARK: - Suite

@Suite("Build 6: 120 Hz Coalescing, On-Device Voice Dictation & Conversation Craft")
struct Build6FeaturesAndDictationTests {

    // MARK: - 1. 120 Hz Coalescing & Response Telemetry

    @Test("120 Hz stream coalescer batches rapid bursts into a single mutation and flushes immediately on completion, cancellation, and error")
    @MainActor
    func streamCoalescing120HzAndTelemetry() async throws {
        #expect(HarnessCoordinator.streamCoalesceIntervalNanoseconds == 8_333_333)

        let suiteName = "sh.zdr.tests.b6.coalesce.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Use a 40ms coalesce window in this test so the 30 synchronous deltas reliably batch into 1 flush.
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            streamCoalesceNanoseconds: 40_000_000
        )

        // Feed 30 rapid text & reasoning deltas via ServerEvent.streamDelta (remote harness path).
        coord.handleServerEvent(.durableEvent(
            sessionID: coord.activeSessionID,
            event: SessionEvent(seq: 1, timeMs: 1000, data: .turnStart(turnID: "t-1", mode: .build))
        ))
        for i in 0..<15 {
            coord.handleServerEvent(.streamDelta(
                sessionID: coord.activeSessionID,
                chunk: .reasoningDelta(index: 0, delta: "r\(i) ")
            ))
        }
        for i in 0..<15 {
            coord.handleServerEvent(.streamDelta(
                sessionID: coord.activeSessionID,
                chunk: .textDelta(index: 0, delta: "w\(i) ")
            ))
        }
        // Before flush fires, zero redundant per-chunk flushes happened.
        #expect(coord.streamFlushCount == 0)

        // Immediate flush on `.finish` delivers the entire burst in ONE single mutation.
        coord.handleServerEvent(.streamDelta(
            sessionID: coord.activeSessionID,
            chunk: .usage(usage: TokenUsage(inputUncached: 10, outputTokens: 42, reasoningTokens: 12))
        ))
        coord.handleServerEvent(.streamDelta(
            sessionID: coord.activeSessionID,
            chunk: .finish(reason: .stop)
        ))
        #expect(coord.streamFlushCount == 1)
        #expect(coord.messages.count == 1)
        #expect(coord.messages[0].text.contains("w0 "))
        #expect(coord.messages[0].text.contains("w14 "))
        #expect(coord.messages[0].reasoning?.contains("r14 ") == true)

        // Completing turn finalizes responseDurationSeconds & approximateOutputTokens (using reported 42).
        coord.handleServerEvent(.durableEvent(
            sessionID: coord.activeSessionID,
            event: SessionEvent(seq: 2, timeMs: 2000, data: .turnEnd(turnID: "t-1", reason: .completed))
        ))
        let finished = try #require(coord.messages.first)
        #expect(finished.isStreaming == false)
        #expect((finished.responseDurationSeconds ?? 0) > 0)
        #expect(finished.formattedResponseDuration != nil)
        #expect(finished.approximateOutputTokens == 42)

        // Verify natural 120 Hz timed flush fires cleanly without manual flush.
        let fastCoord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults
        )
        fastCoord.handleServerEvent(.streamDelta(
            sessionID: fastCoord.activeSessionID,
            chunk: .textDelta(index: 0, delta: "Hello ")
        ))
        fastCoord.handleServerEvent(.streamDelta(
            sessionID: fastCoord.activeSessionID,
            chunk: .textDelta(index: 0, delta: "120Hz")
        ))
        let flushDeadline = Date().addingTimeInterval(10.0)
        while fastCoord.streamFlushCount == 0 && Date() < flushDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(fastCoord.streamFlushCount == 1)
        // P0.3: Live 120 Hz text flushes into isolated StreamingDraftStore without mutating messages array.
        #expect(fastCoord.streamingDraft.text == "Hello 120Hz")
        #expect(fastCoord.streamingDraft.isActive == true)

        // Cancellation flushes pending deltas immediately and attaches fallback token estimate.
        fastCoord.handleServerEvent(.streamDelta(
            sessionID: fastCoord.activeSessionID,
            chunk: .textDelta(index: 0, delta: " world!")
        ))
        fastCoord.cancelActiveGeneration()
        let canceledMsg = try #require(fastCoord.messages.first)
        #expect(canceledMsg.text == "Hello 120Hz world!")
        #expect(canceledMsg.isStreaming == false)
        #expect((canceledMsg.responseDurationSeconds ?? 0) > 0)
        #expect((canceledMsg.approximateOutputTokens ?? 0) > 0)
    }

    @Test("Cloud SSE streaming records responseDurationSeconds & approximateOutputTokens and ChatMessage Codable stays backwards-compatible")
    @MainActor
    func cloudSSETelemetryAndCodableCompatibility() async throws {
        // Test formattedResponseDuration & estimateApproximateTokens edge cases.
        #expect(ChatMessage(role: .assistant, text: "hi", responseDurationSeconds: nil).formattedResponseDuration == nil)
        #expect(ChatMessage(role: .assistant, text: "hi", responseDurationSeconds: 0.02).formattedResponseDuration == "0.1s")
        #expect(ChatMessage(role: .assistant, text: "hi", responseDurationSeconds: 1.84).formattedResponseDuration == "1.8s")
        #expect(ChatMessage(role: .assistant, text: "hi", responseDurationSeconds: 60.0).formattedResponseDuration == "1m")
        #expect(ChatMessage(role: .assistant, text: "hi", responseDurationSeconds: 125.0).formattedResponseDuration == "2m 5s")
        #expect(ChatMessage.estimateApproximateTokens(text: "   ", reasoning: nil) == 0)
        #expect(ChatMessage.estimateApproximateTokens(text: "One two three four five", reasoning: "Thinking") >= 7)

        // Backwards-compatible Codable: legacy JSON without telemetry fields decodes to nil.
        let legacyJSON = """
        {"id":"m1","role":"assistant","text":"Legacy reply"}
        """
        let decodedLegacy = try JSONDecoder().decode(ChatMessage.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.responseDurationSeconds == nil)
        #expect(decodedLegacy.approximateOutputTokens == nil)

        // Round-trip with telemetry fields present.
        let withTelemetry = ChatMessage(
            id: "m2",
            role: .assistant,
            text: "Modern reply",
            responseDurationSeconds: 1.75,
            approximateOutputTokens: 24
        )
        let encoded = try JSONEncoder().encode(withTelemetry)
        let decodedModern = try JSONDecoder().decode(ChatMessage.self, from: encoded)
        #expect(decodedModern.responseDurationSeconds == 1.75)
        #expect(decodedModern.approximateOutputTokens == 24)

        // End-to-end Cloud SSE burst records duration & output tokens.
        let host = "b6-sse-\(UUID().uuidString.lowercased()).test"
        defer { Build6CloudURLProtocol.unregister(host: host) }
        Build6CloudURLProtocol.register(host: host) { req in
            let url = req.url!
            if url.path.contains("/v1/chat/completions") {
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "text/event-stream",
                        "X-Token-Retention": "zero"
                    ]
                )!
                let sse = [
                    "data: {\"choices\":[{\"delta\":{\"content\":\"Smooth \"}}]}",
                    "data: {\"choices\":[{\"delta\":{\"content\":\"120 Hz \"}}]}",
                    "data: {\"choices\":[{\"delta\":{\"content\":\"streaming.\"}}]}",
                    "data: [DONE]"
                ].joined(separator: "\n\n") + "\n\n"
                return (resp, Data(sse.utf8))
            }
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            if url.path.contains("/v1/me") {
                return (resp, Data("{\"email\":\"b6@zdr.sh\",\"name\":\"B6\"}".utf8))
            }
            return (resp, Data("{\"data\":[]}".utf8))
        }

        let session = ZDRURLSessionFactory.makeEphemeralTLS13Session(protocolClasses: [Build6CloudURLProtocol.self])
        let origin = URL(string: "https://\(host)")!
        let cloud = try ZDRCloudTransport(appOrigin: origin, apiOrigin: origin, session: session)
        let suiteName = "sh.zdr.tests.b6.cloud.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            cloudTransport: cloud
        )
        try await coord.signInWithAPIKey("zdr_b6_cloud_telemetry_test_key_0123")
        await coord.sendPrompt("Test telemetry")
        let deadline = Date().addingTimeInterval(15.0)
        while coord.isGenerating && Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        let reply = try #require(coord.messages.last)
        #expect(reply.text == "Smooth 120 Hz streaming.")
        #expect((reply.responseDurationSeconds ?? 0) > 0)
        #expect((reply.approximateOutputTokens ?? 0) >= 4)
    }

    // MARK: - 2. 100% On-Device Private Voice Dictation

    @Test("OnDeviceVoiceDictation helpers enforce requiresOnDeviceRecognition=true, compute RMS audio levels, merge transcripts, and obey copy hygiene")
    func voiceDictationHelpersAndCopyHygiene() throws {
        // Strictly verify Apple Speech request forces on-device recognition.
        let speechReq = SFSpeechAudioBufferRecognitionRequest()
        ZDRVoiceDictationHelpers.configureOnDeviceRequest(speechReq)
        #expect(speechReq.requiresOnDeviceRecognition == true)
        #expect(speechReq.shouldReportPartialResults == true)
        #expect(speechReq.addsPunctuation == true)

        // RMS level computation from [Float].
        #expect(ZDRVoiceDictationHelpers.normalizedAudioLevel(from: []) == 0.0)
        #expect(ZDRVoiceDictationHelpers.normalizedAudioLevel(from: [0.0, 0.0, 0.0]) == 0.0)
        let quiet = ZDRVoiceDictationHelpers.normalizedAudioLevel(from: [0.005, -0.005, 0.005])
        let loud = ZDRVoiceDictationHelpers.normalizedAudioLevel(from: [0.6, -0.6, 0.6])
        #expect(quiet > 0.0 && quiet < loud)
        #expect(loud <= 1.0 && loud > 0.9)

        // RMS level computation directly from AVAudioPCMBuffer.
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let pcmBuffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 64))
        pcmBuffer.frameLength = 0
        #expect(ZDRVoiceDictationHelpers.normalizedAudioLevel(from: pcmBuffer) == 0.0)

        pcmBuffer.frameLength = 64
        if let channel = pcmBuffer.floatChannelData?[0] {
            for i in 0..<64 { channel[i] = 0.0 }
        }
        #expect(ZDRVoiceDictationHelpers.normalizedAudioLevel(from: pcmBuffer) == 0.0)

        if let channel = pcmBuffer.floatChannelData?[0] {
            for i in 0..<64 { channel[i] = 0.2 }
        }
        let pcmLevel = ZDRVoiceDictationHelpers.normalizedAudioLevel(from: pcmBuffer)
        #expect(pcmLevel > 0.5 && pcmLevel <= 1.0)

        // Transcript merging preserves existing prefix cleanly.
        #expect(ZDRVoiceDictationHelpers.mergeTranscript(prefix: "", liveTranscript: "  hello world ") == "hello world")
        #expect(ZDRVoiceDictationHelpers.mergeTranscript(prefix: "Draft", liveTranscript: "   ") == "Draft")
        #expect(ZDRVoiceDictationHelpers.mergeTranscript(prefix: "Draft ", liveTranscript: "more text") == "Draft more text")
        #expect(ZDRVoiceDictationHelpers.mergeTranscript(prefix: "Line 1\n", liveTranscript: "Line 2") == "Line 1\nLine 2")
        #expect(ZDRVoiceDictationHelpers.mergeTranscript(prefix: "Draft", liveTranscript: "appended") == "Draft appended")

        // Error mapping covers framework codes and redacts secrets.
        #expect(ZDRVoiceDictationHelpers.mapRecognitionError(ZDRVoiceDictationError.audioSessionFailed) == .audioSessionFailed)
        #expect(ZDRVoiceDictationHelpers.mapRecognitionError(CancellationError()) == .cancelled)
        #expect(ZDRVoiceDictationHelpers.mapRecognitionError(NSError(domain: "kLSRErrorDomain", code: 216)) == .cancelled)
        #expect(ZDRVoiceDictationHelpers.mapRecognitionError(NSError(domain: "kLSRErrorDomain", code: 301)) == .cancelled)
        #expect(ZDRVoiceDictationHelpers.mapRecognitionError(NSError(domain: "kLSRErrorDomain", code: 1101)) == .onDeviceRecognitionUnavailable)
        #expect(ZDRVoiceDictationHelpers.mapRecognitionError(NSError(domain: "kLSRErrorDomain", code: 1107)) == .onDeviceRecognitionUnavailable)
        let secretErr = NSError(domain: "test", code: 99, userInfo: [NSLocalizedDescriptionKey: "Failed with sk-1234567890abcdefghijklmno"])
        if case .recognitionFailed(let redactedMsg) = ZDRVoiceDictationHelpers.mapRecognitionError(secretErr) {
            #expect(!redactedMsg.contains("sk-1234567890abcdefghijklmno"))
            #expect(redactedMsg.contains("[REDACTED:"))
        } else {
            Issue.record("Expected recognitionFailed")
        }
        let emptyErr = NSError(domain: "test", code: 98, userInfo: [NSLocalizedDescriptionKey: "   "])
        #expect(ZDRVoiceDictationHelpers.mapRecognitionError(emptyErr) == .recognitionFailed("Dictation stopped unexpectedly. Please try again."))

        // Anti-slop plain-English copy hygiene across all ZDRVoiceDictationError cases.
        let allErrors: [ZDRVoiceDictationError] = [
            .speechPermissionDenied,
            .microphonePermissionDenied,
            .onDeviceRecognitionUnavailable,
            .audioSessionFailed,
            .recognitionFailed(""),
            .recognitionFailed("Custom error"),
            .cancelled
        ]
        let banned = [
            "—", "–", "->", "→", "ml-kem", "ml-dsa", "x25519", "chacha", "hkdf", "pqc",
            "post-quantum", "sfspeech", "avaudio", "🎙", "🎤", "🔒"
        ]
        for err in allErrors {
            let desc = err.errorDescription ?? ""
            #expect(!desc.isEmpty)
            let lower = desc.lowercased()
            for token in banned {
                #expect(!lower.contains(token), "Forbidden token '\(token)' found in '\(desc)'")
            }
        }
    }

    @Test("OnDeviceVoiceDictationEngine deterministically handles permissions, fail-closed unavailable, live stream events, stop, and cancel")
    func voiceDictationEngineLifecycle() async throws {
        // 1. Speech permission denied -> fails closed without starting capture.
        let speechDeniedBackend = MockVoiceDictationBackend(available: true, speechGranted: false, micGranted: true)
        let speechDeniedEngine = OnDeviceVoiceDictationEngine(backend: speechDeniedBackend)
        #expect(speechDeniedEngine.isOnDeviceRecognitionAvailable == true)
        do {
            for try await _ in speechDeniedEngine.startDictation() {}
            Issue.record("Expected speechPermissionDenied")
        } catch let err as ZDRVoiceDictationError {
            #expect(err == .speechPermissionDenied)
            #expect(speechDeniedBackend.startCaptureCalls == 0)
        }

        // 2. Microphone permission denied -> fails closed without starting capture.
        let micDeniedBackend = MockVoiceDictationBackend(available: true, speechGranted: true, micGranted: false)
        let micDeniedEngine = OnDeviceVoiceDictationEngine(backend: micDeniedBackend)
        do {
            for try await _ in micDeniedEngine.startDictation() {}
            Issue.record("Expected microphonePermissionDenied")
        } catch let err as ZDRVoiceDictationError {
            #expect(err == .microphonePermissionDenied)
            #expect(micDeniedBackend.startCaptureCalls == 0)
        }

        // 3. On-device recognition unavailable -> fails closed BEFORE touching microphone!
        let unavailableBackend = MockVoiceDictationBackend(available: false, speechGranted: true, micGranted: true)
        let unavailableEngine = OnDeviceVoiceDictationEngine(backend: unavailableBackend)
        #expect(unavailableEngine.isOnDeviceRecognitionAvailable == false)
        do {
            for try await _ in unavailableEngine.startDictation() {}
            Issue.record("Expected onDeviceRecognitionUnavailable")
        } catch let err as ZDRVoiceDictationError {
            #expect(err == .onDeviceRecognitionUnavailable)
            #expect(unavailableBackend.startCaptureCalls == 0)
        }

        // 4. Audio session start failure -> tears down capture and propagates audioSessionFailed.
        let audioFailBackend = MockVoiceDictationBackend(startError: ZDRVoiceDictationError.audioSessionFailed)
        let audioFailEngine = OnDeviceVoiceDictationEngine(backend: audioFailBackend)
        do {
            for try await _ in audioFailEngine.startDictation() {}
            Issue.record("Expected audioSessionFailed")
        } catch let err as ZDRVoiceDictationError {
            #expect(err == .audioSessionFailed)
            #expect(audioFailBackend.tearDownCalls >= 1)
        }

        // 5. Full start -> audioLevel (clamped) -> partial -> final -> finished lifecycle.
        let happyBackend = MockVoiceDictationBackend()
        let happyEngine = OnDeviceVoiceDictationEngine(backend: happyBackend)
        let stream = happyEngine.startDictation(locale: Locale(identifier: "en_US"))

        let collector = Task<[ZDRVoiceDictationEvent], Error> {
            var events: [ZDRVoiceDictationEvent] = []
            for try await event in stream {
                events.append(event)
            }
            return events
        }

        while happyBackend.startCaptureCalls == 0 {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        happyBackend.emitAudioLevel(-0.2)
        happyBackend.emitAudioLevel(0.65)
        happyBackend.emitAudioLevel(1.8)
        happyBackend.emitPartial("Refactor the")
        happyBackend.emitFinal("Refactor the parser")
        happyBackend.emitFinished()

        let events = try await collector.value
        #expect(events == [
            .started,
            .audioLevel(0.0),
            .audioLevel(0.65),
            .audioLevel(1.0),
            .partialTranscript("Refactor the"),
            .finalTranscript("Refactor the parser"),
            .stopped
        ])

        // Calling stopDictation when idle is a safe no-op.
        await happyEngine.stopDictation()
        #expect(happyBackend.finishAudioCalls == 0)

        // 6. Explicit stopDictation finishes audio input, emits .stopped, and tears down capture.
        let stopBackend = MockVoiceDictationBackend()
        let stopEngine = OnDeviceVoiceDictationEngine(backend: stopBackend)
        let stopStream = stopEngine.startDictation()
        let stopCollector = Task<[ZDRVoiceDictationEvent], Error> {
            var collected: [ZDRVoiceDictationEvent] = []
            for try await ev in stopStream { collected.append(ev) }
            return collected
        }
        while stopBackend.startCaptureCalls == 0 {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        stopBackend.emitPartial("Quick note")
        await stopEngine.stopDictation()
        let stopEvents = try await stopCollector.value
        #expect(stopEvents.contains(.started))
        #expect(stopEvents.contains(.partialTranscript("Quick note")))
        #expect(stopEvents.last == .stopped)
        #expect(stopBackend.finishAudioCalls == 1)
        #expect(stopBackend.tearDownCalls >= 1)

        // 7. Explicit cancelDictation tears down cleanly; error callback propagates error.
        let errBackend = MockVoiceDictationBackend()
        let errEngine = OnDeviceVoiceDictationEngine(backend: errBackend)
        let errStream = errEngine.startDictation()
        let errTask = Task<Void, Error> {
            for try await _ in errStream {}
        }
        while errBackend.startCaptureCalls == 0 {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        errBackend.emitError(.recognitionFailed("Mic disconnected"))
        do {
            try await errTask.value
            Issue.record("Expected recognitionFailed")
        } catch let err as ZDRVoiceDictationError {
            #expect(err == .recognitionFailed("Mic disconnected"))
        }

        let cancelBackend = MockVoiceDictationBackend()
        let cancelEngine = OnDeviceVoiceDictationEngine(backend: cancelBackend)
        let cancelStream = cancelEngine.startDictation()
        let cancelTask = Task<[ZDRVoiceDictationEvent], Error> {
            var collected: [ZDRVoiceDictationEvent] = []
            for try await ev in cancelStream { collected.append(ev) }
            return collected
        }
        while cancelBackend.startCaptureCalls == 0 {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        await cancelEngine.cancelDictation()
        let cancelEvents = try await cancelTask.value
        #expect(cancelEvents.last == .stopped)

        // Default live init compiles and checks availability without crashing in Simulator.
        let defaultLive = OnDeviceVoiceDictationEngine()
        _ = defaultLive.isOnDeviceRecognitionAvailable
    }

    @Test("HarnessCoordinator wires toggleVoiceDictation/stopVoiceDictation into composerDraft, draftsBySessionID, and handles errors cleanly")
    @MainActor
    func coordinatorVoiceDictationIntegration() async throws {
        let suiteName = "sh.zdr.tests.b6.dictcoord.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let engine = ScriptedVoiceDictationEngine { cont in
            cont.yield(.started)
            cont.yield(.audioLevel(0.45))
            cont.yield(.partialTranscript("check the"))
            cont.yield(.partialTranscript("check the build"))
            cont.yield(.finalTranscript("check the build log"))
            cont.yield(.stopped)
            cont.finish()
        }

        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            voiceDictationEngine: engine,
            voiceLanguageOptionsProvider: { [ZDRVoiceLanguageOption(locale: Locale(identifier: "en-US"))] }
        )
        coord.composerDraft = "Please"
        coord.toggleVoiceDictation()
        await coord.waitForDictationIdleForTesting()

        #expect(coord.isDictating == false)
        #expect(coord.dictationAudioLevel == 0.0)
        #expect(coord.dictationError == nil)
        #expect(coord.composerDraft == "Please check the build log")
        #expect(coord.draftsBySessionID[coord.activeSessionID] == "Please check the build log")

        // Toggle while active stops dictation cleanly.
        let holdEngine = ScriptedVoiceDictationEngine { cont in
            cont.yield(.started)
            cont.yield(.audioLevel(0.7))
            cont.yield(.partialTranscript("hold test"))
        }
        let holdCoord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            voiceDictationEngine: holdEngine,
            voiceLanguageOptionsProvider: { [ZDRVoiceLanguageOption(locale: Locale(identifier: "en-US"))] }
        )
        holdCoord.toggleVoiceDictation()
        let holdDeadline = Date().addingTimeInterval(3.0)
        while holdCoord.composerDraft != "hold test" && Date() < holdDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(holdCoord.isDictating == true)
        #expect(holdCoord.composerDraft == "hold test")
        holdCoord.toggleVoiceDictation()
        #expect(holdCoord.isDictating == false)
        #expect(holdCoord.dictationAudioLevel == 0.0)
        let stopDeadline = Date().addingTimeInterval(2.0)
        while holdEngine.recordedStopCalls < 1 && Date() < stopDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(holdEngine.recordedStopCalls == 1)

        // Error surfaces calm plain-English dictationError; cancelled stays quiet.
        let unavailEngine = ScriptedVoiceDictationEngine(available: false) { cont in
            cont.finish(throwing: ZDRVoiceDictationError.onDeviceRecognitionUnavailable)
        }
        let errCoord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            voiceDictationEngine: unavailEngine,
            voiceLanguageOptionsProvider: { [ZDRVoiceLanguageOption(locale: Locale(identifier: "en-US"))] }
        )
        errCoord.toggleVoiceDictation()
        await errCoord.waitForDictationIdleForTesting()
        #expect(errCoord.isDictating == false)
        #expect(errCoord.dictationError == ZDRVoiceDictationError.onDeviceRecognitionUnavailable.localizedDescription)

        let cancelErrEngine = ScriptedVoiceDictationEngine { cont in
            cont.finish(throwing: ZDRVoiceDictationError.cancelled)
        }
        let cancelErrCoord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            voiceDictationEngine: cancelErrEngine,
            voiceLanguageOptionsProvider: { [ZDRVoiceLanguageOption(locale: Locale(identifier: "en-US"))] }
        )
        cancelErrCoord.toggleVoiceDictation()
        await cancelErrCoord.waitForDictationIdleForTesting()
        #expect(cancelErrCoord.dictationError == nil)
    }

    // MARK: - 3. Conversation Craft: Pin, Rename, Export Markdown & Per-Session Draft Persistence

    @Test("Pin, Rename, Export Markdown (secret-redacted), and Per-Session Drafts work end-to-end and persist across vault relaunch")
    @MainActor
    func conversationCraftPinRenameExportAndDrafts() async throws {
        // Backwards-compatible Codable on ConversationSession (missing isPinned defaults to false).
        let legacySessionJSON = """
        {
          "id": "session-legacy-1",
          "title": "Old Chat",
          "targetName": "ZDR Cloud",
          "targetIsHarness": false,
          "modelID": "deepseek-v4.1-flash",
          "createdAt": 1700000000,
          "updatedAt": 1700000100,
          "messages": []
        }
        """
        let decodedSession = try JSONDecoder().decode(ConversationSession.self, from: Data(legacySessionJSON.utf8))
        #expect(decodedSession.isPinned == false)

        // Backwards-compatible Codable on SessionSummaryView (missing is_pinned defaults to false; true decodes true).
        let pinnedSummaryJSON = """
        {"id":"s1","title":"Pinned","cwd":"/repo","model":"deepseek-v4.1-flash","is_pinned":true}
        """
        let decodedSummary = try JSONDecoder().decode(SessionSummaryView.self, from: Data(pinnedSummaryJSON.utf8))
        #expect(decodedSummary.isPinned == true)

        let keychain = InMemoryKeychainStorage()
        let activeSecretKey = "zdr_live_secret_token_99887766554433221100"
        try keychain.save(
            Data(activeSecretKey.utf8),
            service: ZDRKeychainService.cloudCredentials,
            account: "zdr-cloud-api-key"
        )

        let suiteName = "sh.zdr.tests.b6.craft.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let vaultDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-b6-craft-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: vaultDir)
        }

        let coord = HarnessCoordinator(
            keychain: keychain,
            userDefaults: defaults,
            vaultDirectoryURL: vaultDir
        )
        await coord.syncVaultMode()

        let now = Date()
        let s1 = ConversationSession(
            id: "session-a",
            title: "Alpha Session",
            targetName: "ZDR Cloud",
            modelID: ZDRModelCatalog.defaultModelID,
            createdAt: now.addingTimeInterval(-300),
            updatedAt: now.addingTimeInterval(-300),
            messages: [
                ChatMessage(
                    role: .user,
                    text: "Check key \(activeSecretKey) and sk-abcdefghijklmnopqrstuvwxyz1234",
                    attachments: ["Config.swift"],
                    attachedPhotos: [AttachedPhotoItem(filename: "shot.jpg", jpegData: Data([0xFF, 0xD8, 0xFF]))]
                ),
                ChatMessage(
                    role: .assistant,
                    text: "Never commit keys.\n\n```swift\nlet ok = true\n```",
                    generatedImages: [GeneratedImageItem(prompt: "Glass cabin", style: .sketch)],
                    modelID: ZDRModelCatalog.defaultModelID
                ),
                ChatMessage(role: .notice, text: "Internal operational notice", noticeTitle: "Notice")
            ]
        )
        let s2 = ConversationSession(
            id: "session-b",
            title: "Beta Session",
            targetName: "ZDR Cloud",
            modelID: "glm-5.3",
            createdAt: now.addingTimeInterval(-200),
            updatedAt: now.addingTimeInterval(-200),
            messages: [ChatMessage(role: .user, text: "Beta prompt")]
        )
        let s3 = ConversationSession(
            id: "session-c",
            title: "Gamma Session",
            targetName: "ZDR Cloud",
            modelID: "deepseek-dgx",
            createdAt: now.addingTimeInterval(-100),
            updatedAt: now.addingTimeInterval(-100),
            messages: [ChatMessage(role: .user, text: "Gamma prompt")]
        )
        coord.sessions = [s3, s2, s1]
        coord.activeSessionID = s3.id
        coord.messages = s3.messages

        // 1. Pinning sorts pinned sessions strictly first while preserving recency within pinned & unpinned groups.
        await coord.togglePinSession(id: "session-a")
        #expect(coord.sessions.map(\.id) == ["session-a", "session-c", "session-b"])
        #expect(coord.sessions[0].isPinned == true)

        await coord.togglePinSession(id: "session-b")
        // Both session-b (updated -200) and session-a (updated -300) are pinned -> session-b sorts before session-a.
        #expect(coord.sessions.map(\.id) == ["session-b", "session-a", "session-c"])

        // Unpinning returns session-b cleanly to its chronological position in the unpinned group.
        await coord.togglePinSession(id: "session-b")
        #expect(coord.sessions.map(\.id) == ["session-a", "session-c", "session-b"])

        // 2. Rename trims whitespace, ignores blank titles, and persists immediately to encrypted vault.
        await coord.renameSession(id: "session-a", title: "   \n  ")
        #expect(coord.sessions.first(where: { $0.id == "session-a" })?.title == "Alpha Session")
        await coord.renameSession(id: "session-a", title: "   Pinned Architecture Notes  \n ")
        #expect(coord.sessions.first(where: { $0.id == "session-a" })?.title == "Pinned Architecture Notes")

        // Verify relaunch from encrypted vault preserves isPinned, renamed title, and pinned-first ordering!
        await coord.togglePinSession(id: "session-b") // persist s2 as pinned, then unpin so s2 is also saved to vault
        await coord.togglePinSession(id: "session-b")
        let relaunched = HarnessCoordinator(
            keychain: keychain,
            userDefaults: defaults,
            vaultDirectoryURL: vaultDir
        )
        await relaunched.bootstrap()
        relaunched.shutdownDiscovery()
        let restoredA = try #require(relaunched.sessions.first(where: { $0.id == "session-a" }))
        #expect(restoredA.isPinned == true)
        #expect(restoredA.title == "Pinned Architecture Notes")
        #expect(relaunched.sessions.first?.id == "session-a")

        // 3. Export Markdown produces readable transcript with code blocks and ZERO leaked secrets/API keys.
        let md = coord.exportSessionMarkdown(id: "session-a")
        #expect(md.contains("# Pinned Architecture Notes"))
        #expect(md.contains("## You"))
        #expect(md.contains("## Assistant (DeepSeek V4.1 Flash)"))
        #expect(md.contains("```swift\nlet ok = true\n```"))
        #expect(md.contains("`Config.swift`"))
        #expect(md.contains("[1 attached photo]"))
        #expect(md.contains("[Generated picture (Sketch): Glass cabin]"))
        #expect(!md.contains("Internal operational notice"))
        #expect(!md.contains(activeSecretKey))
        #expect(!md.contains("sk-abcdefghijklmnopqrstuvwxyz1234"))
        #expect(md.contains("[REDACTED:"))
        #expect(coord.exportSessionMarkdown(id: "nonexistent-session") == "")

        // Also export active session directly.
        let activeMD = coord.exportSessionMarkdown(id: coord.activeSessionID)
        #expect(activeMD.contains("# Gamma Session"))
        #expect(activeMD.contains("Gamma prompt"))

        // 4. Per-session unsent draft preservation across switching + clearing on Burn!
        coord.openSession(s1)
        coord.composerDraft = "Half-typed draft for Alpha"
        #expect(coord.draftsBySessionID["session-a"] == "Half-typed draft for Alpha")

        coord.openSession(s2)
        #expect(coord.composerDraft == "")
        coord.composerDraft = "Half-typed draft for Beta"
        #expect(coord.draftsBySessionID["session-b"] == "Half-typed draft for Beta")

        coord.openSession(s1)
        #expect(coord.composerDraft == "Half-typed draft for Alpha")

        coord.startNewSession()
        #expect(coord.composerDraft == "")
        #expect(coord.draftsBySessionID["session-a"] == "Half-typed draft for Alpha")
        #expect(coord.draftsBySessionID["session-b"] == "Half-typed draft for Beta")

        // Burning one session removes ONLY its draft.
        await coord.burnSession(id: "session-a")
        #expect(coord.draftsBySessionID["session-a"] == nil)
        #expect(coord.draftsBySessionID["session-b"] == "Half-typed draft for Beta")

        // Burn all clears EVERY draft and dictation state.
        await coord.burnAllSessions()
        #expect(coord.draftsBySessionID.isEmpty)
        #expect(coord.composerDraft == "")
        #expect(coord.dictationError == nil)
    }
}
