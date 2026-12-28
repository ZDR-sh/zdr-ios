import AVFoundation
import Foundation
import Speech
import Testing
import UserNotifications
import ZDRCrypto
@testable import ZDRProtocol

// MARK: - Deterministic Test Doubles for Build 16

private final class B16LockedBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ initial: T) {
        self.value = initial
    }

    func get() -> T {
        lock.withLock { value }
    }

    func set(_ newValue: T) {
        lock.withLock { value = newValue }
    }

    func modify(_ body: (inout T) -> Void) {
        lock.withLock { body(&value) }
    }
}

private final class B16AudioSessionController: VoiceAudioSessionControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var activateCount = 0
    private var deactivateCount = 0

    func activateForDictation() throws {
        lock.withLock { activateCount += 1 }
    }

    func deactivateAfterDictation() {
        lock.withLock { deactivateCount += 1 }
    }

    var counts: (activate: Int, deactivate: Int) {
        lock.withLock { (activateCount, deactivateCount) }
    }
}

private final class B16CaptureHandle: VoiceActiveCaptureHandle, @unchecked Sendable {
    private let lock = NSLock()
    private var stopCount = 0
    private var cancelCount = 0

    func stopAudioAndEndInput() { lock.withLock { stopCount += 1 } }
    func cancelRecognitionTask() { lock.withLock { cancelCount += 1 } }
    var counts: (stop: Int, cancel: Int) { lock.withLock { (stopCount, cancelCount) } }
}

private final class B16TimedCaptureDriver: VoiceSpeechCaptureDriver, @unchecked Sendable {
    private let lock = NSLock()
    var available: Bool = true
    var errorsByAttempt: [Int: Error] = [:]
    private(set) var startCount: Int = 0
    private(set) var handles: [B16CaptureHandle] = []
    private(set) var lastTimedUpdate: (@Sendable (String?, Bool, TimeInterval?, TimeInterval?, Error?) -> Void)?
    private(set) var recordedLocales: [Locale] = []

    func isOnDeviceAvailable(locale: Locale) -> Bool {
        _ = locale
        return lock.withLock { available }
    }

    func startHardwareCapture(
        locale: Locale,
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer, SFSpeechAudioBufferRecognitionRequest) -> Void,
        onUpdate: @escaping @Sendable (String?, Bool, Error?) -> Void
    ) throws -> any VoiceActiveCaptureHandle {
        try startHardwareCapture(
            locale: locale,
            onBuffer: onBuffer,
            onTimedUpdate: { transcript, isFinal, _, _, error in
                onUpdate(transcript, isFinal, error)
            }
        )
    }

    func startHardwareCapture(
        locale: Locale,
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer, SFSpeechAudioBufferRecognitionRequest) -> Void,
        onTimedUpdate: @escaping @Sendable (String?, Bool, TimeInterval?, TimeInterval?, Error?) -> Void
    ) throws -> any VoiceActiveCaptureHandle {
        _ = onBuffer
        let (attempt, err) = lock.withLock { () -> (Int, Error?) in
            startCount += 1
            recordedLocales.append(locale)
            lastTimedUpdate = onTimedUpdate
            return (startCount, errorsByAttempt[startCount])
        }
        _ = attempt
        if let err { throw err }
        let handle = B16CaptureHandle()
        lock.withLock { handles.append(handle) }
        return handle
    }

    func snapshot() -> (starts: Int, handles: [B16CaptureHandle], locales: [Locale]) {
        lock.withLock { (startCount, handles, recordedLocales) }
    }

    func emit(
        transcript: String?,
        isFinal: Bool,
        startTime: TimeInterval? = nil,
        endTime: TimeInterval? = nil,
        error: Error? = nil
    ) {
        let hook = lock.withLock { lastTimedUpdate }
        hook?(transcript, isFinal, startTime, endTime, error)
    }
}

private final class B16FlushableVoiceBackend: VoiceDictationBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var callbacks: VoiceDictationCallbacks?
    var finalOnFinishAudio: String?
    var emitFinishedOnFinishAudio: Bool = true
    var startCalls: Int = 0
    var finishAudioCalls: Int = 0
    var tearDownCalls: Int = 0

    func isOnDeviceAvailable(locale: Locale) -> Bool { true }
    func requestSpeechAuthorization() async -> Bool { true }
    func requestMicrophoneAuthorization() async -> Bool { true }

    func startCapture(locale: Locale, callbacks: VoiceDictationCallbacks) async throws {
        _ = locale
        lock.withLock {
            self.callbacks = callbacks
            self.startCalls += 1
        }
        callbacks.onStarted()
    }

    var hasStarted: Bool {
        lock.withLock { startCalls > 0 }
    }

    func finishAudioInput() async {
        let (cbs, trailing, shouldFinish) = lock.withLock { () -> (VoiceDictationCallbacks?, String?, Bool) in
            finishAudioCalls += 1
            return (callbacks, finalOnFinishAudio, emitFinishedOnFinishAudio)
        }
        if let trailing {
            cbs?.onFinal(trailing)
        }
        if shouldFinish {
            cbs?.onFinished()
        }
    }

    func tearDownCapture() async {
        lock.withLock {
            tearDownCalls += 1
            callbacks = nil
        }
    }

    func emitPartial(_ text: String) {
        lock.withLock { callbacks }?.onPartial(text)
    }

    func counts() -> (finish: Int, tearDown: Int) {
        lock.withLock { (finishAudioCalls, tearDownCalls) }
    }
}

private final class B16LocaleRecordingVoiceEngine: ZDRVoiceDictationEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedLocales: [Locale] = []
    private var activeSessionID: UInt64 = 0
    private var activeContinuation: AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation?
    private var lastEmittedPartial: String = ""
    private var stopHandler: (@Sendable (String, AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation?) -> Void)?
    private var stopCount = 0
    private var cancelCount = 0

    var isOnDeviceRecognitionAvailable: Bool { true }

    init(
        stopHandler: (@Sendable (String, AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation?) -> Void)? = nil
    ) {
        self.stopHandler = stopHandler
    }

    func startDictation(locale: Locale) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        AsyncThrowingStream { continuation in
            let prev: AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation? = lock.withLock {
                let old = activeContinuation
                activeSessionID &+= 1
                recordedLocales.append(locale)
                activeContinuation = continuation
                lastEmittedPartial = ""
                return old
            }
            prev?.finish()
            continuation.yield(.started)
        }
    }

    func emit(_ event: ZDRVoiceDictationEvent) {
        let cont: AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation? = lock.withLock {
            if case .partialTranscript(let text) = event {
                lastEmittedPartial = text
            }
            return activeContinuation
        }
        cont?.yield(event)
    }

    func finishCurrent(throwing error: Error? = nil) {
        let cont = lock.withLock { () -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation? in
            let current = activeContinuation
            activeContinuation = nil
            return current
        }
        if let error {
            cont?.finish(throwing: error)
        } else {
            cont?.finish()
        }
    }

    func stopDictation() async {
        let (partial, cont, handler) = lock.withLock {
            () -> (
                String,
                AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation?,
                (@Sendable (String, AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation?) -> Void)?
            ) in
            stopCount += 1
            return (lastEmittedPartial, activeContinuation, stopHandler)
        }
        handler?(partial, cont)
    }

    func cancelDictation() async {
        lock.withLock {
            cancelCount += 1
        }
    }

    func snapshot() -> (locales: [Locale], stops: Int, cancels: Int) {
        lock.withLock { (recordedLocales, stopCount, cancelCount) }
    }
}

private final class B16MockNotificationCenterClient: ZDRUserNotificationCenterClient, @unchecked Sendable {
    private let lock = NSLock()
    var status: ZDRNotificationAuthorizationState
    var grantResult: Bool
    var throwOnRequest: Bool = false
    private(set) var addedRequests: [UNNotificationRequest] = []
    private(set) var registeredCategoryIDs: Set<String> = []
    private(set) var registerCalls: Int = 0
    private(set) var removedDelivered: Int = 0
    private(set) var removedPending: Int = 0

    init(status: ZDRNotificationAuthorizationState = .authorized, grantResult: Bool = true) {
        self.status = status
        self.grantResult = grantResult
    }

    func authorizationStatus() async -> ZDRNotificationAuthorizationState {
        lock.withLock { status }
    }

    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        _ = options
        let shouldThrow = lock.withLock { throwOnRequest }
        if shouldThrow {
            throw NSError(domain: "B16Test", code: 1)
        }
        return lock.withLock {
            status = grantResult ? .authorized : .denied
            return grantResult
        }
    }

    func add(_ request: UNNotificationRequest) async throws {
        lock.withLock { addedRequests.append(request) }
    }

    func setNotificationCategories(_ categories: Set<UNNotificationCategory>) {
        lock.withLock {
            registerCalls += 1
            registeredCategoryIDs = Set(categories.map(\.identifier))
        }
    }

    func removeAllDeliveredNotifications() {
        lock.withLock { removedDelivered += 1 }
    }

    func removeAllPendingNotificationRequests() {
        lock.withLock { removedPending += 1 }
    }

    func snapshot() -> (requests: [UNNotificationRequest], categories: Set<String>, registerCalls: Int, removedDelivered: Int, removedPending: Int) {
        lock.withLock { (addedRequests, registeredCategoryIDs, registerCalls, removedDelivered, removedPending) }
    }
}

private actor B16MockReleaseFetcher: ZDRAppReleaseFetching {
    var manifestToReturn: ZDRAppReleaseManifest?
    var errorToThrow: Error?
    private(set) var fetchCount: Int = 0

    init(manifest: ZDRAppReleaseManifest? = nil, error: Error? = nil) {
        self.manifestToReturn = manifest
        self.errorToThrow = error
    }

    func setManifest(_ manifest: ZDRAppReleaseManifest?) {
        self.manifestToReturn = manifest
    }

    func setError(_ error: Error?) {
        self.errorToThrow = error
    }

    func fetchReleaseManifest() async throws -> ZDRAppReleaseManifest? {
        fetchCount += 1
        if let errorToThrow {
            throw errorToThrow
        }
        return manifestToReturn
    }
}

private final class B16MockURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)] = [:]

    static func register(host: String, handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)) {
        lock.withLock { handlers[host] = handler }
    }

    static func unregister(host: String) {
        _ = lock.withLock { handlers.removeValue(forKey: host) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host,
              let handler = Self.lock.withLock({ Self.handlers[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        var hydratedRequest = request
        if hydratedRequest.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read > 0 {
                    data.append(buffer, count: read)
                } else {
                    break
                }
            }
            hydratedRequest.httpBody = data
        }
        do {
            let (response, data) = try handler(hydratedRequest)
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

private final class B16StubImageGenerator: ZDRImageGenerating, @unchecked Sendable {
    func generatePNG(prompt: String, style: ZDRImageStyle) async throws -> Data {
        _ = (prompt, style)
        return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }
}

private actor B16MockHostedAgentTransport: HostedAgentTransport {
    var home: HostedAgentHome
    var transitions: [HostedAgentTransition]
    var failNextFetchHome: Bool = false
    var fetchHomeCalls: Int = 0
    var decideApprovalCalls: Int = 0
    var decideApprovalDelayNs: UInt64 = 0

    init(home: HostedAgentHome, transitions: [HostedAgentTransition] = []) {
        self.home = home
        self.transitions = transitions
    }

    func setHome(_ home: HostedAgentHome) { self.home = home }
    func setFailNextFetchHome(_ fail: Bool) { self.failNextFetchHome = fail }
    func setDecideDelay(_ ns: UInt64) { self.decideApprovalDelayNs = ns }

    func fetchHome() async throws -> HostedAgentHome {
        fetchHomeCalls += 1
        if failNextFetchHome {
            failNextFetchHome = false
            throw HostedAgentError(kind: .offline)
        }
        return home
    }

    func createAgent(name: String, purpose: String) async throws -> HostedAgentHome { home }

    func bindConversation(agentID: String) async throws -> HostedAgentConversation {
        HostedAgentConversation(conversationID: "conv-b16")
    }

    func fetchRuns(agentID: String) async throws -> HostedAgentRunList {
        HostedAgentRunList(runs: [], nextBefore: nil)
    }

    func fetchTransitions(agentID: String) async throws -> [HostedAgentTransition] {
        transitions
    }

    func fetchMessages(conversationID: String, after sequence: Int?) async throws -> HostedAgentMessagePage {
        HostedAgentMessagePage(messages: [], hasMore: false)
    }

    func decideApproval(
        agentID: String,
        approvalID: String,
        decision: HostedAgentApprovalDecision
    ) async throws -> HostedAgentApproval {
        decideApprovalCalls += 1
        if decideApprovalDelayNs > 0 {
            try? await Task.sleep(nanoseconds: decideApprovalDelayNs)
        }
        return HostedAgentApproval(id: approvalID, state: decision == .deny ? .denied : .approved)
    }

    func setPaused(agentID: String, paused: Bool) async throws -> HostedAgentState {
        paused ? .paused : .ready
    }

    func rebuild(agentID: String, note: String) async throws -> HostedAgentHome { home }
    func deleteAgent(agentID: String) async throws { home.agent = nil }

    func turn(
        agentID: String,
        conversationID: String,
        model: String,
        turnID: String,
        text: String
    ) async -> HostedAgentTurnStream {
        let (stream, cont) = AsyncThrowingStream<HostedAgentTurnEvent, Error>.makeStream()
        cont.yield(.text("Hosted reply to \(text)"))
        cont.yield(.done)
        cont.finish()
        return HostedAgentTurnStream(events: stream) { cont.finish() }
    }
}

// MARK: - Build 16 Test Suite

@Suite("Build 16: Multilingual Pause-Safe Voice, Local Notifications, App Release Policy & P0/P1 Fixes")
struct Build16VoiceNotificationsReleaseAndFixesTests {

    // MARK: - Part 1: Voice Transcript Accumulator, Multilingual Catalog, Auto-Continue & Flush

    @Test("ZDRVoiceTranscriptAccumulator prevents pause wipes across empty partials, timestamp resets, silence gaps, text-shape resets, and empty finals")
    func transcriptAccumulatorPauseSafety() {
        var acc = ZDRVoiceTranscriptAccumulator(baseDraft: "Notes:")
        #expect(acc.composedText == "Notes:")

        // 1. Normal live expansion + trailing revision + punctuation update (no duplication)
        #expect(acc.applyPartial("Hello", segmentStartTime: 0.1, segmentEndTime: 0.4) == "Notes: Hello")
        #expect(acc.applyPartial("Hello world", segmentStartTime: 0.1, segmentEndTime: 0.9) == "Notes: Hello world")
        #expect(acc.applyPartial("Hello, world!", segmentStartTime: 0.1, segmentEndTime: 1.0) == "Notes: Hello, world!")

        // 2. Empty/whitespace partial NEVER wipes; commits current segment and appends next utterance!
        #expect(acc.applyPartial("   \n ") == "Notes: Hello, world!")
        #expect(acc.committedSegments == ["Hello, world!"])
        #expect(acc.currentUtterance.isEmpty)
        #expect(acc.applyPartial("Second sentence", segmentStartTime: 0.1, segmentEndTime: 0.8) == "Notes: Hello, world! Second sentence")

        // 3. Timestamp backward reset commits previous utterance even if text starts fresh
        #expect(acc.applyPartial("After reset", segmentStartTime: 0.0, segmentEndTime: 0.6) == "Notes: Hello, world! Second sentence After reset")
        #expect(acc.committedSegments == ["Hello, world!", "Second sentence"])

        // 4. Silence gap (>= prevEnd + 0.8 when prevEnd > 0.25) with non-matching prefix commits first
        #expect(acc.applyPartial("Third thought", segmentStartTime: 2.0, segmentEndTime: 2.7) == "Notes: Hello, world! Second sentence After reset Third thought")

        // 5. Continuation with same prefix across gap does NOT duplicate
        #expect(acc.applyPartial("Third thought expanded", segmentStartTime: 3.6, segmentEndTime: 4.1) == "Notes: Hello, world! Second sentence After reset Third thought expanded")

        // 6. Text-shape reset without timestamps: shorter unrelated phrase after >= 2 words
        var shapeAcc = ZDRVoiceTranscriptAccumulator()
        #expect(shapeAcc.applyPartial("Check the build logs") == "Check the build logs")
        #expect(shapeAcc.applyPartial("Now") == "Check the build logs Now")
        #expect(shapeAcc.committedSegments == ["Check the build logs"])

        // 7. Text-shape reset without timestamps: >= 3 words with equal/longer unrelated phrase
        var shapeLongAcc = ZDRVoiceTranscriptAccumulator()
        #expect(shapeLongAcc.applyPartial("Open the settings panel") == "Open the settings panel")
        #expect(shapeLongAcc.applyPartial("Deploy the latest release now") == "Open the settings panel Deploy the latest release now")

        // 8. Single-word refinement does NOT falsely reset
        var singleWordAcc = ZDRVoiceTranscriptAccumulator()
        #expect(singleWordAcc.applyPartial("their") == "their")
        #expect(singleWordAcc.applyPartial("there") == "there")
        #expect(singleWordAcc.committedSegments.isEmpty)

        // 9. Empty final NEVER discards last partial!
        var emptyFinalAcc = ZDRVoiceTranscriptAccumulator(baseDraft: "Prefix")
        #expect(emptyFinalAcc.applyPartial("keep these words") == "Prefix keep these words")
        #expect(emptyFinalAcc.applyFinal("   ") == "Prefix keep these words")
        #expect(emptyFinalAcc.committedSegments == ["keep these words"])
        #expect(emptyFinalAcc.currentUtterance.isEmpty)

        // 10. Final with post-pause reset preserves BOTH currentUtterance and new final text!
        var finalResetAcc = ZDRVoiceTranscriptAccumulator()
        #expect(finalResetAcc.applyPartial("First full thought here") == "First full thought here")
        #expect(finalResetAcc.applyFinal("Done") == "First full thought here Done")
        #expect(finalResetAcc.committedSegments == ["First full thought here", "Done"])

        // 11. discardAndRestoreBase restores baseDraft cleanly
        #expect(emptyFinalAcc.discardAndRestoreBase() == "Prefix")
        #expect(emptyFinalAcc.committedSegments.isEmpty)
        #expect(emptyFinalAcc.currentUtterance.isEmpty)
        #expect(emptyFinalAcc.applyPartial("   ") == "Prefix")
    }

    @Test("Multilingual speech catalog resolves keyboard auto-detect, regional variants like en_IT, fixed selections, badges, and fallback options")
    func multilingualVoiceCatalogResolution() {
        // Storage round-trip
        #expect(ZDRVoiceLanguageSelection(rawStorageValue: nil) == .automatic)
        #expect(ZDRVoiceLanguageSelection(rawStorageValue: "") == .automatic)
        #expect(ZDRVoiceLanguageSelection(rawStorageValue: "auto") == .automatic)
        #expect(ZDRVoiceLanguageSelection(rawStorageValue: "AUTOMATIC") == .automatic)
        #expect(ZDRVoiceLanguageSelection(rawStorageValue: "it_IT") == .fixed("it-IT"))
        #expect(ZDRVoiceLanguageSelection.automatic.rawStorageValue == "auto")
        #expect(ZDRVoiceLanguageSelection.fixed("en_US").rawStorageValue == "en-US")
        #expect(ZDRVoiceLanguageSelection.fixed("   ").rawStorageValue == "auto")

        // Available options with injected locales + deduplication + fallback when none available
        let supported: Set<Locale> = [
            Locale(identifier: "en-US"),
            Locale(identifier: "en_US"),
            Locale(identifier: "en-GB"),
            Locale(identifier: "it-IT"),
            Locale(identifier: "fr-FR"),
            Locale(identifier: "zh-CN"),
            Locale(identifier: "zh-TW")
        ]
        let options = ZDRVoiceLanguageCatalog.availableOnDeviceOptions(
            supportedLocales: supported,
            onDeviceCheck: { $0.identifier != "fr-FR" }
        )
        #expect(options.contains(where: { $0.id == "it-IT" && $0.shortCode == "IT" }))
        #expect(options.contains(where: { $0.id == "en-US" && $0.shortCode == "EN" }))
        #expect(!options.contains(where: { $0.id == "fr-FR" }))
        #expect(options.first(where: { $0.id == "it-IT" })?.locale == Locale(identifier: "it-IT"))

        let fallbackOptions = ZDRVoiceLanguageCatalog.availableOnDeviceOptions(
            supportedLocales: [],
            onDeviceCheck: { _ in false }
        )
        #expect(fallbackOptions.count == ZDRVoiceLanguageCatalog.curatedFallbackIdentifiers.count)
        _ = ZDRVoiceLanguageCatalog.availableOnDeviceOptions()

        // Automatic resolution: keyboard wins over system preferred languages
        let kbdResolved = ZDRVoiceLanguageCatalog.resolveEffectiveLocale(
            selection: .automatic,
            keyboardLanguage: "it-IT",
            preferredLanguages: ["en-US"],
            supportedLocales: supported
        )
        #expect(ZDRVoiceLanguageCatalog.canonicalBCP47(kbdResolved.identifier) == "it-IT")

        // Ignores emoji/dictation keyboard identifiers and normalizes en_IT -> en-US!
        let enITResolved = ZDRVoiceLanguageCatalog.resolveEffectiveLocale(
            selection: .automatic,
            keyboardLanguage: "emoji",
            preferredLanguages: ["en_IT"],
            supportedLocales: supported
        )
        #expect(ZDRVoiceLanguageCatalog.canonicalBCP47(enITResolved.identifier) == "en-US")

        // Fixed language resolution: bare code "it" -> "it-IT", unknown "xx-YY" -> Locale("xx-YY"), blank -> auto
        let fixedBare = ZDRVoiceLanguageCatalog.resolveEffectiveLocale(
            selection: .fixed("it"),
            supportedLocales: supported
        )
        #expect(ZDRVoiceLanguageCatalog.canonicalBCP47(fixedBare.identifier) == "it-IT")

        let fixedScript = ZDRVoiceLanguageCatalog.resolveEffectiveLocale(
            selection: .fixed("zh-Hant"),
            supportedLocales: supported
        )
        #expect(ZDRVoiceLanguageCatalog.languageCode(for: fixedScript) == "ZH")

        let fixedUnknown = ZDRVoiceLanguageCatalog.resolveEffectiveLocale(
            selection: .fixed("sv-SE"),
            supportedLocales: supported
        )
        #expect(ZDRVoiceLanguageCatalog.canonicalBCP47(fixedUnknown.identifier) == "sv-SE")

        let fixedBlank = ZDRVoiceLanguageCatalog.resolveEffectiveLocale(
            selection: .fixed("   "),
            keyboardLanguage: "it-IT",
            preferredLanguages: ["en-US"],
            supportedLocales: supported
        )
        #expect(ZDRVoiceLanguageCatalog.canonicalBCP47(fixedBlank.identifier) == "it-IT")

        // Fallback when nothing matches supported locales
        let unmatchedFallback = ZDRVoiceLanguageCatalog.resolveEffectiveLocale(
            selection: .automatic,
            keyboardLanguage: "dictation",
            preferredLanguages: ["sv-SE"],
            supportedLocales: [Locale(identifier: "ja-JP")]
        )
        #expect(ZDRVoiceLanguageCatalog.canonicalBCP47(unmatchedFallback.identifier) == "ja-JP")

        // Badge labels
        #expect(ZDRVoiceLanguageCatalog.shortBadgeLabel(for: .automatic, effectiveLocale: Locale(identifier: "it-IT")) == "Auto · IT")
        #expect(ZDRVoiceLanguageCatalog.shortBadgeLabel(for: .fixed("en-US"), effectiveLocale: Locale(identifier: "en-US")) == "EN")
        #expect(ZDRVoiceLanguageCatalog.languageCode(for: Locale(identifier: "")) == "EN")
        _ = ZDRVoiceLanguageCatalog.resolveEffectiveLocale(selection: .automatic, keyboardLanguage: nil, preferredLanguages: ["en-US"], supportedLocales: nil)

        // Request config sets taskHint = .dictation and copy hygiene removes "iPhone"
        let speechReq = SFSpeechAudioBufferRecognitionRequest()
        ZDRVoiceDictationHelpers.configureOnDeviceRequest(speechReq)
        #expect(speechReq.requiresOnDeviceRecognition == true)
        #expect(speechReq.shouldReportPartialResults == true)
        #expect(speechReq.addsPunctuation == true)
        #expect(speechReq.taskHint == .dictation)

        let allErrors: [ZDRVoiceDictationError] = [
            .speechPermissionDenied,
            .microphonePermissionDenied,
            .onDeviceRecognitionUnavailable,
            .audioSessionFailed,
            .recognitionFailed("Error"),
            .cancelled
        ]
        for err in allErrors {
            let desc = err.errorDescription ?? ""
            #expect(!desc.lowercased().contains("iphone"), "Hardware reference 'iPhone' leaked in: \(desc)")
        }
        #expect(ZDRVoiceDictationError.speechPermissionDenied.requiresSettingsPermission == true)
        #expect(ZDRVoiceDictationError.microphonePermissionDenied.requiresSettingsPermission == true)
        #expect(ZDRVoiceDictationError.onDeviceRecognitionUnavailable.requiresSettingsPermission == false)
        #expect(ZDRVoiceDictationError.audioSessionFailed.requiresSettingsPermission == false)
        #expect(ZDRVoiceDictationError.recognitionFailed("x").requiresSettingsPermission == false)
        #expect(ZDRVoiceDictationError.cancelled.requiresSettingsPermission == false)
    }

    @Test("AppleSpeechVoiceDictationBackend auto-continues across silence pauses, handles audio interruptions, and OnDeviceVoiceDictationEngine flushes trailing words on stop")
    func backendAutoContinueInterruptionsAndStopFlush() async throws {
        // 1. Multi-segment auto-restart on silence-pause isFinal!
        let audioCtrl = B16AudioSessionController()
        let driver = B16TimedCaptureDriver()
        let customNC = NotificationCenter()
        let backend = AppleSpeechVoiceDictationBackend(
            audioSessionController: audioCtrl,
            captureDriver: driver,
            autoRestartOnFinal: true,
            notificationCenter: customNC
        )

        let partials = B16LockedBox<[String]>([])
        let finals = B16LockedBox<[String]>([])
        let finishedCount = B16LockedBox(0)
        let errors = B16LockedBox<[ZDRVoiceDictationError]>([])

        let callbacks = VoiceDictationCallbacks(
            onStarted: {},
            onAudioLevel: { _ in },
            onPartial: { text in partials.modify { $0.append(text) } },
            onFinal: { text in finals.modify { $0.append(text) } },
            onError: { err in errors.modify { $0.append(err) } },
            onFinished: { finishedCount.modify { $0 += 1 } }
        )

        try await backend.startCapture(locale: Locale(identifier: "it-IT"), callbacks: callbacks)
        #expect(driver.snapshot().starts == 1)

        // Segment 1 with silent timestamp gap reset -> cumulative partial!
        driver.emit(transcript: "Prima frase", isFinal: false, startTime: 0.1, endTime: 0.8)
        driver.emit(transcript: "seconda parte", isFinal: false, startTime: 2.0, endTime: 2.9)
        #expect(partials.get().last == "Prima frase seconda parte")

        // Silence-pause isFinal -> emits onFinal AND auto-restarts handle #2 without deactivating audio session!
        driver.emit(transcript: "seconda parte.", isFinal: true, startTime: 2.0, endTime: 3.0)
        let restartDeadline = Date().addingTimeInterval(2.0)
        while driver.snapshot().starts < 2 && Date() < restartDeadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(driver.snapshot().starts == 2)
        #expect(finals.get() == ["Prima frase seconda parte."])
        #expect(finishedCount.get() == 0) // Stream stayed open!
        #expect(audioCtrl.counts.deactivate == 0) // Audio session stayed active!

        // Segment 2 partial -> user stops (`finishAudioInput`) -> isFinal finishes stream cleanly!
        driver.emit(transcript: "Terza frase", isFinal: false, startTime: 0.1, endTime: 0.6)
        #expect(partials.get().last == "Terza frase")
        await backend.finishAudioInput()
        driver.emit(transcript: "Terza frase finale.", isFinal: true, startTime: 0.1, endTime: 0.8)
        let finishDeadline = Date().addingTimeInterval(2.0)
        while finishedCount.get() < 1 && Date() < finishDeadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(finals.get() == ["Prima frase seconda parte.", "Terza frase finale."])
        #expect(finishedCount.get() == 1)
        await backend.tearDownCapture()

        // 2. Audio session interruption (.began) commits pending partial text and ends cleanly without crashing!
        let intFinals = B16LockedBox<[String]>([])
        let intFinished = B16LockedBox(0)
        let intCbs = VoiceDictationCallbacks(
            onStarted: {},
            onAudioLevel: { _ in },
            onPartial: { _ in },
            onFinal: { text in intFinals.modify { $0.append(text) } },
            onError: { _ in },
            onFinished: { intFinished.modify { $0 += 1 } }
        )
        try await backend.startCapture(locale: Locale(identifier: "en-US"), callbacks: intCbs)
        driver.emit(transcript: "Interrupted thought", isFinal: false, startTime: 0.1, endTime: 0.7)
        // `.ended` is safely ignored
        customNC.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue]
        )
        #expect(intFinished.get() == 0)
        // `.began` commits partial and finishes!
        customNC.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]
        )
        #expect(intFinals.get() == ["Interrupted thought"])
        #expect(intFinished.get() == 1)

        // 3. Auto-restart failure surfaces non-cancelled error cleanly, and error with uncommitted partial commits partial first!
        let errDriver = B16TimedCaptureDriver()
        errDriver.errorsByAttempt[2] = ZDRVoiceDictationError.audioSessionFailed
        let errBackend = AppleSpeechVoiceDictationBackend(
            audioSessionController: B16AudioSessionController(),
            captureDriver: errDriver,
            autoRestartOnFinal: true
        )
        let restartErrors = B16LockedBox<[ZDRVoiceDictationError]>([])
        try await errBackend.startCapture(
            locale: Locale(identifier: "en-US"),
            callbacks: VoiceDictationCallbacks(
                onStarted: {}, onAudioLevel: { _ in }, onPartial: { _ in }, onFinal: { _ in },
                onError: { e in restartErrors.modify { $0.append(e) } },
                onFinished: {}
            )
        )
        errDriver.emit(transcript: "Segment one", isFinal: true)
        let errDeadline = Date().addingTimeInterval(2.0)
        while restartErrors.get().isEmpty && Date() < errDeadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(restartErrors.get() == [.audioSessionFailed])

        // Error while uncommitted partial exists flushes partial via onFinal before surfacing error;
        // CancellationError on auto-restart finishes cleanly!
        let cancelRestartDriver = B16TimedCaptureDriver()
        cancelRestartDriver.errorsByAttempt[2] = CancellationError()
        let cancelRestartBackend = AppleSpeechVoiceDictationBackend(
            audioSessionController: B16AudioSessionController(),
            captureDriver: cancelRestartDriver,
            autoRestartOnFinal: true
        )
        let crFinished = B16LockedBox(0)
        let crFinals = B16LockedBox<[String]>([])
        let crCbs = VoiceDictationCallbacks(
            onStarted: {}, onAudioLevel: { _ in }, onPartial: { _ in },
            onFinal: { t in crFinals.modify { $0.append(t) } },
            onError: { _ in },
            onFinished: { crFinished.modify { $0 += 1 } }
        )
        try await cancelRestartBackend.startCapture(locale: Locale(identifier: "en-US"), callbacks: crCbs)
        cancelRestartDriver.emit(transcript: "Before cancel restart", isFinal: true)
        let crDeadline = Date().addingTimeInterval(2.0)
        while crFinished.get() < 1 && Date() < crDeadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(crFinals.get() == ["Before cancel restart"])
        #expect(crFinished.get() == 1)

        // Uncommitted partial followed by error flushes partial via onFinal first
        let errFlushDriver = B16TimedCaptureDriver()
        let errFlushBackend = AppleSpeechVoiceDictationBackend(
            audioSessionController: B16AudioSessionController(),
            captureDriver: errFlushDriver,
            autoRestartOnFinal: false
        )
        let efFinals = B16LockedBox<[String]>([])
        let efErrors = B16LockedBox<[ZDRVoiceDictationError]>([])
        try await errFlushBackend.startCapture(
            locale: Locale(identifier: "en-US"),
            callbacks: VoiceDictationCallbacks(
                onStarted: {}, onAudioLevel: { _ in }, onPartial: { _ in },
                onFinal: { t in efFinals.modify { $0.append(t) } },
                onError: { e in efErrors.modify { $0.append(e) } },
                onFinished: {}
            )
        )
        errFlushDriver.emit(transcript: "Saved before error", isFinal: false)
        errFlushDriver.emit(transcript: nil, isFinal: false, error: ZDRVoiceDictationError.audioSessionFailed)
        #expect(efFinals.get() == ["Saved before error"])
        #expect(efErrors.get() == [.audioSessionFailed])
        // Stale generation interruption is a safe no-op
        errFlushBackend.handleAudioSessionInterruption(typeRawValue: AVAudioSession.InterruptionType.began.rawValue, generation: 999_999)

        // 4. OnDeviceVoiceDictationEngine.stopDictation() flushes trailing final word BEFORE finishing!
        let flushBackend = B16FlushableVoiceBackend()
        flushBackend.finalOnFinishAudio = "Ship this build right now"
        flushBackend.emitFinishedOnFinishAudio = true
        let engine = OnDeviceVoiceDictationEngine(backend: flushBackend, stopFlushTimeoutNanoseconds: 350_000_000)
        let stream = engine.startDictation(locale: Locale(identifier: "en-US"))
        let collector = Task<[ZDRVoiceDictationEvent], Error> {
            var collected: [ZDRVoiceDictationEvent] = []
            for try await ev in stream { collected.append(ev) }
            return collected
        }
        let flushStartDeadline = Date().addingTimeInterval(5.0)
        while !flushBackend.hasStarted && Date() < flushStartDeadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        flushBackend.emitPartial("Ship this build")
        await engine.stopDictation()
        let collected = try await collector.value
        #expect(collected.contains(.finalTranscript("Ship this build right now")))
        #expect(collected.last == .stopped)

        // 5. Timeout path when backend never sends onFinal on finishAudioInput still finishes cleanly
        let silentBackend = B16FlushableVoiceBackend()
        silentBackend.finalOnFinishAudio = nil
        silentBackend.emitFinishedOnFinishAudio = false
        let timeoutEngine = OnDeviceVoiceDictationEngine(backend: silentBackend, stopFlushTimeoutNanoseconds: 30_000_000)
        let tStream = timeoutEngine.startDictation(locale: Locale(identifier: "en-US"))
        let tCollector = Task<[ZDRVoiceDictationEvent], Error> {
            var items: [ZDRVoiceDictationEvent] = []
            for try await ev in tStream { items.append(ev) }
            return items
        }
        let silentStartDeadline = Date().addingTimeInterval(5.0)
        while !silentBackend.hasStarted && Date() < silentStartDeadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        await timeoutEngine.stopDictation()
        let tEvents = try await tCollector.value
        #expect(tEvents.last == .stopped)
        #expect(silentBackend.counts().tearDown >= 1)

        // 6. Cancel while stopDictation is awaiting stop flush wakes waiters cleanly
        let waitCancelBackend = B16FlushableVoiceBackend()
        waitCancelBackend.finalOnFinishAudio = nil
        waitCancelBackend.emitFinishedOnFinishAudio = false
        let waitCancelEngine = OnDeviceVoiceDictationEngine(backend: waitCancelBackend, stopFlushTimeoutNanoseconds: 500_000_000)
        let wcStream = waitCancelEngine.startDictation(locale: Locale(identifier: "en-US"))
        let wcCollector = Task<[ZDRVoiceDictationEvent], Error> {
            var items: [ZDRVoiceDictationEvent] = []
            for try await ev in wcStream { items.append(ev) }
            return items
        }
        let wcStartDeadline = Date().addingTimeInterval(5.0)
        while !waitCancelBackend.hasStarted && Date() < wcStartDeadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let stopTask = Task { await waitCancelEngine.stopDictation() }
        let wcFinishDeadline = Date().addingTimeInterval(5.0)
        while waitCancelBackend.counts().finish < 1 && Date() < wcFinishDeadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        await waitCancelEngine.cancelDictation()
        await stopTask.value
        _ = try await wcCollector.value
    }

    @Test("HarnessCoordinator wires multilingual dictation, mid-dictation language switch, pause/resume, cancel restore, background stop, and sendDictatedDraft")
    @MainActor
    func coordinatorMultilingualDictationLifecycle() async throws {
        let suite = "sh.zdr.b16.voice.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let voiceEngine = B16LocaleRecordingVoiceEngine { partial, cont in
            let flushed = partial.isEmpty ? "trailing word" : "\(partial) trailing word"
            cont?.yield(.finalTranscript(flushed))
            cont?.yield(.stopped)
            cont?.finish()
        }
        let supported: Set<Locale> = [Locale(identifier: "en-US"), Locale(identifier: "it-IT")]
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            voiceDictationEngine: voiceEngine,
            keyboardLanguageProvider: { "it-IT" },
            preferredLanguagesProvider: { ["en-US"] },
            supportedVoiceLocalesProvider: { supported },
            voiceLanguageOptionsProvider: {
                ZDRVoiceLanguageCatalog.availableOnDeviceOptions(supportedLocales: supported, onDeviceCheck: { _ in true })
            }
        )

        #expect(coord.availableVoiceLanguages.count == 2)
        coord.refreshAvailableVoiceLanguages()
        #expect(coord.voiceLanguageSelection == .automatic)
        #expect(ZDRVoiceLanguageCatalog.canonicalBCP47(coord.resolvedVoiceLocale.identifier) == "it-IT")
        #expect(coord.voiceLanguageBadgeLabel == "Auto · IT")

        func waitUntil(_ condition: @MainActor () -> Bool, timeout: TimeInterval = 15.0) async {
            let deadline = Date().addingTimeInterval(timeout)
            while !condition() && Date() < deadline {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
        }

        // Start dictating with pre-existing base draft
        coord.composerDraft = "Agenda:"
        coord.toggleVoiceDictation()
        await waitUntil { voiceEngine.snapshot().locales.count >= 1 }
        voiceEngine.emit(.partialTranscript("Prima parte"))
        await waitUntil { coord.composerDraft == "Agenda: Prima parte" }
        #expect(coord.composerDraft == "Agenda: Prima parte")

        // Mid-dictation language switch commits Italian text and restarts in English with zero loss!
        coord.setVoiceLanguage(.fixed("en-US"))
        #expect(defaults.string(forKey: "sh.zdr.voiceLanguageSelection") == "en-US")
        #expect(coord.voiceLanguageBadgeLabel == "EN")
        await waitUntil { voiceEngine.snapshot().locales.count >= 2 }
        voiceEngine.emit(.partialTranscript("second part in English"))
        await waitUntil { coord.composerDraft == "Agenda: Prima parte second part in English" }
        #expect(coord.composerDraft == "Agenda: Prima parte second part in English")
        #expect(voiceEngine.snapshot().locales.map { ZDRVoiceLanguageCatalog.canonicalBCP47($0.identifier) } == ["it-IT", "en-US"])

        // Pause & resume preserve draft and respect manual edits while paused
        coord.pauseVoiceDictation()
        #expect(!coord.isDictating)
        #expect(coord.isDictationPaused)
        #expect(coord.composerDraft == "Agenda: Prima parte second part in English")
        coord.composerDraft += " (edited)"
        coord.resumeVoiceDictation()
        #expect(coord.isDictating)
        #expect(!coord.isDictationPaused)
        await waitUntil { voiceEngine.snapshot().locales.count >= 3 }
        voiceEngine.emit(.partialTranscript("and resumed"))
        await waitUntil { coord.composerDraft == "Agenda: Prima parte second part in English (edited) and resumed" }
        #expect(coord.composerDraft == "Agenda: Prima parte second part in English (edited) and resumed")

        // Backgrounding stops active dictation gracefully while preserving text!
        coord.setSceneActive(false)
        await coord.waitForDictationIdleForTesting()
        #expect(!coord.isDictating)
        #expect(coord.composerDraft.contains("Agenda: Prima parte second part in English (edited)"))
        #expect(coord.composerDraft.contains("trailing word"))

        // Cancel dictation restores baseDraft cleanly!
        coord.composerDraft = "Keep this base"
        coord.toggleVoiceDictation()
        await waitUntil { voiceEngine.snapshot().locales.count >= 4 }
        voiceEngine.emit(.partialTranscript("discard me"))
        await waitUntil { coord.composerDraft == "Keep this base discard me" }
        #expect(coord.composerDraft == "Keep this base discard me")
        coord.cancelVoiceDictation()
        #expect(!coord.isDictating)
        #expect(coord.composerDraft == "Keep this base")

        // Permission error sets dictationErrorRequiresSettings = true
        coord.toggleVoiceDictation()
        await waitUntil { voiceEngine.snapshot().locales.count >= 5 }
        voiceEngine.finishCurrent(throwing: ZDRVoiceDictationError.microphonePermissionDenied)
        await coord.waitForDictationIdleForTesting()
        #expect(coord.dictationErrorRequiresSettings == true)
        #expect(coord.dictationError?.contains("Settings") == true)

        // sendDictatedDraft flushes and dispatches when signed in (or guards cleanly when signed out)
        coord.composerDraft = ""
        coord.toggleVoiceDictation()
        await waitUntil { voiceEngine.snapshot().locales.count >= 6 }
        voiceEngine.emit(.partialTranscript("Send me"))
        await waitUntil { coord.composerDraft == "Send me" }
        await coord.sendDictatedDraft()
        #expect(!coord.isDictating)
        // Signed out -> preserved draft + unauthorized banner
        #expect(coord.bannerError?.kind == .unauthorized)
        #expect(coord.composerDraft.contains("Send me"))

        // Toggle while paused resumes cleanly, stop while paused commits cleanly
        coord.pauseVoiceDictation()
        coord.composerDraft = "Paused base"
        coord.resumeVoiceDictation()
        await waitUntil { voiceEngine.snapshot().locales.count >= 7 }
        coord.pauseVoiceDictation()
        coord.stopVoiceDictation()
        #expect(!coord.isDictationPaused)

        // Persisted voiceLanguageSelection restores on relaunch
        let relaunched = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            supportedVoiceLocalesProvider: { supported }
        )
        #expect(relaunched.voiceLanguageSelection == .fixed("en-US"))
    }

    // MARK: - Part 2: Privacy-First Local Notifications

    @Test("ZDRNotificationService enforces opt-in defaults, privacy-first redaction, route parsing, System deliverer, and Burn wipe")
    func notificationServiceCoreAndSystemDeliverer() async throws {
        // Defaults & partial Codable resilience
        let defaultsPrefs = ZDRNotificationPreferences()
        #expect(defaultsPrefs.isEnabled == false)
        #expect(defaultsPrefs.notifyOnReplyCompletion == true)
        #expect(defaultsPrefs.notifyOnApprovals == true)
        #expect(defaultsPrefs.notifyOnAppUpdates == true)
        #expect(defaultsPrefs.showBriefPreviews == false)

        let decodedPartial = try JSONDecoder().decode(ZDRNotificationPreferences.self, from: Data("{}".utf8))
        #expect(decodedPartial == defaultsPrefs)

        // UNAuthorizationStatus mapping
        #expect(ZDRNotificationAuthorizationState.from(.notDetermined) == .notDetermined)
        #expect(ZDRNotificationAuthorizationState.from(.authorized) == .authorized)
        #expect(ZDRNotificationAuthorizationState.from(.denied) == .denied)
        #expect(ZDRNotificationAuthorizationState.from(.provisional) == .provisional)
        #expect(ZDRNotificationAuthorizationState.from(.ephemeral) == .provisional)
        #expect(ZDRNotificationAuthorizationState.authorized.canDeliverLocally == true)
        #expect(ZDRNotificationAuthorizationState.provisional.canDeliverLocally == true)
        #expect(ZDRNotificationAuthorizationState.denied.canDeliverLocally == false)
        #expect(ZDRNotificationAuthorizationState.notDetermined.canDeliverLocally == false)

        // Route parsing
        #expect(ZDRNotificationRoute.from(userInfo: [ZDRNotificationCategory.routeKey: "session", ZDRNotificationCategory.sessionIDKey: "s-1"]) == .session(id: "s-1"))
        #expect(ZDRNotificationRoute.from(userInfo: [ZDRNotificationCategory.routeKey: "session", ZDRNotificationCategory.sessionIDKey: "  "]) == nil)
        #expect(ZDRNotificationRoute.from(userInfo: [ZDRNotificationCategory.routeKey: "hosted_agent"]) == .hostedAgent)
        #expect(ZDRNotificationRoute.from(userInfo: [ZDRNotificationCategory.routeKey: "approval"]) == .approval)
        #expect(ZDRNotificationRoute.from(userInfo: [ZDRNotificationCategory.routeKey: "app_update"]) == .appUpdate)
        #expect(ZDRNotificationRoute.from(userInfo: [ZDRNotificationCategory.routeKey: "unknown"]) == nil)
        #expect(ZDRNotificationRoute.from(userInfo: [:]) == nil)

        // Privacy-first rendering: zero message content when showBriefPreviews == false; SecretScanner + length cap when true
        let secretReply = "Here is your API token sk-1234567890abcdefghijklmnop and a very long message that exceeds ninety six characters cleanly so truncation applies."
        let replyEvent = ZDRAppNotificationEvent.replyCompleted(
            sessionID: "sess-1",
            targetName: "ZDR Cloud",
            dedupKey: "m-1",
            preview: secretReply
        )
        #expect(!replyEvent.isPermitted(by: defaultsPrefs))
        #expect(replyEvent.categoryIdentifier == ZDRNotificationCategory.reply)
        #expect(replyEvent.route == .session(id: "sess-1"))

        var privatePrefs = ZDRNotificationPreferences(isEnabled: true, showBriefPreviews: false)
        #expect(replyEvent.isPermitted(by: privatePrefs))
        let hiddenPayload = replyEvent.render(preferences: privatePrefs)
        #expect(!hiddenPayload.body.contains("sk-1234567890"))
        #expect(!hiddenPayload.body.contains("API token"))
        #expect(hiddenPayload.body.contains("finished responding"))

        privatePrefs.showBriefPreviews = true
        let previewPayload = replyEvent.render(preferences: privatePrefs)
        #expect(!previewPayload.body.contains("sk-1234567890abcdefghijklmnop"))
        #expect(previewPayload.body.contains("[REDACTED:"))
        #expect(previewPayload.body.count <= 96)
        #expect(previewPayload.body.hasSuffix("..."))

        // Other event kinds & copy hygiene
        let imageEvent = ZDRAppNotificationEvent.imageCompleted(sessionID: "sess-1", dedupKey: "img-1")
        let approvalEvent = ZDRAppNotificationEvent.approvalRequired(targetName: "macbook", summary: "Run rm -rf /tmp/x", approvalID: "a-1", isHostedAgent: false)
        let hostedApprovalEvent = ZDRAppNotificationEvent.approvalRequired(targetName: "Hermes", summary: "Deploy", approvalID: "a-2", isHostedAgent: true)
        let hostedDoneEvent = ZDRAppNotificationEvent.hostedAgentCompleted(agentName: "Hermes", dedupKey: "h-1")
        let updateNormal = ZDRAppNotificationEvent.appUpdateAvailable(version: "1.4.0", isUrgent: false, graceHoursRemaining: 36)
        let updateUrgentHours = ZDRAppNotificationEvent.appUpdateAvailable(version: "1.4.0", isUrgent: true, graceHoursRemaining: 6)
        let updateUrgentNow = ZDRAppNotificationEvent.appUpdateAvailable(version: "1.4.0", isUrgent: true, graceHoursRemaining: 0)

        #expect(imageEvent.route == .session(id: "sess-1"))
        #expect(approvalEvent.route == .approval)
        #expect(hostedApprovalEvent.route == .hostedAgent)
        #expect(hostedDoneEvent.route == .hostedAgent)
        #expect(updateNormal.route == .appUpdate)
        #expect(imageEvent.categoryIdentifier == ZDRNotificationCategory.image)
        #expect(approvalEvent.categoryIdentifier == ZDRNotificationCategory.approval)
        #expect(hostedApprovalEvent.categoryIdentifier == LocalHostedAgentNotifier.approvalCategory)
        #expect(hostedDoneEvent.categoryIdentifier == LocalHostedAgentNotifier.runCategory)
        #expect(updateNormal.categoryIdentifier == ZDRNotificationCategory.update)

        let allPayloads = [
            imageEvent, approvalEvent, hostedApprovalEvent, hostedDoneEvent,
            updateNormal, updateUrgentHours, updateUrgentNow
        ].map { $0.render(preferences: ZDRNotificationPreferences(isEnabled: true, showBriefPreviews: false)) }
        for payload in allPayloads {
            #expect(!payload.title.isEmpty)
            #expect(!payload.body.isEmpty)
            #expect(!payload.body.contains("—"))
            #expect(!payload.body.contains("→"))
        }
        #expect(approvalEvent.render(preferences: ZDRNotificationPreferences(isEnabled: true, showBriefPreviews: false)).body.contains("waiting for your approval"))
        #expect(!approvalEvent.render(preferences: ZDRNotificationPreferences(isEnabled: true, showBriefPreviews: false)).body.contains("rm -rf"))
        #expect(approvalEvent.render(preferences: ZDRNotificationPreferences(isEnabled: true, showBriefPreviews: true)).body.contains("rm -rf"))
        #expect(updateUrgentHours.render(preferences: privatePrefs).body.contains("within 6h"))
        #expect(updateUrgentNow.render(preferences: privatePrefs).body.contains("required to keep using"))

        // SystemZDRNotificationDeliverer via mock UNUserNotificationCenter client
        let mockClient = B16MockNotificationCenterClient(status: .notDetermined, grantResult: true)
        let deliverer = SystemZDRNotificationDeliverer(client: mockClient)
        #expect(await deliverer.authorizationStatus() == .notDetermined)
        #expect(await deliverer.requestAuthorization() == true)
        #expect(await deliverer.authorizationStatus() == .authorized)

        // Disabled prefs -> does not schedule
        await deliverer.deliver(replyEvent, preferences: ZDRNotificationPreferences(isEnabled: false))
        #expect(mockClient.snapshot().requests.isEmpty)

        // Enabled prefs -> schedules local UNNotificationRequest with registered categories
        await deliverer.deliver(replyEvent, preferences: ZDRNotificationPreferences(isEnabled: true))
        await deliverer.deliver(approvalEvent, preferences: ZDRNotificationPreferences(isEnabled: true))
        let snap = mockClient.snapshot()
        #expect(snap.requests.count == 2)
        #expect(snap.registerCalls == 1)
        #expect(snap.categories.contains(ZDRNotificationCategory.reply))
        #expect(snap.categories.contains(ZDRNotificationCategory.approval))
        // Hosted Agent approval/run categories were retired from the registry.
        #expect(!snap.categories.contains(LocalHostedAgentNotifier.approvalCategory))
        #expect(!snap.categories.contains(LocalHostedAgentNotifier.runCategory))
        #expect(snap.requests[0].content.interruptionLevel == .active)
        #expect(snap.requests[1].content.interruptionLevel == .timeSensitive)

        // Burn wipe removes pending & delivered
        await deliverer.removeAllDeliveredAndPending()
        #expect(mockClient.snapshot().removedDelivered == 1)
        #expect(mockClient.snapshot().removedPending == 1)

        // Error during requestAuthorization returns false cleanly
        mockClient.throwOnRequest = true
        #expect(await deliverer.requestAuthorization() == false)

        // Headless default SystemZDRNotificationDeliverer() never crashes in xctest
        let headlessDeliverer = SystemZDRNotificationDeliverer()
        #expect(await headlessDeliverer.authorizationStatus() == .notDetermined)
        #expect(await headlessDeliverer.requestAuthorization() == false)
        await headlessDeliverer.deliver(replyEvent, preferences: ZDRNotificationPreferences(isEnabled: true))
        await headlessDeliverer.removeAllDeliveredAndPending()

        // RecordingZDRNotificationDeliverer respects setStatus(.denied)
        let recDeliverer = RecordingZDRNotificationDeliverer(initialStatus: .authorized)
        await recDeliverer.setStatus(.denied)
        await recDeliverer.deliver(replyEvent, preferences: ZDRNotificationPreferences(isEnabled: true))
        #expect(await recDeliverer.deliveredEvents.isEmpty)
    }

    @Test("HarnessCoordinator gates local notifications by opt-in, foreground suppression, deduplication, hosted-agent sync, and Burn wipe")
    @MainActor
    func coordinatorNotificationsIntegration() async throws {
        let suite = "sh.zdr.b16.notif.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let deliverer = RecordingZDRNotificationDeliverer(initialStatus: .notDetermined, grantOnRequest: true)
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            imageGenerator: B16StubImageGenerator(),
            notificationDeliverer: deliverer
        )

        #expect(coord.notificationPreferences.isEnabled == false)
        await coord.refreshNotificationAuthorizationStatus()
        #expect(coord.notificationAuthorizationState == .notDetermined)

        await coord.setNotificationsEnabled(true)
        #expect(coord.notificationPreferences.isEnabled == true)
        #expect(coord.notificationAuthorizationState == .authorized)
        #expect(await deliverer.authorizationRequestCount == 1)

        // Foreground suppression: image completion while active does NOT deliver
        coord.setSceneActive(true)
        await coord.generateImage(prompt: "Quiet house", style: .illustration)
        let imgDeadline1 = Date().addingTimeInterval(5.0)
        while coord.isGenerating && Date() < imgDeadline1 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(await deliverer.deliveredEvents.isEmpty)

        // Background delivery: image completion delivers once!
        coord.setSceneActive(false)
        await coord.generateImage(prompt: "Mountain studio", style: .illustration)
        let imgDeadline2 = Date().addingTimeInterval(5.0)
        while coord.isGenerating && Date() < imgDeadline2 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let notifyDeadline = Date().addingTimeInterval(2.0)
        while await deliverer.deliveredEvents.isEmpty && Date() < notifyDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(await deliverer.deliveredEvents.count == 1)

        // Approval while backgrounded delivers once (deduped on repeat)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let challenge = ApprovalChallenge(
            challengeID: "appr-b16-1",
            sessionID: "s-1",
            toolCallID: "tc-1",
            toolName: "bash",
            consequenceHeadline: "Run tests",
            commandPreview: "swift test",
            cwd: "/tmp",
            riskTier: .medium,
            sandboxKind: .seatbeltOrLandlock,
            argsBlake3: String(repeating: "a", count: 64),
            issuedAtMs: nowMs,
            expiresAtMs: nowMs + 60_000,
            minHoldMs: 0,
            macHex: String(repeating: "b", count: 64)
        )
        coord.presentApproval(challenge)
        coord.presentApproval(challenge) // duplicate ignored!
        let apprDeadline = Date().addingTimeInterval(2.0)
        while await deliverer.deliveredEvents.count < 2 && Date() < apprDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(await deliverer.deliveredEvents.count == 2)

        // Hosted agent callbacks sync notificationsEnabled & deliver approvals when on another surface
        let hostedStore = coord.hostedAgentStore()
        #expect(hostedStore.notificationsEnabled == true)
        coord.setSceneActive(true)
        coord.activeSheet = nil // user is NOT on hostedAgent sheet
        hostedStore.onApprovalRequested?("Hermes", HostedAgentApproval(id: "ha-1", summary: "Deploy"))
        let haDeadline = Date().addingTimeInterval(2.0)
        while await deliverer.deliveredEvents.count < 3 && Date() < haDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(await deliverer.deliveredEvents.count == 3)

        // Hosted agent completion delivers when backgrounded
        coord.setSceneActive(false)
        hostedStore.onTurnCompleted?("Hermes", "turn-b16")
        let haDoneDeadline = Date().addingTimeInterval(2.0)
        while await deliverer.deliveredEvents.count < 4 && Date() < haDoneDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(await deliverer.deliveredEvents.count == 4)

        // Zero-residue Burn wipes all delivered and pending notifications!
        await coord.burnAllSessions()
        let burnDeadline = Date().addingTimeInterval(2.0)
        while await deliverer.removeAllCount < 1 && Date() < burnDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(await deliverer.removeAllCount >= 1)
        #expect(await deliverer.deliveredEvents.isEmpty)

        // Denied authorization keeps isEnabled == false
        let deniedDeliverer = RecordingZDRNotificationDeliverer(initialStatus: .notDetermined, grantOnRequest: false)
        let deniedCoord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            notificationDeliverer: deniedDeliverer
        )
        await deniedCoord.setNotificationsEnabled(true)
        #expect(deniedCoord.notificationPreferences.isEnabled == false)
        #expect(deniedCoord.notificationAuthorizationState == .denied)

        await coord.setNotificationsEnabled(false)
        #expect(coord.notificationPreferences.isEnabled == false)
    }

    // MARK: - Part 3: Safe App Version Enforcement & Grace-Period Update Gate

    @Test("ZDRAppReleasePolicy evaluates semantic versions, builds, grace deadlines, URL allowlist, and fail-open HTTP fetcher")
    func appReleasePolicyAndHTTPFetcher() async throws {
        // Semantic version + build comparison
        let v010b1 = ZDRAppVersion(shortVersion: "0.1.0", build: 1)
        let v010b2 = ZDRAppVersion(shortVersion: "0.1", build: 2)
        let v010b1Short = ZDRAppVersion(shortVersion: "0.1", build: 1)
        let v020b1 = ZDRAppVersion(shortVersion: "0.2.0-beta.1", build: 1)
        #expect(v010b1 == v010b1Short)
        #expect(v010b1.hashValue == v010b1Short.hashValue)
        #expect(v010b1 < v010b2)
        #expect(v010b2 < v020b1)
        #expect(v010b1.displayString == "0.1.0 (1)")
        #expect(ZDRAppVersion(shortVersion: "1.0.0", build: 0).displayString == "1.0.0")
        _ = ZDRAppVersion.currentBundleVersion

        // URL allowlist
        #expect(ZDRAppReleasePolicy.validatedUpdateURL("https://apps.apple.com/app/id6843836238").absoluteString == "https://apps.apple.com/app/id6843836238")
        #expect(ZDRAppReleasePolicy.validatedUpdateURL("https://testflight.apple.com/join/abc").absoluteString == "https://testflight.apple.com/join/abc")
        #expect(ZDRAppReleasePolicy.validatedUpdateURL("https://zdr.sh/download").absoluteString == "https://zdr.sh/download")
        #expect(ZDRAppReleasePolicy.validatedUpdateURL("itms-apps://apps.apple.com/app/id6843836238").scheme == "itms-apps")
        #expect(ZDRAppReleasePolicy.validatedUpdateURL("itms-beta://beta.itunes.apple.com/v1/app/1").scheme == "itms-beta")
        // Hostile / invalid URLs fall back to defaultUpdateURL
        for bad in [
            nil, "", "   ", "http://apps.apple.com/app/id1", "https://evil.com/zdr",
            "https://zdr.sh.evil.com/app", "https://user:pass@apps.apple.com/app/id1",
            "javascript:alert(1)", "itms-apps://"
        ] {
            #expect(ZDRAppReleasePolicy.validatedUpdateURL(bad) == ZDRAppReleasePolicy.defaultUpdateURL)
        }

        // Grace clamping (6...720)
        #expect(ZDRAppReleasePolicy.clampedGraceHours(nil) == 48)
        #expect(ZDRAppReleasePolicy.clampedGraceHours(1) == 6)
        #expect(ZDRAppReleasePolicy.clampedGraceHours(2000) == 720)
        #expect(ZDRAppReleasePolicy.clampedGraceHours(24) == 24)

        // ISO8601 parsing with and without fractional seconds
        #expect(ZDRAppReleasePolicy.parseISO8601Date("2026-12-10T10:00:00Z") != nil)
        #expect(ZDRAppReleasePolicy.parseISO8601Date("2026-12-10T10:00:00.500Z") != nil)
        #expect(ZDRAppReleasePolicy.parseISO8601Date("not-a-date") == nil)

        // Policy evaluation branches
        let baseNow = try #require(ZDRAppReleasePolicy.parseISO8601Date("2026-12-12T12:00:00Z"))
        let manifestWithMin = ZDRAppReleaseManifest(
            latestVersion: "1.2.0",
            latestBuild: 20,
            minimumVersion: "1.1.0",
            minimumBuild: 10,
            graceHours: 48,
            releasedAt: "2026-12-11T12:00:00Z",
            enforceAfter: nil,
            releaseNotes: "Improvements",
            updateURL: "https://apps.apple.com/app/id6843836238"
        )
        // Up to date
        let upToDateStatus = ZDRAppReleasePolicy.evaluate(current: ZDRAppVersion(shortVersion: "1.2.0", build: 20), manifest: manifestWithMin, now: baseNow)
        #expect(upToDateStatus == .upToDate)
        #expect(upToDateStatus.isUpdateRequired == false)
        #expect(upToDateStatus.manifest == nil)
        #expect(upToDateStatus.updateURL == nil)
        #expect(upToDateStatus.graceEndsAt == nil)
        // Above minimum, below latest -> recommended without deadline
        let recNoDeadline = ZDRAppReleasePolicy.evaluate(current: ZDRAppVersion(shortVersion: "1.1.0", build: 10), manifest: manifestWithMin, now: baseNow)
        if case .updateRecommended(_, let endsAt, _) = recNoDeadline {
            #expect(endsAt == nil)
        } else {
            Issue.record("Expected updateRecommended without grace deadline")
        }
        // Below minimum, within grace window (released 24h ago, 48h grace -> 24h left)
        let recInGrace = ZDRAppReleasePolicy.evaluate(current: ZDRAppVersion(shortVersion: "1.0.0", build: 5), manifest: manifestWithMin, now: baseNow)
        if case .updateRecommended(_, let endsAt, _) = recInGrace {
            #expect(endsAt == baseNow.addingTimeInterval(24 * 3600))
        } else {
            Issue.record("Expected updateRecommended during grace period")
        }
        // Below minimum, past grace window -> updateRequired!
        let pastGrace = baseNow.addingTimeInterval(25 * 3600)
        let reqAfterGrace = ZDRAppReleasePolicy.evaluate(current: ZDRAppVersion(shortVersion: "1.0.0", build: 5), manifest: manifestWithMin, now: pastGrace)
        #expect(reqAfterGrace.isUpdateRequired == true)
        #expect(reqAfterGrace.manifest == manifestWithMin)
        #expect(reqAfterGrace.updateURL == ZDRAppReleasePolicy.defaultUpdateURL)
        #expect(reqAfterGrace.graceEndsAt == nil)

        // Explicit enforceAfter overrides releasedAt + grace
        let manifestEnforce = ZDRAppReleaseManifest(
            latestVersion: "2.0.0",
            latestBuild: 1,
            enforceAfter: "2026-12-12T00:00:00Z"
        )
        #expect(ZDRAppReleasePolicy.evaluate(current: ZDRAppVersion(shortVersion: "1.0.0", build: 1), manifest: manifestEnforce, now: baseNow).isUpdateRequired == true)

        // No minimum, no timestamps -> uses firstObservedNewerAt + grace
        let manifestNoDates = ZDRAppReleaseManifest(latestVersion: "2.0.0", latestBuild: 1, graceHours: 12)
        let observedEarlier = baseNow.addingTimeInterval(-13 * 3600)
        #expect(ZDRAppReleasePolicy.evaluate(current: ZDRAppVersion(shortVersion: "1.0.0", build: 1), manifest: manifestNoDates, now: baseNow, firstObservedNewerAt: observedEarlier).isUpdateRequired == true)

        // Snake-case & camel-case JSON round-trip
        let camelJSON = #"{"latestVersion":"1.5.0","latestBuild":50,"minimumVersion":"1.4.0","graceHours":24}"#
        let decodedCamel = try JSONDecoder().decode(ZDRAppReleaseManifest.self, from: Data(camelJSON.utf8))
        #expect(decodedCamel.latestVersion == "1.5.0")
        #expect(decodedCamel.latestBuild == 50)
        let reencoded = try JSONEncoder().encode(decodedCamel)
        let decodedSnake = try JSONDecoder().decode(ZDRAppReleaseManifest.self, from: reencoded)
        #expect(decodedSnake == decodedCamel)

        // ZDRHTTPAppReleaseFetcher hardened session + 200 / 404 / oversize / malformed / network error fail-open
        let defaultFetcher = ZDRHTTPAppReleaseFetcher()
        #expect(defaultFetcher.usesHardenedEphemeralSession == true)

        let host = "releases-b16-\(UUID().uuidString.lowercased()).test"
        defer { B16MockURLProtocol.unregister(host: host) }
        let testSession = ZDRURLSessionFactory.makeEphemeralTLS13Session(
            timeoutIntervalForRequest: 5,
            timeoutIntervalForResource: 5,
            protocolClasses: [B16MockURLProtocol.self]
        )
        let url = URL(string: "https://\(host)/releases/ios.json")!
        let fetcher = ZDRHTTPAppReleaseFetcher(manifestURL: url, session: testSession)

        // 200 OK valid manifest
        B16MockURLProtocol.register(host: host) { req in
            #expect(req.value(forHTTPHeaderField: "Authorization") == nil)
            let body = #"{"latest_version":"1.3.0","latest_build":30,"grace_hours":48}"#
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        let fetched = try await fetcher.fetchReleaseManifest()
        #expect(fetched?.latestVersion == "1.3.0")
        #expect(fetched?.latestBuild == 30)

        // 404 -> fail-open nil
        B16MockURLProtocol.register(host: host) { _ in
            (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
        #expect(try await fetcher.fetchReleaseManifest() == nil)

        // Oversize (> 32 KiB) -> fail-open nil
        B16MockURLProtocol.register(host: host) { _ in
            (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(repeating: 0x20, count: ZDRHTTPAppReleaseFetcher.maxResponseBytes + 10))
        }
        #expect(try await fetcher.fetchReleaseManifest() == nil)

        // Malformed JSON -> fail-open nil
        B16MockURLProtocol.register(host: host) { _ in
            (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data("not json".utf8))
        }
        #expect(try await fetcher.fetchReleaseManifest() == nil)

        // Network failure -> fail-open nil
        B16MockURLProtocol.register(host: host) { _ in
            throw URLError(.notConnectedToInternet)
        }
        #expect(try await fetcher.fetchReleaseManifest() == nil)
    }

    @Test("HarnessCoordinator enforces 6h update rate-limit, caches firstObserved, clears stale cache on upgrade, dedups update notifications, blocks send when required, and skips QA scenes")
    @MainActor
    func coordinatorAppReleaseGateIntegration() async throws {
        let suite = "sh.zdr.b16.release.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let clock = B16LockedBox(Date(timeIntervalSince1970: 1_800_000_000))
        let appVersion = B16LockedBox(ZDRAppVersion(shortVersion: "1.0.0", build: 1))
        let manifest = ZDRAppReleaseManifest(
            latestVersion: "1.1.0",
            latestBuild: 10,
            graceHours: 6,
            releaseNotes: "Important fixes"
        )
        let fetcher = B16MockReleaseFetcher(manifest: manifest)
        let deliverer = RecordingZDRNotificationDeliverer(initialStatus: .authorized, grantOnRequest: true)

        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            imageGenerator: B16StubImageGenerator(),
            notificationDeliverer: deliverer,
            appReleaseFetcher: fetcher,
            currentAppVersionProvider: { appVersion.get() },
            nowProvider: { clock.get() }
        )
        coord.notificationPreferences.isEnabled = true
        coord.cloudAuthState = .signedIn(email: "test@zdr.sh", accountName: "Test", balanceEur: 10)

        // First check fetches manifest -> updateRecommended with 6h grace + 1 notification
        await coord.checkForAppUpdates(force: false)
        #expect(await fetcher.fetchCount == 1)
        #expect(!coord.isAppUpdateRequired)
        if case .updateRecommended(let m, let endsAt, _) = coord.appUpdateStatus {
            #expect(m.latestVersion == "1.1.0")
            #expect(endsAt != nil)
        } else {
            Issue.record("Expected updateRecommended")
        }
        let nDeadline = Date().addingTimeInterval(2.0)
        while await deliverer.deliveredEvents.isEmpty && Date() < nDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(await deliverer.deliveredEvents.count == 1)

        // Second check within 6h is rate-limited (no network call!)
        clock.set(clock.get().addingTimeInterval(2 * 3600))
        await coord.checkForAppUpdates(force: false)
        #expect(await fetcher.fetchCount == 1)

        // Force check after 7h -> grace expired -> transitions to .updateRequired!
        clock.set(clock.get().addingTimeInterval(5 * 3600))
        await coord.checkForAppUpdates(force: true)
        #expect(await fetcher.fetchCount == 2)
        #expect(coord.isAppUpdateRequired == true)

        // Required update blocks sendDraft, sendPrompt, and generateImage while preserving composerDraft!
        coord.composerDraft = "Important unsent prompt"
        await coord.sendDraft()
        #expect(coord.composerDraft == "Important unsent prompt")
        #expect(coord.messages.isEmpty)
        #expect(coord.bannerError?.message.contains("Update ZDR.sh") == true)

        await coord.sendPrompt("Direct prompt")
        #expect(coord.messages.isEmpty)
        await coord.generateImage(prompt: "Blocked image")
        #expect(coord.messages.isEmpty)

        // Upgrading app version clears stale cache cleanly and returns .upToDate
        appVersion.set(ZDRAppVersion(shortVersion: "1.1.0", build: 10))
        await coord.checkForAppUpdates(force: false)
        #expect(coord.appUpdateStatus == .upToDate)
        #expect(!coord.isAppUpdateRequired)

        // Force check with fetcher error fails open and sets lastUpdateCheckError
        await fetcher.setError(ZDRTransportError.timeout)
        await coord.checkForAppUpdates(force: true)
        #expect(coord.lastUpdateCheckError != nil)
        #expect(!coord.isAppUpdateRequired)

        // QA scene populates deterministic .updateRequired and skips live checks!
        let countBeforeQA = await fetcher.fetchCount
        coord.applyQAScene(.appUpdateRequired)
        #expect(coord.isAppUpdateRequired == true)
        #expect(coord.appUpdateStatus.manifest?.releaseNotes?.isEmpty == false)
        await coord.checkForAppUpdates(force: true)
        #expect(await fetcher.fetchCount == countBeforeQA)
    }

    // MARK: - Part 4: High-Impact P0/P1 Protocol Bug Fixes

    @Test("P0/P1 fixes: sendDraft guards without data loss, file-only sends, image mode reset, cross-session state isolation, edit draft stashing, pairing scan reset, sandbox plan feedback, rule honesty, and HostedAgentStore fixes")
    @MainActor
    func p0AndP1ProtocolFixes() async throws {
        let suite = "sh.zdr.b16.fixes.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let vaultDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-b16-fixes-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: vaultDir)
        }

        let host = "fixes-b16-\(UUID().uuidString.lowercased()).test"
        defer { B16MockURLProtocol.unregister(host: host) }
        let capturedBodies = B16LockedBox<[Data]>([])
        B16MockURLProtocol.register(host: host) { req in
            if let body = req.httpBody {
                capturedBodies.modify { $0.append(body) }
            }
            let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"Ack\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
            let headers = [
                "Content-Type": "text/event-stream",
                "X-Token-Retention": "zero",
                "X-ZDR-Verified": "true",
                "X-ZDR-Provider": "zdr-test",
                "X-ZDR-Route": "zero-retention"
            ]
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: headers)!, Data(sse.utf8))
        }
        let session = ZDRURLSessionFactory.makeLocalEphemeralSession(protocolClasses: [B16MockURLProtocol.self])
        let origin = URL(string: "https://\(host)")!
        let cloud = try ZDRCloudTransport(
            appOrigin: origin,
            apiOrigin: origin,
            apiKey: "zdr_b16_test_key_0123456789abcdef",
            session: session,
            allowLoopbackForTesting: true
        )

        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            cloudTransport: cloud,
            vaultDirectoryURL: vaultDir,
            imageGenerator: B16StubImageGenerator()
        )

        // 1. [P0] Signed-out sendDraft preserves composerDraft, attachments, attachmentContents, and photos!
        let samplePhoto = AttachedPhotoItem(filename: "shot.jpg", jpegData: Data([0xFF, 0xD8, 0xFF, 0xE0]))
        coord.composerDraft = "Do not lose this draft"
        coord.addAttachment(name: "Spec.md", textContent: "Spec content")
        coord.pendingPhotos = [samplePhoto]
        await coord.sendDraft()
        #expect(coord.bannerError?.kind == .unauthorized)
        #expect(coord.composerDraft == "Do not lose this draft")
        #expect(coord.pendingAttachments == ["Spec.md"])
        #expect(coord.pendingAttachmentContents["Spec.md"] == "Spec content")
        #expect(coord.pendingPhotos.count == 1)

        // Signed-out cloudSandbox also preserves draft
        coord.activeTarget = .cloudSandbox(id: "sbx-1", name: "dev-box")
        await coord.sendDraft()
        #expect(coord.bannerError?.kind == .unauthorized)
        #expect(coord.composerDraft == "Do not lose this draft")

        // Offline pairedHarness preserves draft & attachments
        coord.activeTarget = .pairedHarness(id: "hns-offline")
        await coord.sendDraft()
        #expect(coord.bannerError?.kind == .offline)
        #expect(coord.composerDraft == "Do not lose this draft")
        #expect(coord.pendingAttachments == ["Spec.md"])

        // Signed-out image creation mode (without custom generator) preserves draft & image mode
        let noGenCoord = HarnessCoordinator(keychain: InMemoryKeychainStorage(), userDefaults: defaults)
        noGenCoord.isImageCreationMode = true
        noGenCoord.composerDraft = "Sunset arch"
        await noGenCoord.sendDraft()
        #expect(noGenCoord.bannerError?.kind == .unauthorized)
        #expect(noGenCoord.composerDraft == "Sunset arch")
        #expect(noGenCoord.isImageCreationMode == true)

        // Image creation mode resets isImageCreationMode = false after dispatching an image prompt!
        coord.activeTarget = .zdrCloud
        coord.cloudAuthState = .signedIn(email: "a@zdr.sh", accountName: "A", balanceEur: 10)
        coord.clearAttachments()
        coord.clearPhotos()
        coord.isImageCreationMode = true
        coord.composerDraft = "Minimalist lantern"
        await coord.sendDraft()
        #expect(coord.isImageCreationMode == false)
        let imgWait = Date().addingTimeInterval(15.0)
        while coord.isGenerating && Date() < imgWait {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        // File-only send synthesizes sensible prompt while preserving attachments!
        coord.composerDraft = ""
        coord.addAttachment(name: "Report.md", textContent: "Quarterly numbers")
        await coord.sendDraft()
        let fileWait = Date().addingTimeInterval(15.0)
        while coord.isGenerating && Date() < fileWait {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let hasFileOnlyMsg = coord.messages.contains(where: { $0.role == .user && $0.text == "Review the attached file." && $0.attachments == ["Report.md"] })
        #expect(hasFileOnlyMsg)

        // Multi-file + photo synthesis branches
        coord.composerDraft = ""
        coord.addAttachment(name: "A.swift", textContent: "let a = 1")
        coord.addAttachment(name: "B.swift", textContent: "let b = 2")
        await coord.sendDraft()
        let multiFileWait = Date().addingTimeInterval(15.0)
        while coord.isGenerating && Date() < multiFileWait {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let hasMultiFileMsg = coord.messages.contains(where: { $0.role == .user && $0.text == "Review the attached files." })
        #expect(hasMultiFileMsg)

        coord.composerDraft = ""
        coord.addAttachment(name: "C.swift", textContent: "let c = 3")
        coord.pendingPhotos = [samplePhoto]
        await coord.sendDraft()
        let filePhotoWait = Date().addingTimeInterval(15.0)
        while coord.isGenerating && Date() < filePhotoWait {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let hasFilePhotoMsg = coord.messages.contains(where: { $0.role == .user && $0.text == "Review the attached files and photos." })
        #expect(hasFilePhotoMsg)

        // 2. [P0] Cross-session agent state leakage: startNewSession & openSession clear agent state + image mode
        coord.activePlan = PlanDocument(title: "Old Plan", summary: "Summary", steps: [], estimatedTokens: 100, estimatedCostEur: 0.01)
        coord.todos = [TodoItem(id: "t1", content: "Old todo", status: .pending)]
        coord.isImageCreationMode = true
        coord.startNewSession()
        #expect(coord.activePlan == nil)
        #expect(coord.todos.isEmpty)
        #expect(coord.isImageCreationMode == false)

        let otherSession = ConversationSession(id: "sess-other", title: "Other", messages: [])
        coord.sessions.append(otherSession)
        coord.activePlan = PlanDocument(title: "Leaked Plan", summary: "Summary", steps: [], estimatedTokens: 100, estimatedCostEur: 0.01)
        coord.isImageCreationMode = true
        coord.openSession(otherSession)
        #expect(coord.activePlan == nil)
        #expect(coord.isImageCreationMode == false)

        // 3. [P1] Edit-and-Resend draft stashing & Regenerate photo preservation
        let msg1 = ChatMessage(id: "u1", role: .user, text: "Original 1", attachedPhotos: [samplePhoto])
        let ans1 = ChatMessage(id: "a1", role: .assistant, text: "Reply 1")
        let msg2 = ChatMessage(id: "u2", role: .user, text: "Original 2")
        coord.messages = [msg1, ans1, msg2]
        coord.composerDraft = "Work in progress draft"
        coord.beginEditingMessage(id: "u1")
        #expect(coord.composerDraft == "Original 1")
        coord.beginEditingMessage(id: "u2") // switching edit target preserves original stash
        #expect(coord.composerDraft == "Original 2")
        coord.cancelEditingMessage()
        #expect(coord.composerDraft == "Work in progress draft")

        // Regenerate on cloud preserves attachedPhotos on user message & sends them!
        capturedBodies.set([])
        await coord.regenerateAssistantMessage(id: "a1")
        let regenWait = Date().addingTimeInterval(15.0)
        while coord.isGenerating && Date() < regenWait {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let regenBody = try #require(capturedBodies.get().last)
        let regenJSON = try #require(try JSONSerialization.jsonObject(with: regenBody) as? [String: Any])
        let regenWireMsgs = try #require(regenJSON["messages"] as? [[String: Any]])
        #expect(regenWireMsgs.first?["role"] as? String == "system")
        let regenUserMsg = try #require(regenWireMsgs.first(where: { $0["role"] as? String == "user" }))
        let regenParts = try #require(regenUserMsg["content"] as? [[String: Any]])
        let regenImgURL = (regenParts.last?["image_url"] as? [String: Any])?["url"] as? String
        #expect(regenImgURL?.hasPrefix("data:image/jpeg;base64,") == true)

        // 4. [P1] Pairing resetPendingPairingToScan keeps activeSheet == .pairing open!
        coord.beginPairingSheet()
        coord.pairingState = .failed(message: "Expired QR")
        await coord.resetPendingPairingToScan()
        #expect(coord.pairingState == .scanning)
        #expect(coord.activeSheet == .pairing)

        // 5. [P1] Plan "Request changes" on Cloud Sandbox submits feedback into active sandbox turn!
        coord.activeTarget = .cloudSandbox(id: "sbx-1", name: "dev-box")
        coord.activePlan = PlanDocument(title: "Sandbox Plan", summary: "Build app", steps: [], estimatedTokens: 200, estimatedCostEur: 0.02)
        capturedBodies.set([])
        await coord.reviewActivePlan(decision: .requestChanges, feedback: "Add unit tests first")
        let planWait = Date().addingTimeInterval(15.0)
        while coord.isGenerating && Date() < planWait {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coord.activePlan?.approved == false)
        let hasPlanFeedbackMsg = coord.messages.contains(where: { $0.role == .user && $0.text == "Plan feedback: Add unit tests first" })
        #expect(hasPlanFeedbackMsg)

        // 6. [P1] ApprovalChallenge.allowsSessionRuleGrant(isCloudSandbox:) honesty
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let lowRiskChallenge = ApprovalChallenge(
            challengeID: "appr-rule-1",
            sessionID: "s-1",
            toolCallID: "tc-1",
            toolName: "bash",
            consequenceHeadline: "Run tests",
            commandPreview: "swift test",
            cwd: "/workspace",
            riskTier: .low,
            sandboxKind: .firecrackerMicroVm,
            argsBlake3: String(repeating: "a", count: 64),
            issuedAtMs: nowMs,
            expiresAtMs: nowMs + 60_000,
            minHoldMs: 0,
            macHex: String(repeating: "b", count: 64)
        )
        #expect(lowRiskChallenge.allowsRuleGrant == true)
        #expect(lowRiskChallenge.allowsSessionRuleGrant(isCloudSandbox: false) == true)
        #expect(lowRiskChallenge.allowsSessionRuleGrant(isCloudSandbox: true) == false)

        // 7. [P1] HostedAgentStore: refreshIfIdle, transitions cleared on delete & nil agent, biometric ordering
        let product = HostedAgentProduct(feeEUR: "29", period: "month", model: "hermes")
        let agent = HostedAgent(id: "ag-b16", name: "Hermes", state: .ready, health: .healthy)
        let home = HostedAgentHome(agent: agent, product: product, kinds: [], defaultKind: "hermes")
        let sampleTransitions = [HostedAgentTransition(at: "2026-12-12T00:00:00Z", state: "ready", reason: "ok", health: "healthy")]
        let hostedTransport = B16MockHostedAgentTransport(home: home, transitions: sampleTransitions)
        await hostedTransport.setFailNextFetchHome(true)

        let authorizerObserved = B16LockedBox<(authorizing: Bool, resolving: Bool)?>(nil)
        var storeRef: HostedAgentStore?
        let hostedStore = HostedAgentStore(
            transport: hostedTransport,
            notifier: RecordingHostedAgentNotifier(),
            approvalAuthorizer: { approval in
                let auth = storeRef?.isAuthorizingApprovalIDs.contains(approval.id) ?? false
                let res = storeRef?.resolvingApprovalIDs.contains(approval.id) ?? false
                authorizerObserved.set((auth, res))
                return true
            }
        )
        storeRef = hostedStore

        // First start fails with offline error -> refreshIfIdle recovers automatically!
        await hostedStore.refreshIfIdle()
        #expect(hostedStore.connection == .offline)
        await hostedStore.refreshIfIdle()
        #expect(hostedStore.connection == .ready)
        #expect(hostedStore.transitions.count == 1)

        // Biometric confirmation runs BEFORE inserting into resolvingApprovalIDs!
        let approval = HostedAgentApproval(id: "ha-b16", effect: "high", summary: "Restart worker")
        await hostedStore.resolve(approval, decision: .allow)
        #expect(authorizerObserved.get()?.authorizing == true)
        #expect(authorizerObserved.get()?.resolving == false)
        #expect(hostedStore.isAuthorizingApprovalIDs.isEmpty)
        #expect(hostedStore.resolvingApprovalIDs.isEmpty)
        #expect(await hostedTransport.decideApprovalCalls == 1)

        // deleteAgent clears transitions
        await hostedStore.deleteAgent()
        #expect(hostedStore.agent == nil)
        #expect(hostedStore.transitions.isEmpty)

        // refreshAll when home.agent == nil clears stale transitions too
        hostedStore.applyQAPreviewState(agent: agent, transitions: sampleTransitions)
        #expect(hostedStore.transitions.count == 1)
        await hostedTransport.setHome(HostedAgentHome(agent: nil, product: product, kinds: [], defaultKind: "hermes"))
        await hostedStore.refreshAll()
        #expect(hostedStore.transitions.isEmpty)
    }
}
