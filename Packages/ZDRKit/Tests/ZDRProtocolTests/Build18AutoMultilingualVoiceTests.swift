import AVFoundation
import Foundation
import Speech
import Testing
@testable import ZDRCrypto
@testable import ZDRProtocol

// MARK: - Build 18 Deterministic Test Doubles

private final class B18LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ initial: Value) {
        self.storage = initial
    }

    func get() -> Value {
        lock.withLock { storage }
    }

    @discardableResult
    func modify<R>(_ body: (inout Value) -> R) -> R {
        lock.withLock { body(&storage) }
    }
}

private final class B18AudioSessionController: VoiceAudioSessionControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var activateCount = 0
    private var deactivateCount = 0

    var counts: (activate: Int, deactivate: Int) {
        lock.withLock { (activateCount, deactivateCount) }
    }

    func activateForDictation() throws {
        lock.withLock { activateCount += 1 }
    }

    func deactivateAfterDictation() {
        lock.withLock { deactivateCount += 1 }
    }
}

private final class B18CaptureHandle: VoiceActiveCaptureHandle, @unchecked Sendable {
    private let lock = NSLock()
    private let supportsInPlaceResume: Bool
    private let onResumeInPlace: @Sendable (Locale, [AVAudioPCMBuffer], @escaping VoiceTimedUpdateHandler) -> Void

    private var _pauseCount = 0
    private var _resumeCount = 0
    private var _stopCount = 0
    private var _cancelCount = 0
    private var _resumedLocales: [Locale] = []
    private var _replayedBufferCounts: [Int] = []
    private var _isPausedForProbe = false
    private var _resumeError: Error?

    init(
        supportsInPlaceResume: Bool = true,
        resumeError: Error? = nil,
        onResumeInPlace: @escaping @Sendable (Locale, [AVAudioPCMBuffer], @escaping VoiceTimedUpdateHandler) -> Void = { _, _, _ in }
    ) {
        self.supportsInPlaceResume = supportsInPlaceResume
        self._resumeError = resumeError
        self.onResumeInPlace = onResumeInPlace
    }

    var stats: (
        pauseCount: Int,
        resumeCount: Int,
        stopCount: Int,
        cancelCount: Int,
        resumedLocales: [Locale],
        replayedBufferCounts: [Int],
        isPausedForProbe: Bool
    ) {
        lock.withLock {
            (
                _pauseCount,
                _resumeCount,
                _stopCount,
                _cancelCount,
                _resumedLocales,
                _replayedBufferCounts,
                _isPausedForProbe
            )
        }
    }

    func stopAudioAndEndInput() {
        lock.withLock {
            _stopCount += 1
            _isPausedForProbe = false
        }
    }

    func cancelRecognitionTask() {
        lock.withLock { _cancelCount += 1 }
    }

    func pauseRecognitionForProbe() {
        lock.withLock {
            _pauseCount += 1
            _isPausedForProbe = true
        }
    }

    func resumeRecognitionAfterProbe(
        locale: Locale,
        replayBuffers: [AVAudioPCMBuffer],
        onUpdate: @escaping VoiceTimedUpdateHandler
    ) throws -> Bool {
        if let err = lock.withLock({ _resumeError }) {
            throw err
        }
        guard supportsInPlaceResume else { return false }
        lock.withLock {
            _resumeCount += 1
            _isPausedForProbe = false
            _resumedLocales.append(locale)
            _replayedBufferCounts.append(replayBuffers.count)
        }
        onResumeInPlace(locale, replayBuffers, onUpdate)
        return true
    }
}

private final class B18AutoCaptureDriver: VoiceSpeechCaptureDriver, @unchecked Sendable {
    private let lock = NSLock()
    private let availableLocales: Set<String>
    private let supportsInPlaceResume: Bool
    private let resumeError: Error?

    private var _startedLocales: [Locale] = []
    private var _activeLocale: Locale?
    private var _activeHandle: B18CaptureHandle?
    private var _allHandles: [B18CaptureHandle] = []
    private var _onAudioBuffer: (@Sendable (AVAudioPCMBuffer, SFSpeechAudioBufferRecognitionRequest?) -> Void)?
    private var _onDetailedUpdate: VoiceTimedUpdateHandler?

    init(
        availableLocales: Set<String> = ["en-US", "it-IT", "es-ES", "fr-FR", "de-DE", "ja-JP"],
        supportsInPlaceResume: Bool = true,
        resumeError: Error? = nil
    ) {
        self.availableLocales = Set(availableLocales.map { ZDRVoiceLanguageCatalog.canonicalBCP47($0).lowercased() })
        self.supportsInPlaceResume = supportsInPlaceResume
        self.resumeError = resumeError
    }

    func isOnDeviceAvailable(locale: Locale) -> Bool {
        availableLocales.contains(ZDRVoiceLanguageCatalog.canonicalBCP47(locale.identifier).lowercased())
    }

    func startHardwareCapture(
        locale: Locale,
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer, SFSpeechAudioBufferRecognitionRequest) -> Void,
        onUpdate: @escaping @Sendable (String?, Bool, Error?) -> Void
    ) throws -> any VoiceActiveCaptureHandle {
        try startHardwareCapture(
            locale: locale,
            onAudioBuffer: { buf, req in
                if let req { onBuffer(buf, req) }
            },
            onDetailedUpdate: { text, isFinal, _, _, _, error in
                onUpdate(text, isFinal, error)
            }
        )
    }

    func startHardwareCapture(
        locale: Locale,
        onAudioBuffer: @escaping @Sendable (AVAudioPCMBuffer, SFSpeechAudioBufferRecognitionRequest?) -> Void,
        onDetailedUpdate: @escaping VoiceTimedUpdateHandler
    ) throws -> any VoiceActiveCaptureHandle {
        let handle = B18CaptureHandle(
            supportsInPlaceResume: supportsInPlaceResume,
            resumeError: resumeError,
            onResumeInPlace: { [weak self] newLocale, _, newUpdate in
                self?.lock.withLock {
                    self?._activeLocale = newLocale
                    self?._onDetailedUpdate = newUpdate
                }
            }
        )
        lock.withLock {
            _startedLocales.append(locale)
            _activeLocale = locale
            _activeHandle = handle
            _allHandles.append(handle)
            _onAudioBuffer = onAudioBuffer
            _onDetailedUpdate = onDetailedUpdate
        }
        return handle
    }

    func snapshot() -> (
        startedLocales: [Locale],
        activeLocale: Locale?,
        activeHandle: B18CaptureHandle?,
        handleCount: Int
    ) {
        lock.withLock {
            (_startedLocales, _activeLocale, _activeHandle, _allHandles.count)
        }
    }

    func feedAudioBuffer(_ buffer: AVAudioPCMBuffer) {
        let (handler, isPaused) = lock.withLock {
            (_onAudioBuffer, _activeHandle?.stats.isPausedForProbe ?? false)
        }
        let req: SFSpeechAudioBufferRecognitionRequest? = isPaused ? nil : SFSpeechAudioBufferRecognitionRequest()
        handler?(buffer, req)
    }

    func emitUpdate(
        transcript: String?,
        isFinal: Bool,
        startTime: TimeInterval? = nil,
        endTime: TimeInterval? = nil,
        averageConfidence: Double? = nil,
        error: Error? = nil
    ) {
        let handler = lock.withLock { _onDetailedUpdate }
        handler?(transcript, isFinal, startTime, endTime, averageConfidence, error)
    }
}

private final class B18MockLanguageProber: VoiceLanguageCandidateProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var _probedLocales: [Locale] = []
    private var _inFlightCount = 0
    private var _maxConcurrentProbes = 0
    private var _probeBufferCounts: [Int] = []
    private var _handler: @Sendable (Locale, Int) async -> ZDRVoiceRecognitionSnapshot?

    init(
        handler: @escaping @Sendable (Locale, Int) async -> ZDRVoiceRecognitionSnapshot?
    ) {
        self._handler = handler
    }

    func setHandler(_ handler: @escaping @Sendable (Locale, Int) async -> ZDRVoiceRecognitionSnapshot?) {
        lock.withLock { _handler = handler }
    }

    var stats: (probedLocales: [Locale], maxConcurrentProbes: Int, probeBufferCounts: [Int]) {
        lock.withLock { (_probedLocales, _maxConcurrentProbes, _probeBufferCounts) }
    }

    func probe(
        locale: Locale,
        buffers: [AVAudioPCMBuffer],
        timeoutNanoseconds: UInt64
    ) async -> ZDRVoiceRecognitionSnapshot? {
        let count = buffers.count
        let handler = lock.withLock { () -> (@Sendable (Locale, Int) async -> ZDRVoiceRecognitionSnapshot?) in
            _probedLocales.append(locale)
            _probeBufferCounts.append(count)
            _inFlightCount += 1
            if _inFlightCount > _maxConcurrentProbes {
                _maxConcurrentProbes = _inFlightCount
            }
            return _handler
        }
        defer {
            lock.withLock { _inFlightCount -= 1 }
        }
        return await handler(locale, count)
    }
}

private final class B18AutoVoiceBackendWrapper: VoiceDictationBackend, @unchecked Sendable {
    let inner: AppleSpeechVoiceDictationBackend
    private let lock = NSLock()
    private var _recordedCandidateLists: [[Locale]] = []

    init(inner: AppleSpeechVoiceDictationBackend) {
        self.inner = inner
    }

    var recordedCandidateLists: [[Locale]] {
        lock.withLock { _recordedCandidateLists }
    }

    func isOnDeviceAvailable(locale: Locale) -> Bool {
        inner.isOnDeviceAvailable(locale: locale)
    }

    func requestSpeechAuthorization() async -> Bool { true }
    func requestMicrophoneAuthorization() async -> Bool { true }

    func startCapture(locale: Locale, callbacks: VoiceDictationCallbacks) async throws {
        try await startCapture(locale: locale, automaticLanguageCandidates: [], callbacks: callbacks)
    }

    func startCapture(
        locale: Locale,
        automaticLanguageCandidates: [Locale],
        callbacks: VoiceDictationCallbacks
    ) async throws {
        lock.withLock { _recordedCandidateLists.append(automaticLanguageCandidates) }
        try await inner.startCapture(
            locale: locale,
            automaticLanguageCandidates: automaticLanguageCandidates,
            callbacks: callbacks
        )
    }

    func finishAudioInput() async {
        await inner.finishAudioInput()
    }

    func tearDownCapture() async {
        await inner.tearDownCapture()
    }

    func tearDownCaptureDetached() {
        inner.tearDownCaptureDetached()
    }
}

// MARK: - PCM Buffer Test Factories

private func makeFloatPCMBuffer(
    durationSeconds: Double,
    sampleRate: Double = 16_000,
    amplitude: Float = 0.25,
    channels: AVAudioChannelCount = 1,
    interleaved: Bool = false
) -> AVAudioPCMBuffer {
    let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: sampleRate,
        channels: channels,
        interleaved: interleaved
    )!
    let frameCount = AVAudioFrameCount(max(1, Int(durationSeconds * sampleRate)))
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
    buffer.frameLength = frameCount
    if let data = buffer.floatChannelData {
        let bufferCount = interleaved ? 1 : Int(channels)
        let sampleCount = interleaved ? Int(frameCount) * Int(channels) : Int(frameCount)
        for ch in 0..<bufferCount {
            for i in 0..<sampleCount {
                data[ch][i] = amplitude
            }
        }
    }
    return buffer
}

private func makeInt16PCMBuffer(
    durationSeconds: Double,
    sampleRate: Double = 16_000,
    sampleValue: Int16 = 4096
) -> AVAudioPCMBuffer {
    let format = AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: sampleRate,
        channels: 1,
        interleaved: false
    )!
    let frameCount = AVAudioFrameCount(max(1, Int(durationSeconds * sampleRate)))
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
    buffer.frameLength = frameCount
    if let data = buffer.int16ChannelData {
        for i in 0..<Int(frameCount) {
            data[0][i] = sampleValue
        }
    }
    return buffer
}

private func makeInt32PCMBuffer(
    durationSeconds: Double,
    sampleRate: Double = 16_000,
    sampleValue: Int32 = 100_000
) -> AVAudioPCMBuffer {
    let format = AVAudioFormat(
        commonFormat: .pcmFormatInt32,
        sampleRate: sampleRate,
        channels: 1,
        interleaved: false
    )!
    let frameCount = AVAudioFrameCount(max(1, Int(durationSeconds * sampleRate)))
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
    buffer.frameLength = frameCount
    if let data = buffer.int32ChannelData {
        for i in 0..<Int(frameCount) {
            data[0][i] = sampleValue
        }
    }
    return buffer
}

private func waitUntil(
    timeout: TimeInterval = 5.0,
    _ condition: @escaping @Sendable () -> Bool
) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline {
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
}

@MainActor
private func waitUntilMain(
    timeout: TimeInterval = 5.0,
    _ condition: @MainActor () -> Bool
) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline {
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
}

// MARK: - Build 18 Automatic All-Language Voice Tests

@Suite("Build 18 — Automatic All-Language On-Device Voice Recognition")
struct Build18AutoMultilingualVoiceTests {

    // MARK: 1. ZDRVoiceUtteranceAudioBuffer (RAM Ring, Deep Copy, Eviction, Explicit Zeroization)

    @Test("ZDRVoiceUtteranceAudioBuffer deep-copies PCM, tracks speech activity, evicts & zeroizes oldest buffers, and wipes RAM on clear/deinit")
    func utteranceAudioBufferRingAndZeroization() {
        let ring = ZDRVoiceUtteranceAudioBuffer(maxDurationSeconds: 3.0, speechActivityThreshold: 0.08)

        // Zero-frame buffer is safely ignored
        let emptyFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let emptyBuf = AVAudioPCMBuffer(pcmFormat: emptyFormat, frameCapacity: 16)!
        emptyBuf.frameLength = 0
        ring.append(emptyBuf)
        #expect(ring.bufferCount == 0)
        #expect(ring.snapshot().isEmpty)
        #expect(ring.snapshot(maxDurationSeconds: 0.0).isEmpty)

        // 1. Deep copy independence: mutating caller buffer must not mutate ring's copy!
        let loud1 = makeFloatPCMBuffer(durationSeconds: 1.0, amplitude: 0.30)
        ring.append(loud1)
        loud1.floatChannelData![0][0] = -0.99
        let snap1 = ring.snapshot()
        #expect(snap1.count == 1)
        #expect(abs(snap1[0].floatChannelData![0][0] - 0.30) < 0.0001)
        #expect(abs(ring.totalDurationSeconds - 1.0) < 0.01)
        #expect(abs(ring.speechActiveSeconds - 1.0) < 0.01)

        // 2. Quiet buffer increments totalDurationSeconds but NOT speechActiveSeconds
        let quiet = makeFloatPCMBuffer(durationSeconds: 1.0, amplitude: 0.0001)
        ring.append(quiet)
        #expect(ring.bufferCount == 2)
        #expect(abs(ring.totalDurationSeconds - 2.0) < 0.01)
        #expect(abs(ring.speechActiveSeconds - 1.0) < 0.01)

        // 3. Retain direct reference to slice #1 so we can prove eviction zeroizes its RAM!
        let retainedBeforeEviction = ring.retainedBuffersForTesting()
        let firstStoredBuffer = retainedBeforeEviction[0]
        #expect(abs(firstStoredBuffer.floatChannelData![0][0] - 0.30) < 0.0001)

        // Append 2 more 1.0s loud slices -> exceeds maxDurationSeconds (3.0s) -> evicts slice #1!
        let loud2 = makeFloatPCMBuffer(durationSeconds: 1.0, amplitude: 0.25)
        let loud3 = makeFloatPCMBuffer(durationSeconds: 1.0, amplitude: 0.20)
        ring.append(loud2)
        ring.append(loud3)
        #expect(ring.bufferCount == 3)
        #expect(abs(ring.totalDurationSeconds - 3.0) < 0.01)
        // Remaining slices are [quiet(0), loud2(1s), loud3(1s)] => speechActiveSeconds == 2.0s!
        #expect(abs(ring.speechActiveSeconds - 2.0) < 0.01)

        // Evicted slice #1 must have been explicitly zeroized in RAM!
        #expect(firstStoredBuffer.frameLength == 0)
        for i in 0..<100 {
            #expect(firstStoredBuffer.floatChannelData![0][i] == 0.0)
        }

        // 4. Snapshot with maxDurationSeconds returns latest chronological slices
        let cappedSnap = ring.snapshot(maxDurationSeconds: 2.0)
        #expect(cappedSnap.count == 2)
        #expect(abs(cappedSnap[0].floatChannelData![0][0] - 0.25) < 0.0001)
        #expect(abs(cappedSnap[1].floatChannelData![0][0] - 0.20) < 0.0001)
        // Non-multiple cap stops cleanly before exceeding cap
        let tightCapSnap = ring.snapshot(maxDurationSeconds: 1.5)
        #expect(tightCapSnap.count == 1)

        // 5. Explicit zeroizeAndClear overwrites EVERY raw float sample in retained buffers!
        let retainedAll = ring.retainedBuffersForTesting()
        #expect(retainedAll.count == 3)
        ring.zeroizeAndClear()
        #expect(ring.bufferCount == 0)
        #expect(ring.totalDurationSeconds == 0.0)
        #expect(ring.speechActiveSeconds == 0.0)
        for buf in retainedAll {
            #expect(buf.frameLength == 0)
            let ptr = buf.floatChannelData![0]
            for idx in 0..<Int(buf.frameCapacity) {
                #expect(ptr[idx] == 0.0)
            }
        }

        // 6. Verify Int16, Int32, and Stereo Interleaved Float32 deep copy + zeroize + deinit wipe!
        var leakedRefs: [AVAudioPCMBuffer] = []
        do {
            let scopedRing = ZDRVoiceUtteranceAudioBuffer(maxDurationSeconds: 10.0)
            let int16Buf = makeInt16PCMBuffer(durationSeconds: 0.1, sampleValue: 4096)
            let int32Buf = makeInt32PCMBuffer(durationSeconds: 0.1, sampleValue: 98_765)
            let stereoInterleaved = makeFloatPCMBuffer(
                durationSeconds: 0.1,
                amplitude: 0.4,
                channels: 2,
                interleaved: true
            )
            scopedRing.append(int16Buf, normalizedLevel: 0.5)
            scopedRing.append(int32Buf, normalizedLevel: 0.5)
            scopedRing.append(stereoInterleaved, normalizedLevel: 0.5)
            #expect(scopedRing.bufferCount == 3)
            leakedRefs = scopedRing.retainedBuffersForTesting()
            #expect(leakedRefs[0].int16ChannelData![0][0] == 4096)
            #expect(leakedRefs[1].int32ChannelData![0][0] == 98_765)
            #expect(abs(leakedRefs[2].floatChannelData![0][0] - 0.4) < 0.0001)
        }
        // `scopedRing` deinitialized -> all three formats MUST be zeroized in RAM!
        #expect(leakedRefs[0].int16ChannelData![0][0] == 0)
        #expect(leakedRefs[1].int32ChannelData![0][0] == 0)
        #expect(leakedRefs[2].floatChannelData![0][0] == 0.0)
        #expect(leakedRefs[2].floatChannelData![0][1] == 0.0)
    }

    // MARK: 2. ZDRVoiceLanguageCatalog.automaticCandidateLocales (All Installed Deduplicated & Prioritized)

    @Test("ZDRVoiceLanguageCatalog.automaticCandidateLocales deduplicates 30+ regional variants to 1 per language family and preserves all installed languages in priority order")
    func automaticCandidateLocalesDeduplicationAndOrdering() {
        let installedIdentifiers = [
            "en-US", "en-GB", "en-AU", "en-CA",
            "it-IT", "it-CH",
            "es-ES", "es-MX", "es-US",
            "fr-FR", "fr-CA", "fr-CH",
            "de-DE", "de-AT", "de-CH",
            "pt-BR", "pt-PT",
            "ja-JP", "ko-KR",
            "zh-CN", "zh-TW", "zh-HK",
            "ar-SA", "ar-EG",
            "ru-RU", "uk-UA", "hi-IN",
            "ro-RO", "th-TH", "pl-PL", "ca-ES",
            "nl-NL", "nl-BE", "sv-SE", "nb-NO", "tr-TR",
            "vi-VN", "he-IL", "el-GR", "cs-CZ", "hu-HU",
            "eu-ES", "zu-ZA"
        ]
        let supportedSet = Set(installedIdentifiers.map { Locale(identifier: $0) })

        let ordered = ZDRVoiceLanguageCatalog.automaticCandidateLocales(
            preferredLanguages: ["en-GB", "zh-TW"],
            recentDetectedIdentifiers: ["es-MX", "ja-JP"],
            hintedLanguageCode: "ro",
            supportedLocales: supportedSet,
            onDeviceCheck: { _ in true }
        )

        let ids = ordered.map { ZDRVoiceLanguageCatalog.canonicalBCP47($0.identifier) }
        let normalizedCodes = ordered.map {
            ZDRVoiceLanguageScorer.normalizeLanguageCode(ZDRVoiceLanguageCatalog.languageCode(for: $0))
        }

        // Strictly 1 canonical locale per language family (zero duplicates)
        #expect(Set(normalizedCodes).count == normalizedCodes.count)
        // Exact priority ordering: hint -> recent -> preferred -> globalPriority -> remaining alphabetically
        #expect(ids[0] == "ro-RO") // hintedLanguageCode
        #expect(ids[1] == "es-MX") // recentDetectedIdentifiers[0] (exact regional variant preserved!)
        #expect(ids[2] == "ja-JP") // recentDetectedIdentifiers[1]
        #expect(ids[3] == "en-GB") // preferredLanguages[0] (exact regional variant preserved!)
        #expect(ids[4] == "zh-TW") // preferredLanguages[1] (exact regional variant preserved!)

        // Regional defaults chosen when neither recent nor preferred pinned another region
        #expect(ids.contains("it-IT") && !ids.contains("it-CH"))
        #expect(ids.contains("fr-FR") && !ids.contains("fr-CA"))
        #expect(ids.contains("de-DE") && !ids.contains("de-AT"))
        #expect(ids.contains("pt-BR") && !ids.contains("pt-PT"))
        #expect(ids.contains("ar-SA") && !ids.contains("ar-EG"))
        #expect(ids.contains("nl-NL") && !ids.contains("nl-BE"))

        // Zero truncation: ALL installed languages including smaller/non-global ones are present!
        #expect(ids.contains("th-TH"))
        #expect(ids.contains("pl-PL"))
        #expect(ids.contains("ca-ES"))
        #expect(ids.contains("uk-UA"))
        #expect(ids.contains("eu-ES"))
        #expect(ids.contains("zu-ZA"))
        // Remaining non-global languages appear alphabetically at the tail
        let euIndex = ids.firstIndex(of: "eu-ES")!
        let zuIndex = ids.firstIndex(of: "zu-ZA")!
        #expect(euIndex < zuIndex)

        // Global priority list covers 30+ major languages
        #expect(ZDRVoiceLanguageCatalog.globalPriorityLanguageCodes.count >= 30)

        // Filtering via onDeviceCheck excludes unavailable locales, and empty returns []
        let filtered = ZDRVoiceLanguageCatalog.automaticCandidateLocales(
            supportedLocales: [Locale(identifier: "en-US"), Locale(identifier: "fr-FR")],
            onDeviceCheck: { $0.identifier != "fr-FR" }
        )
        #expect(filtered.map { ZDRVoiceLanguageCatalog.canonicalBCP47($0.identifier) } == ["en-US"])
        let noneAvailable = ZDRVoiceLanguageCatalog.automaticCandidateLocales(
            supportedLocales: [Locale(identifier: "en-US")],
            onDeviceCheck: { _ in false }
        )
        #expect(noneAvailable.isEmpty)
        // Default onDeviceCheck path with bogus locale fails closed cleanly
        #expect(ZDRVoiceLanguageCatalog.automaticCandidateLocales(supportedLocales: [Locale(identifier: "xx-XX")]).isEmpty)

        // Normalization edge cases
        #expect(ZDRVoiceLanguageScorer.normalizeLanguageCode("zh-Hans") == "zh")
        #expect(ZDRVoiceLanguageScorer.normalizeLanguageCode("zh_Hant") == "zh")
        #expect(ZDRVoiceLanguageScorer.normalizeLanguageCode("no") == "nb")
        #expect(ZDRVoiceLanguageScorer.normalizeLanguageCode("nn") == "nb")
        #expect(ZDRVoiceLanguageScorer.normalizeLanguageCode("iw-IL") == "he")
        #expect(ZDRVoiceLanguageScorer.normalizeLanguageCode("in-ID") == "id")
        #expect(ZDRVoiceLanguageScorer.normalizeLanguageCode("   ") == "")
    }

    // MARK: 3. ZDRVoiceLanguageScorer, Word Count, Probe Trigger, Scoring & Selection

    @Test("ZDRVoiceLanguageScorer accurately triggers on NL/script/empty/low-confidence mismatches, skips confident matches, and resists cognate thrashing")
    func languageScorerAndTriggerEvaluation() async {
        // Effective word count handles Latin, empty, CJK, Japanese, Thai, and mixed scripts
        #expect(ZDRVoiceLanguageScorer.effectiveWordCount(for: "   ... !? ") == 0)
        #expect(ZDRVoiceLanguageScorer.effectiveWordCount(for: "Hello world today") == 3)
        #expect(ZDRVoiceLanguageScorer.effectiveWordCount(for: "こんにちは世界今日はいい天気") >= 6)
        #expect(ZDRVoiceLanguageScorer.effectiveWordCount(for: "你好世界今天天气真好") >= 4)
        #expect(ZDRVoiceLanguageScorer.effectiveWordCount(for: "สวัสดีครับสบายดีไหม") >= 5)
        #expect(ZDRVoiceLanguageScorer.effectiveWordCount(for: "AIはすごいですね") >= 4)
        #expect(ZDRVoiceLanguageScorer.effectiveWordCount(for: "東京AI") >= 2)

        let enUS = Locale(identifier: "en-US")

        // 1. Confident English match -> ZERO probing overhead
        let confidentEN = ZDRVoiceRecognitionSnapshot(
            locale: enUS,
            transcript: "Please review the deployment checklist for tomorrow morning",
            averageSegmentConfidence: 0.94,
            speechActiveSeconds: 2.2
        )
        let confidentDecision = ZDRVoiceLanguageScorer.evaluateProbeTrigger(current: confidentEN, isStopCheck: false)
        #expect(confidentDecision.shouldProbe == false)
        #expect(confidentDecision.reason == "confident_match")

        // 2. Non-Latin script mismatch triggers immediately with accurate language hint
        let scriptCases: [(String, String)] = [
            ("こんにちは元気ですか", "ja"),
            ("你好世界今天很好", "zh"),
            ("안녕하세요 반갑습니다", "ko"),
            ("Привет как у тебя дела", "ru"),
            ("Привіт як твої справи сьогодні", "uk"),
            ("مرحبا كيف حالك اليوم", "ar"),
            ("שלום מה שלומך היום", "he"),
            ("Γεια σας τι κάνετε σήμερα", "el"),
            ("नमस्ते आप कैसे हैं आज", "hi"),
            ("สวัสดีครับสบายดีไหมครับ", "th")
        ]
        for (sampleText, expectedHint) in scriptCases {
            let snap = ZDRVoiceRecognitionSnapshot(
                locale: enUS,
                transcript: sampleText,
                averageSegmentConfidence: 0.90,
                speechActiveSeconds: 0.8
            )
            let decision = ZDRVoiceLanguageScorer.evaluateProbeTrigger(current: snap, isStopCheck: false)
            #expect(decision.shouldProbe == true, "Expected script mismatch for \(expectedHint)")
            #expect(decision.reason == "script_mismatch")
            #expect(decision.hintedLanguageCode == expectedHint)

            // Same script on its native locale does NOT trigger script_mismatch and scores high!
            let nativeSnap = ZDRVoiceRecognitionSnapshot(
                locale: Locale(identifier: expectedHint),
                transcript: sampleText,
                averageSegmentConfidence: 0.90,
                speechActiveSeconds: 1.5
            )
            let nativeScore = ZDRVoiceLanguageScorer.score(nativeSnap)
            let wrongScore = ZDRVoiceLanguageScorer.score(snap)
            #expect(nativeScore.compositeScore >= ZDRVoiceLanguageScorer.earlyAcceptThreshold)
            #expect(nativeScore.compositeScore > wrongScore.compositeScore + 0.35)
        }

        // 3. Strong NaturalLanguage mismatch across Romance/Germanic languages on en-US
        let nlCases: [(String, String)] = [
            ("Ciao buongiorno come stai oggi tutto bene", "it"),
            ("Hola buenos días cómo estás hoy amigo", "es"),
            ("Bonjour comment allez-vous aujourd'hui merci beaucoup", "fr"),
            ("Guten Morgen wie geht es dir heute Abend", "de")
        ]
        for (sentence, expectedCode) in nlCases {
            let snap = ZDRVoiceRecognitionSnapshot(
                locale: enUS,
                transcript: sentence,
                averageSegmentConfidence: 0.88,
                speechActiveSeconds: 1.8
            )
            let decision = ZDRVoiceLanguageScorer.evaluateProbeTrigger(current: snap, isStopCheck: false)
            #expect(decision.shouldProbe == true, "Expected NL mismatch for \(expectedCode)")
            #expect(decision.reason == "nl_mismatch")
            #expect(decision.hintedLanguageCode == expectedCode)
        }

        // 4. Active speech with empty transcript (live vs stop check thresholds)
        let earlyEmpty = ZDRVoiceRecognitionSnapshot(locale: enUS, transcript: "", averageSegmentConfidence: nil, speechActiveSeconds: 0.65)
        #expect(ZDRVoiceLanguageScorer.evaluateProbeTrigger(current: earlyEmpty, isStopCheck: false).shouldProbe == false)
        let stopEmpty = ZDRVoiceLanguageScorer.evaluateProbeTrigger(current: earlyEmpty, isStopCheck: true)
        #expect(stopEmpty.shouldProbe == true)
        #expect(stopEmpty.reason == "speech_without_text")

        let longEmpty = ZDRVoiceRecognitionSnapshot(locale: enUS, transcript: "", averageSegmentConfidence: nil, speechActiveSeconds: 1.35)
        let longEmptyDecision = ZDRVoiceLanguageScorer.evaluateProbeTrigger(current: longEmpty, isStopCheck: false)
        #expect(longEmptyDecision.shouldProbe == true)
        #expect(longEmptyDecision.reason == "speech_without_text")

        // 5. Low acoustic confidence trigger
        let lowConfSnap = ZDRVoiceRecognitionSnapshot(
            locale: enUS,
            transcript: "chow comb stay",
            averageSegmentConfidence: 0.52,
            speechActiveSeconds: 1.5
        )
        let lowConfDecision = ZDRVoiceLanguageScorer.evaluateProbeTrigger(current: lowConfSnap, isStopCheck: false)
        #expect(lowConfDecision.shouldProbe == true)
        #expect(lowConfDecision.reason == "low_acoustic_confidence")

        // 6. Low NL fit with nil acoustic confidence (e.g. gibberish/ambiguous foreign tokens)
        let lowNLSnap = ZDRVoiceRecognitionSnapshot(
            locale: enUS,
            transcript: "qzxv plmk wntr",
            averageSegmentConfidence: nil,
            speechActiveSeconds: 1.5
        )
        let lowNLDecision = ZDRVoiceLanguageScorer.evaluateProbeTrigger(current: lowNLSnap, isStopCheck: false)
        #expect(lowNLDecision.shouldProbe == true)
        #expect(lowNLDecision.reason == "low_nl_fit" || lowNLDecision.reason == "nl_mismatch")

        // 7. Scoring empty transcript & mismatch penalty & candidate selection stability
        let emptyScore = ZDRVoiceLanguageScorer.score(earlyEmpty)
        #expect(emptyScore.compositeScore == 0.0)
        #expect(ZDRVoiceLanguageScorer.detectLanguageHypotheses(for: "   ").isEmpty)

        // Italian spoken while en-US active -> mismatch penalty lowers en-US, it-IT decisively wins
        let enMismatchedScore = ZDRVoiceLanguageScorer.score(
            ZDRVoiceRecognitionSnapshot(
                locale: enUS,
                transcript: "Ciao buongiorno come stai oggi tutto bene",
                averageSegmentConfidence: 0.55,
                speechActiveSeconds: 2.0
            )
        )
        let itMatchedScore = ZDRVoiceLanguageScorer.score(
            ZDRVoiceRecognitionSnapshot(
                locale: Locale(identifier: "it-IT"),
                transcript: "Ciao buongiorno come stai oggi tutto bene",
                averageSegmentConfidence: 0.94,
                speechActiveSeconds: 2.0
            )
        )
        #expect(itMatchedScore.compositeScore >= ZDRVoiceLanguageScorer.earlyAcceptThreshold)
        #expect(itMatchedScore.compositeScore > enMismatchedScore.compositeScore + 0.30)

        // Cognate thrash prevention: candidate within minimumImprovementMargin keeps baseline!
        let cognateBaseline = ZDRVoiceLanguageScore(
            locale: enUS,
            transcript: "hotel",
            compositeScore: 0.74,
            nlLanguageProbability: 0.60,
            acousticConfidence: 0.84,
            coverageScore: 1.0,
            detectedDominantLanguage: "en"
        )
        let cognateMarginal = ZDRVoiceLanguageScore(
            locale: Locale(identifier: "fr-FR"),
            transcript: "hôtel",
            compositeScore: 0.80,
            nlLanguageProbability: 0.68,
            acousticConfidence: 0.86,
            coverageScore: 1.0,
            detectedDominantLanguage: "fr"
        )
        let keptBaseline = ZDRVoiceLanguageScorer.selectBestCandidate(
            baseline: cognateBaseline,
            candidates: [cognateMarginal]
        )
        #expect(keptBaseline.locale == enUS)

        // Decisive improvement switches cleanly; ties preserve priority order; empty baseline requires >= 0.35
        let decisiveWinner = ZDRVoiceLanguageScore(
            locale: Locale(identifier: "it-IT"),
            transcript: "Ciao come stai oggi",
            compositeScore: 0.94,
            nlLanguageProbability: 0.99,
            acousticConfidence: 0.95,
            coverageScore: 1.0,
            detectedDominantLanguage: "it"
        )
        let tieRunnerUp = ZDRVoiceLanguageScore(
            locale: Locale(identifier: "es-ES"),
            transcript: "Hola como estas hoy",
            compositeScore: 0.94,
            nlLanguageProbability: 0.99,
            acousticConfidence: 0.95,
            coverageScore: 1.0,
            detectedDominantLanguage: "es"
        )
        #expect(
            ZDRVoiceLanguageScorer.selectBestCandidate(
                baseline: cognateBaseline,
                candidates: [cognateMarginal, decisiveWinner, tieRunnerUp]
            ).locale == Locale(identifier: "it-IT")
        )
        let weakRecovery = ZDRVoiceLanguageScore(
            locale: Locale(identifier: "fr-FR"),
            transcript: "a",
            compositeScore: 0.20,
            nlLanguageProbability: 0.10,
            acousticConfidence: 0.30,
            coverageScore: 0.25,
            detectedDominantLanguage: nil
        )
        #expect(ZDRVoiceLanguageScorer.selectBestCandidate(baseline: emptyScore, candidates: [weakRecovery]).locale == enUS)
        #expect(ZDRVoiceLanguageScorer.selectBestCandidate(baseline: emptyScore, candidates: [decisiveWinner]).locale == Locale(identifier: "it-IT"))
        #expect(ZDRVoiceLanguageScorer.selectBestCandidate(baseline: cognateBaseline, candidates: []).locale == enUS)

        // Helper coverage: averageSegmentConfidence & VoiceProbeContinuationTracker & empty Apple prober
        #expect(ZDRVoiceDictationHelpers.averageSegmentConfidence(from: nil) == nil)
        #expect(ZDRVoiceDictationHelpers.averageSegmentConfidence(fromValues: []) == nil)
        #expect(ZDRVoiceDictationHelpers.averageSegmentConfidence(fromValues: [0.0, 0.0]) == nil)
        #expect(abs((ZDRVoiceDictationHelpers.averageSegmentConfidence(fromValues: [0.0, 0.8, 0.9]) ?? 0) - 0.85) < 0.0001)

        let cancelFired = B18LockedBox(0)
        let trackedSnap = await withCheckedContinuation { cont in
            let tracker = VoiceProbeContinuationTracker(
                locale: Locale(identifier: "it-IT"),
                audioDurationSeconds: 1.2,
                continuation: cont
            )
            tracker.attachCancelHandler { cancelFired.modify { $0 += 1 } }
            tracker.recordUpdate(transcript: "Ciao", averageConfidence: 0.75, isFinal: false, hasError: false)
            tracker.recordUpdate(transcript: "Ciao mondo", averageConfidence: 0.92, isFinal: true, hasError: false)
            tracker.recordUpdate(transcript: "ignored", averageConfidence: 0.1, isFinal: true, hasError: true)
            tracker.attachCancelHandler { cancelFired.modify { $0 += 1 } }
        }
        #expect(trackedSnap?.transcript == "Ciao mondo")
        #expect(trackedSnap?.averageSegmentConfidence == 0.92)
        #expect(cancelFired.get() == 2)

        let nilTrackedSnap = await withCheckedContinuation { cont in
            let tracker = VoiceProbeContinuationTracker(
                locale: Locale(identifier: "en-US"),
                audioDurationSeconds: 0.5,
                continuation: cont
            )
            tracker.recordUpdate(transcript: nil, averageConfidence: nil, isFinal: false, hasError: true)
        }
        #expect(nilTrackedSnap == nil)

        let appleProber = AppleSpeechLanguageCandidateProber()
        let emptyProbeRes = await appleProber.probe(locale: enUS, buffers: [], timeoutNanoseconds: 50_000_000)
        #expect(emptyProbeRes == nil)

        // Accumulator replaceCurrentUtterance preserves baseDraft & committedSegments
        var acc = ZDRVoiceTranscriptAccumulator(baseDraft: "Notes:")
        _ = acc.applyFinal("First sentence.")
        _ = acc.applyPartial("chow comb stay", segmentStartTime: 0.1, segmentEndTime: 0.9)
        let replaced = acc.replaceCurrentUtterance("Ciao come stai oggi")
        #expect(replaced == "Notes: First sentence. Ciao come stai oggi")
        #expect(acc.lastSegmentStartTime == nil)
        #expect(acc.lastSegmentEndTime == nil)
        #expect(acc.committedSegments == ["First sentence."])
    }

    // MARK: 4. End-to-End English iPhone -> Italian Mid-Utterance Seamless Switch + Replay + MRU

    @Test("End-to-end: English iPhone speaking Italian triggers mid-utterance probe, switches in-place with zero dropped audio, updates Auto · IT badge & MRU")
    @MainActor
    func endToEndMidUtteranceEnglishToItalianSwitch() async throws {
        let suite = "sh.zdr.b18.mid.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let supported: Set<Locale> = [
            Locale(identifier: "en-US"),
            Locale(identifier: "it-IT"),
            Locale(identifier: "es-ES"),
            Locale(identifier: "fr-FR"),
            Locale(identifier: "de-DE"),
            Locale(identifier: "ja-JP")
        ]

        let driver = B18AutoCaptureDriver()
        let audioCtrl = B18AudioSessionController()
        let probeStarted = B18LockedBox(false)
        let allowProbeToFinish = B18LockedBox(false)

        let prober = B18MockLanguageProber { locale, _ in
            probeStarted.modify { $0 = true }
            while !allowProbeToFinish.get() {
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
            let code = ZDRVoiceLanguageCatalog.languageCode(for: locale)
            if code == "IT" {
                return ZDRVoiceRecognitionSnapshot(
                    locale: locale,
                    transcript: "Ciao come stai oggi",
                    averageSegmentConfidence: 0.95,
                    speechActiveSeconds: 1.8
                )
            }
            return ZDRVoiceRecognitionSnapshot(
                locale: locale,
                transcript: "unrelated",
                averageSegmentConfidence: 0.30,
                speechActiveSeconds: 1.8
            )
        }

        let innerBackend = AppleSpeechVoiceDictationBackend(
            audioSessionController: audioCtrl,
            captureDriver: driver,
            autoRestartOnFinal: true,
            candidateProber: prober,
            perCandidateProbeTimeoutNanoseconds: 250_000_000,
            totalProbeBudgetNanoseconds: 1_500_000_000
        )
        let backendWrapper = B18AutoVoiceBackendWrapper(inner: innerBackend)
        let engine = OnDeviceVoiceDictationEngine(backend: backendWrapper, stopFlushTimeoutNanoseconds: 250_000_000)

        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            voiceDictationEngine: engine,
            preferredLanguagesProvider: { ["en-US"] },
            supportedVoiceLocalesProvider: { supported }
        )

        #expect(coord.voiceLanguageSelection == .automatic)
        #expect(coord.voiceLanguageBadgeLabel == "Auto · EN")
        #expect(coord.detectedVoiceLocale == nil)

        coord.composerDraft = "Nota:"
        coord.toggleVoiceDictation()
        await waitUntil { driver.snapshot().startedLocales.count == 1 }
        #expect(ZDRVoiceLanguageCatalog.canonicalBCP47(driver.snapshot().startedLocales[0].identifier) == "en-US")
        #expect(backendWrapper.recordedCandidateLists.first?.count == 6)

        // Feed 1.0s of spoken audio (2 x 0.5s) before first partial arrives, matching realistic live streaming
        for _ in 0..<2 {
            driver.feedAudioBuffer(makeFloatPCMBuffer(durationSeconds: 0.5, amplitude: 0.25))
        }

        // English recognizer outputs Italian words -> triggers NL mismatch probe hinting "it"
        driver.emitUpdate(
            transcript: "Ciao come stai oggi",
            isFinal: false,
            startTime: 0.0,
            endTime: 1.0,
            averageConfidence: 0.45
        )
        await waitUntil { probeStarted.get() }

        // While probe is running, handle MUST be paused (zero concurrent speech tasks -> zero code 209!)
        // AND AVAudioEngine tap STILL records live audio spoken during the probe!
        let handle = try #require(driver.snapshot().activeHandle)
        #expect(handle.stats.pauseCount == 1)
        #expect(handle.stats.stopCount == 0)
        driver.feedAudioBuffer(makeFloatPCMBuffer(durationSeconds: 0.5, amplitude: 0.30))

        // Let probe finish
        allowProbeToFinish.modify { $0 = true }

        await waitUntilMain(timeout: 12.0) {
            coord.voiceLanguageBadgeLabel == "Auto · IT"
                && coord.composerDraft == "Nota: Ciao come stai oggi"
                && handle.stats.resumeCount == 1
        }

        // Verify sequential early-accept (hinted it-IT probed first & accepted immediately!),
        // in-place task resume with ALL 3 buffers (2 pre-probe + 1 mid-probe) replayed!
        let probeStats = prober.stats
        #expect(probeStats.maxConcurrentProbes == 1)
        #expect(probeStats.probedLocales.count == 1)
        #expect(probeStats.probedLocales.first.map { ZDRVoiceLanguageCatalog.canonicalBCP47($0.identifier) } == "it-IT")

        let handleStats = handle.stats
        #expect(handleStats.resumeCount == 1)
        #expect(handleStats.stopCount == 0) // AVAudioEngine NEVER stopped!
        #expect(handleStats.replayedBufferCounts == [3]) // All 3 chunks replayed!
        #expect(handleStats.resumedLocales.first.map { ZDRVoiceLanguageCatalog.canonicalBCP47($0.identifier) } == "it-IT")

        // Verify Coordinator UI state + MRU persistence
        #expect(coord.detectedVoiceLocale.map { ZDRVoiceLanguageCatalog.canonicalBCP47($0.identifier) } == "it-IT")
        #expect(coord.voiceLanguageBadgeLabel == "Auto · IT")
        #expect(coord.recentDetectedVoiceLocales == ["it-IT"])
        #expect(defaults.stringArray(forKey: "sh.zdr.recentVoiceLocales") == ["it-IT"])

        // Live Italian recognizer continues smoothly from replayed audio!
        driver.emitUpdate(
            transcript: "Ciao come stai oggi amico",
            isFinal: false,
            startTime: 0.0,
            endTime: 2.1,
            averageConfidence: 0.96
        )
        await waitUntilMain { coord.composerDraft == "Nota: Ciao come stai oggi amico" }
        #expect(coord.composerDraft == "Nota: Ciao come stai oggi amico")

        // Stop cleanly
        coord.stopVoiceDictation()
        await waitUntil { handle.stats.stopCount >= 1 }
        driver.emitUpdate(
            transcript: "Ciao come stai oggi amico.",
            isFinal: true,
            startTime: 0.0,
            endTime: 2.2,
            averageConfidence: 0.96
        )
        await coord.waitForDictationIdleForTesting()
        #expect(coord.composerDraft == "Nota: Ciao come stai oggi amico.")
        #expect(!coord.isDictating)
    }

    // MARK: 5. Pause-Boundary Multilingual Code-Switching (English -> Italian -> Spanish)

    @Test("Pause-boundary multilingual code-switching preserves all three sentences across English, Italian, and Spanish in one recording")
    @MainActor
    func pauseBoundaryMultilingualCodeSwitching() async throws {
        let suite = "sh.zdr.b18.multi.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let supported: Set<Locale> = [
            Locale(identifier: "en-US"),
            Locale(identifier: "it-IT"),
            Locale(identifier: "es-ES"),
            Locale(identifier: "fr-FR")
        ]

        let driver = B18AutoCaptureDriver()
        let prober = B18MockLanguageProber { locale, _ in
            let code = ZDRVoiceLanguageCatalog.languageCode(for: locale)
            switch code {
            case "IT":
                return ZDRVoiceRecognitionSnapshot(
                    locale: locale,
                    transcript: "Buongiorno come stai oggi",
                    averageSegmentConfidence: 0.95,
                    speechActiveSeconds: 1.6
                )
            case "ES":
                return ZDRVoiceRecognitionSnapshot(
                    locale: locale,
                    transcript: "Hola buenos días amigos",
                    averageSegmentConfidence: 0.96,
                    speechActiveSeconds: 1.6
                )
            default:
                return nil
            }
        }

        let innerBackend = AppleSpeechVoiceDictationBackend(
            audioSessionController: B18AudioSessionController(),
            captureDriver: driver,
            autoRestartOnFinal: true,
            candidateProber: prober,
            perCandidateProbeTimeoutNanoseconds: 200_000_000,
            totalProbeBudgetNanoseconds: 1_000_000_000
        )
        let engine = OnDeviceVoiceDictationEngine(
            backend: B18AutoVoiceBackendWrapper(inner: innerBackend),
            stopFlushTimeoutNanoseconds: 200_000_000
        )
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            voiceDictationEngine: engine,
            preferredLanguagesProvider: { ["en-US"] },
            supportedVoiceLocalesProvider: { supported }
        )

        coord.toggleVoiceDictation()
        await waitUntil { driver.snapshot().handleCount == 1 }

        // Sentence 1: Confident English -> ZERO probes, then silence-pause isFinal restarts handle #2
        driver.feedAudioBuffer(makeFloatPCMBuffer(durationSeconds: 0.8, amplitude: 0.25))
        driver.emitUpdate(transcript: "Hello everyone welcome back", isFinal: false, averageConfidence: 0.95)
        driver.feedAudioBuffer(makeFloatPCMBuffer(durationSeconds: 0.7, amplitude: 0.25))
        await waitUntilMain { coord.composerDraft == "Hello everyone welcome back" }
        #expect(prober.stats.probedLocales.isEmpty)

        driver.emitUpdate(transcript: "Hello everyone welcome back.", isFinal: true, averageConfidence: 0.96)
        await waitUntil { driver.snapshot().handleCount == 2 }
        await waitUntilMain { coord.composerDraft == "Hello everyone welcome back." }

        // Sentence 2: User switches to Italian after pause -> probe detects it-IT!
        driver.feedAudioBuffer(makeFloatPCMBuffer(durationSeconds: 0.8, amplitude: 0.25))
        driver.emitUpdate(transcript: "Buongiorno come stai oggi", isFinal: false, averageConfidence: 0.42)
        await waitUntilMain {
            coord.voiceLanguageBadgeLabel == "Auto · IT"
                && coord.composerDraft == "Hello everyone welcome back. Buongiorno come stai oggi"
        }
        await waitUntil { (driver.snapshot().activeHandle?.stats.resumeCount ?? 0) == 1 }

        // Silence-pause isFinal commits Italian sentence and restarts handle #3 on it-IT!
        driver.emitUpdate(transcript: "Buongiorno come stai oggi.", isFinal: true, averageConfidence: 0.95)
        await waitUntil { driver.snapshot().handleCount == 3 }
        #expect(ZDRVoiceLanguageCatalog.canonicalBCP47(driver.snapshot().startedLocales.last!.identifier) == "it-IT")

        // Sentence 3: User switches to Spanish after pause -> probe detects es-ES!
        driver.feedAudioBuffer(makeFloatPCMBuffer(durationSeconds: 0.8, amplitude: 0.25))
        driver.emitUpdate(transcript: "Hola buenos días amigos", isFinal: false, averageConfidence: 0.44)
        await waitUntilMain {
            coord.voiceLanguageBadgeLabel == "Auto · ES"
                && coord.composerDraft == "Hello everyone welcome back. Buongiorno come stai oggi. Hola buenos días amigos"
        }
        await waitUntil { (driver.snapshot().activeHandle?.stats.resumeCount ?? 0) == 1 }

        // Stop dictation cleanly
        coord.stopVoiceDictation()
        let h3 = try #require(driver.snapshot().activeHandle)
        await waitUntil { h3.stats.stopCount >= 1 }
        driver.emitUpdate(transcript: "Hola buenos días amigos.", isFinal: true, averageConfidence: 0.96)
        await coord.waitForDictationIdleForTesting()

        #expect(coord.composerDraft == "Hello everyone welcome back. Buongiorno come stai oggi. Hola buenos días amigos.")
        #expect(coord.recentDetectedVoiceLocales == ["es-ES", "it-IT"])
    }

    // MARK: 6. Short 1-Second Utterance + Immediate Stop (Stop-Time Probe)

    @Test("Short 1-second French utterance followed immediately by stopDictation runs stop-time probe and returns French transcript")
    @MainActor
    func shortUtteranceStopTimeProbeFrench() async throws {
        let suite = "sh.zdr.b18.stop.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let supported: Set<Locale> = [
            Locale(identifier: "en-US"),
            Locale(identifier: "fr-FR"),
            Locale(identifier: "es-ES")
        ]

        let driver = B18AutoCaptureDriver()
        let prober = B18MockLanguageProber { locale, _ in
            if ZDRVoiceLanguageCatalog.languageCode(for: locale) == "FR" {
                return ZDRVoiceRecognitionSnapshot(
                    locale: locale,
                    transcript: "Bonjour comment allez-vous",
                    averageSegmentConfidence: 0.94,
                    speechActiveSeconds: 0.8
                )
            }
            return nil
        }

        let innerBackend = AppleSpeechVoiceDictationBackend(
            audioSessionController: B18AudioSessionController(),
            captureDriver: driver,
            autoRestartOnFinal: true,
            candidateProber: prober,
            perCandidateProbeTimeoutNanoseconds: 200_000_000,
            totalProbeBudgetNanoseconds: 1_000_000_000
        )
        let engine = OnDeviceVoiceDictationEngine(
            backend: B18AutoVoiceBackendWrapper(inner: innerBackend),
            stopFlushTimeoutNanoseconds: 200_000_000
        )
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            voiceDictationEngine: engine,
            preferredLanguagesProvider: { ["en-US"] },
            supportedVoiceLocalesProvider: { supported }
        )

        coord.toggleVoiceDictation()
        await waitUntil { driver.snapshot().handleCount == 1 }

        // Only 0.8s of speech with low-confidence gibberish (below live 1.3s threshold, above stop 0.45s threshold!)
        driver.feedAudioBuffer(makeFloatPCMBuffer(durationSeconds: 0.8, amplitude: 0.30))
        driver.emitUpdate(transcript: "bone shore", isFinal: false, averageConfidence: 0.41)
        await waitUntilMain { coord.composerDraft == "bone shore" }
        // Live probe did NOT trigger yet
        #expect(prober.stats.probedLocales.isEmpty)

        // User immediately taps Stop -> stop-time probe triggers inside finishAudioInput!
        coord.stopVoiceDictation()
        await coord.waitForDictationIdleForTesting()

        #expect(coord.composerDraft == "Bonjour comment allez-vous")
        #expect(coord.voiceLanguageBadgeLabel == "Auto · FR")
        #expect(coord.recentDetectedVoiceLocales == ["fr-FR"])
        #expect(prober.stats.maxConcurrentProbes == 1)
        #expect(driver.snapshot().activeHandle?.stats.cancelCount ?? 0 >= 1)
    }

    // MARK: 7. Fixed Language Override NEVER Probes + Burn All + Relaunch MRU

    @Test("Fixed language override never probes, relaunch restores recentDetectedVoiceLocales, and Burn All wipes all voice locale history")
    @MainActor
    func fixedLanguageNeverProbesAndBurnAllWipesHistory() async throws {
        let suite = "sh.zdr.b18.fixed.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let supported: Set<Locale> = [
            Locale(identifier: "en-US"),
            Locale(identifier: "de-DE"),
            Locale(identifier: "it-IT"),
            Locale(identifier: "fr-FR")
        ]

        let driver = B18AutoCaptureDriver()
        let prober = B18MockLanguageProber { locale, _ in
            ZDRVoiceRecognitionSnapshot(
                locale: locale,
                transcript: "Should never be probed",
                averageSegmentConfidence: 0.99,
                speechActiveSeconds: 2.0
            )
        }
        let innerBackend = AppleSpeechVoiceDictationBackend(
            audioSessionController: B18AudioSessionController(),
            captureDriver: driver,
            autoRestartOnFinal: true,
            candidateProber: prober
        )
        let wrapper = B18AutoVoiceBackendWrapper(inner: innerBackend)
        let engine = OnDeviceVoiceDictationEngine(backend: wrapper, stopFlushTimeoutNanoseconds: 100_000_000)

        // Pre-seed UserDefaults with > 8 locales + duplicates to verify relaunch deduplication & cap-at-8
        defaults.set(
            ["it_IT", "it-IT", "fr-FR", "es-ES", "de-DE", "ja-JP", "ko-KR", "pt-BR", "nl-NL", "ru-RU", "  "],
            forKey: "sh.zdr.recentVoiceLocales"
        )

        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            voiceDictationEngine: engine,
            preferredLanguagesProvider: { ["en-US"] },
            supportedVoiceLocalesProvider: { supported }
        )

        // Restored MRU list is canonicalized, deduplicated, and capped at 8; resolvedVoiceLocale prioritizes MRU!
        #expect(coord.recentDetectedVoiceLocales.count == 8)
        #expect(coord.recentDetectedVoiceLocales.first == "it-IT")
        #expect(ZDRVoiceLanguageCatalog.canonicalBCP47(coord.resolvedVoiceLocale.identifier) == "it-IT")
        #expect(coord.voiceLanguageBadgeLabel == "Auto · IT")

        // Switch to fixed German -> clears detectedVoiceLocale and NEVER passes automatic candidates!
        coord.setVoiceLanguage(.fixed("de-DE"))
        #expect(coord.detectedVoiceLocale == nil)
        #expect(coord.voiceLanguageBadgeLabel == "DE")

        coord.toggleVoiceDictation()
        await waitUntil { driver.snapshot().handleCount == 1 }
        #expect(wrapper.recordedCandidateLists.last?.isEmpty == true)

        // Feed audio & Italian text with low confidence + stop -> prober MUST NEVER be invoked!
        driver.feedAudioBuffer(makeFloatPCMBuffer(durationSeconds: 1.5, amplitude: 0.30))
        driver.emitUpdate(transcript: "Ciao buongiorno come stai oggi", isFinal: false, averageConfidence: 0.35)
        await waitUntilMain { coord.composerDraft == "Ciao buongiorno come stai oggi" }
        coord.stopVoiceDictation()
        await coord.waitForDictationIdleForTesting()
        #expect(prober.stats.probedLocales.isEmpty)

        // Burn All clears detectedVoiceLocale, recentDetectedVoiceLocales, and UserDefaults key!
        coord.setVoiceLanguage(.automatic)
        await coord.burnAllSessions()
        #expect(coord.detectedVoiceLocale == nil)
        #expect(coord.recentDetectedVoiceLocales.isEmpty)
        #expect(defaults.object(forKey: "sh.zdr.recentVoiceLocales") == nil)
    }

    // MARK: 8. Edge Cases: Speech-Without-Text, Baseline-Wins No-Flicker, Stop-During-Probe & Driver Fallback

    @Test("Handles speech-without-text trigger, baseline-wins resume without UI flicker, stop during in-flight probe, and fallback driver restart")
    func backendProbingEdgeCases() async throws {
        // 1. Speech-without-text (1.3s audio, zero transcript) triggers probe & switches to Japanese
        let driver1 = B18AutoCaptureDriver()
        let prober1 = B18MockLanguageProber { locale, _ in
            if ZDRVoiceLanguageCatalog.languageCode(for: locale) == "JA" {
                return ZDRVoiceRecognitionSnapshot(
                    locale: locale,
                    transcript: "こんにちは元気ですか",
                    averageSegmentConfidence: 0.93,
                    speechActiveSeconds: 1.4
                )
            }
            return nil
        }
        let backend1 = AppleSpeechVoiceDictationBackend(
            audioSessionController: B18AudioSessionController(),
            captureDriver: driver1,
            autoRestartOnFinal: true,
            candidateProber: prober1,
            perCandidateProbeTimeoutNanoseconds: 200_000_000,
            totalProbeBudgetNanoseconds: 1_000_000_000
        )
        let detected1 = B18LockedBox<[Locale]>([])
        let revised1 = B18LockedBox<[String]>([])
        let cbs1 = VoiceDictationCallbacks(
            onStarted: {},
            onAudioLevel: { _ in },
            onPartial: { _ in },
            onFinal: { _ in },
            onDetectedLocale: { loc in detected1.modify { $0.append(loc) } },
            onRevisedSegment: { txt in revised1.modify { $0.append(txt) } },
            onError: { _ in },
            onFinished: {}
        )
        try await backend1.startCapture(
            locale: Locale(identifier: "en-US"),
            automaticLanguageCandidates: [Locale(identifier: "en-US"), Locale(identifier: "ja-JP")],
            callbacks: cbs1
        )
        // Feed 1.4s of loud speech with NO transcript updates -> speech_without_text triggers automatically!
        driver1.feedAudioBuffer(makeFloatPCMBuffer(durationSeconds: 0.7, amplitude: 0.30))
        driver1.feedAudioBuffer(makeFloatPCMBuffer(durationSeconds: 0.7, amplitude: 0.30))
        await waitUntil { !revised1.get().isEmpty && (driver1.snapshot().activeHandle?.stats.resumeCount ?? 0) == 1 }
        #expect(detected1.get().map { ZDRVoiceLanguageCatalog.canonicalBCP47($0.identifier) } == ["ja-JP"])
        #expect(revised1.get() == ["こんにちは元気ですか"])
        await backend1.tearDownCapture()

        // 2. Baseline-wins probe keeps active locale with ZERO detectedLocale/revisedSegment flicker
        //    AND fallback driver restart path works when handle returns false from resumeRecognitionAfterProbe!
        let driver2 = B18AutoCaptureDriver(supportsInPlaceResume: false)
        let prober2 = B18MockLanguageProber { _, _ in
            // Candidates return empty -> baseline wins!
            return nil
        }
        let backend2 = AppleSpeechVoiceDictationBackend(
            audioSessionController: B18AudioSessionController(),
            captureDriver: driver2,
            autoRestartOnFinal: true,
            candidateProber: prober2,
            perCandidateProbeTimeoutNanoseconds: 150_000_000,
            totalProbeBudgetNanoseconds: 800_000_000
        )
        let detected2 = B18LockedBox<[Locale]>([])
        let revised2 = B18LockedBox<[String]>([])
        let cbs2 = VoiceDictationCallbacks(
            onStarted: {},
            onAudioLevel: { _ in },
            onPartial: { _ in },
            onFinal: { _ in },
            onDetectedLocale: { loc in detected2.modify { $0.append(loc) } },
            onRevisedSegment: { txt in revised2.modify { $0.append(txt) } },
            onError: { _ in },
            onFinished: {}
        )
        try await backend2.startCapture(
            locale: Locale(identifier: "en-US"),
            automaticLanguageCandidates: [Locale(identifier: "en-US"), Locale(identifier: "it-IT")],
            callbacks: cbs2
        )
        driver2.feedAudioBuffer(makeFloatPCMBuffer(durationSeconds: 0.8, amplitude: 0.30))
        driver2.emitUpdate(transcript: "somewhat muffled", isFinal: false, averageConfidence: 0.50)
        driver2.feedAudioBuffer(makeFloatPCMBuffer(durationSeconds: 0.7, amplitude: 0.30))
        driver2.emitUpdate(transcript: "somewhat muffled words", isFinal: false, averageConfidence: 0.50)
        // Fallback driver restart increments handleCount from 1 to 2 on en-US!
        await waitUntil { driver2.snapshot().handleCount == 2 }
        #expect(detected2.get().isEmpty)
        #expect(revised2.get().isEmpty)
        #expect(ZDRVoiceLanguageCatalog.canonicalBCP47(driver2.snapshot().startedLocales.last!.identifier) == "en-US")
        await backend2.tearDownCapture()

        // 3. User calls finishAudioInput() WHILE a mid-utterance probe is in-flight -> awaits probe & flushes winner cleanly!
        let driver3 = B18AutoCaptureDriver()
        let probe3Started = B18LockedBox(false)
        let probe3Release = B18LockedBox(false)
        let prober3 = B18MockLanguageProber { locale, _ in
            probe3Started.modify { $0 = true }
            while !probe3Release.get() {
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
            return ZDRVoiceRecognitionSnapshot(
                locale: locale,
                transcript: "Ciao amico mio",
                averageSegmentConfidence: 0.94,
                speechActiveSeconds: 1.5
            )
        }
        let backend3 = AppleSpeechVoiceDictationBackend(
            audioSessionController: B18AudioSessionController(),
            captureDriver: driver3,
            autoRestartOnFinal: true,
            candidateProber: prober3,
            perCandidateProbeTimeoutNanoseconds: 250_000_000,
            totalProbeBudgetNanoseconds: 1_000_000_000
        )
        let finals3 = B18LockedBox<[String]>([])
        let finished3 = B18LockedBox(0)
        let cbs3 = VoiceDictationCallbacks(
            onStarted: {},
            onAudioLevel: { _ in },
            onPartial: { _ in },
            onFinal: { t in finals3.modify { $0.append(t) } },
            onError: { _ in },
            onFinished: { finished3.modify { $0 += 1 } }
        )
        try await backend3.startCapture(
            locale: Locale(identifier: "en-US"),
            automaticLanguageCandidates: [Locale(identifier: "en-US"), Locale(identifier: "it-IT")],
            callbacks: cbs3
        )
        driver3.feedAudioBuffer(makeFloatPCMBuffer(durationSeconds: 0.8, amplitude: 0.30))
        driver3.emitUpdate(transcript: "Ciao amico mio", isFinal: false, averageConfidence: 0.45)
        await waitUntil { probe3Started.get() }

        let finishTask = Task { await backend3.finishAudioInput() }
        try await Task.sleep(nanoseconds: 20_000_000)
        probe3Release.modify { $0 = true }
        await finishTask.value
        #expect(finals3.get() == ["Ciao amico mio"])
        #expect(finished3.get() == 1)

        // 4. Resume error during mid-utterance probe surfaces clean error callback
        let driver4 = B18AutoCaptureDriver(resumeError: ZDRVoiceDictationError.onDeviceRecognitionUnavailable)
        let prober4 = B18MockLanguageProber { locale, _ in
            ZDRVoiceRecognitionSnapshot(locale: locale, transcript: "Ciao come stai", averageSegmentConfidence: 0.95, speechActiveSeconds: 1.5)
        }
        let backend4 = AppleSpeechVoiceDictationBackend(
            audioSessionController: B18AudioSessionController(),
            captureDriver: driver4,
            autoRestartOnFinal: true,
            candidateProber: prober4
        )
        let errors4 = B18LockedBox<[ZDRVoiceDictationError]>([])
        try await backend4.startCapture(
            locale: Locale(identifier: "en-US"),
            automaticLanguageCandidates: [Locale(identifier: "en-US"), Locale(identifier: "it-IT")],
            callbacks: VoiceDictationCallbacks(
                onStarted: {}, onAudioLevel: { _ in }, onPartial: { _ in }, onFinal: { _ in },
                onError: { e in errors4.modify { $0.append(e) } },
                onFinished: {}
            )
        )
        driver4.feedAudioBuffer(makeFloatPCMBuffer(durationSeconds: 0.8, amplitude: 0.30))
        driver4.emitUpdate(transcript: "Ciao come stai", isFinal: false, averageConfidence: 0.45)
        await waitUntil { !errors4.get().isEmpty }
        #expect(errors4.get() == [.onDeviceRecognitionUnavailable])
    }

    // MARK: 9. AppleSpeechLanguageCandidateProber, AppleSpeechActiveCaptureHandle & Cold-Start Async Candidate Loading

    @Test("AppleSpeechLanguageCandidateProber and AppleSpeechActiveCaptureHandle enforce requiresOnDeviceRecognition=true across final, timeout, cancel, and resume flows")
    func proberAndActiveCaptureHandleFullLifecycle() async throws {
        let pcm = makeFloatPCMBuffer(durationSeconds: 0.5, amplitude: 0.25)
        let itIT = Locale(identifier: "it-IT")

        // 1. AppleSpeechLanguageCandidateProber final result enforces requiresOnDeviceRecognition = true
        let sawOnDeviceReq = B18LockedBox(false)
        let cancelledCount = B18LockedBox(0)
        let finalProber = AppleSpeechLanguageCandidateProber { _, request, onUpdate in
            sawOnDeviceReq.modify { $0 = request.requiresOnDeviceRecognition }
            onUpdate("Ciao mondo", 0.91, true, false)
            return { cancelledCount.modify { $0 += 1 } }
        }
        let finalSnap = await finalProber.probe(locale: itIT, buffers: [pcm], timeoutNanoseconds: 250_000_000)
        #expect(sawOnDeviceReq.get() == true)
        #expect(finalSnap?.transcript == "Ciao mondo")
        #expect(finalSnap?.averageSegmentConfidence == 0.91)
        #expect(abs((finalSnap?.speechActiveSeconds ?? 0) - 0.5) < 0.01)
        #expect(cancelledCount.get() == 1)

        // 2. Partial result + timeout returns best partial snapshot and cancels task!
        let timeoutCancelled = B18LockedBox(0)
        let timeoutProber = AppleSpeechLanguageCandidateProber { _, _, onUpdate in
            onUpdate("Parziale in corso", 0.82, false, false)
            return { timeoutCancelled.modify { $0 += 1 } }
        }
        let timeoutSnap = await timeoutProber.probe(locale: itIT, buffers: [pcm], timeoutNanoseconds: 25_000_000)
        #expect(timeoutSnap?.transcript == "Parziale in corso")
        #expect(timeoutCancelled.get() == 1)

        // 3. Unavailable recognizer (starter returns nil) returns nil cleanly
        let unavailableProber = AppleSpeechLanguageCandidateProber { _, _, _ in nil }
        #expect(await unavailableProber.probe(locale: itIT, buffers: [pcm], timeoutNanoseconds: 50_000_000) == nil)

        // 4. Parent task cancellation aborts probe immediately via withTaskCancellationHandler
        let parentCancelCount = B18LockedBox(0)
        let hangingProber = AppleSpeechLanguageCandidateProber { _, _, _ in
            return { parentCancelCount.modify { $0 += 1 } }
        }
        let probeTask = Task {
            let localPCM = makeFloatPCMBuffer(durationSeconds: 0.5, amplitude: 0.25)
            return await hangingProber.probe(locale: itIT, buffers: [localPCM], timeoutNanoseconds: 5_000_000_000)
        }
        try await Task.sleep(nanoseconds: 20_000_000)
        probeTask.cancel()
        let cancelledSnap = await probeTask.value
        #expect(cancelledSnap == nil)
        #expect(parentCancelCount.get() >= 1)

        // Pre-cancelled task returns nil immediately
        let preCancelledTask = Task {
            let localPCM = makeFloatPCMBuffer(durationSeconds: 0.5, amplitude: 0.25)
            try? await Task.sleep(nanoseconds: 30_000_000)
            return await hangingProber.probe(locale: itIT, buffers: [localPCM], timeoutNanoseconds: 100_000_000)
        }
        preCancelledTask.cancel()
        #expect(await preCancelledTask.value == nil)

        // Default liveTaskStarter with bogus locale returns nil cleanly
        #expect(await AppleSpeechLanguageCandidateProber().probe(locale: Locale(identifier: "xx-XX"), buffers: [pcm], timeoutNanoseconds: 50_000_000) == nil)

        // 5. AppleSpeechActiveCaptureHandle: currentRequest, pauseRecognitionForProbe, resumeRecognitionAfterProbe (success + error + post-stop)
        let handleCancelCount = B18LockedBox(0)
        let resumedOnDevice = B18LockedBox(false)
        let initialReq = SFSpeechAudioBufferRecognitionRequest()
        let activeHandle = AppleSpeechActiveCaptureHandle(
            engine: nil,
            request: initialReq,
            task: nil,
            hasTap: false,
            resumeTaskStarter: { _, request, _ in
                resumedOnDevice.modify { $0 = request.requiresOnDeviceRecognition }
                return { handleCancelCount.modify { $0 += 1 } }
            }
        )
        activeHandle.attachCancelTaskAction { handleCancelCount.modify { $0 += 1 } }
        #expect(activeHandle.currentRequest() === initialReq)

        activeHandle.pauseRecognitionForProbe()
        #expect(activeHandle.currentRequest() == nil)
        #expect(handleCancelCount.get() == 1)

        let resumed = try activeHandle.resumeRecognitionAfterProbe(
            locale: itIT,
            replayBuffers: [pcm],
            onUpdate: { _, _, _, _, _, _ in }
        )
        #expect(resumed == true)
        #expect(resumedOnDevice.get() == true)
        #expect(activeHandle.currentRequest() != nil)

        // Error inside resumeTaskStarter cleans up request and rethrows
        let failingHandle = AppleSpeechActiveCaptureHandle(
            engine: nil,
            request: SFSpeechAudioBufferRecognitionRequest(),
            task: nil,
            hasTap: false,
            resumeTaskStarter: { _, _, _ in
                throw ZDRVoiceDictationError.onDeviceRecognitionUnavailable
            }
        )
        #expect(throws: ZDRVoiceDictationError.onDeviceRecognitionUnavailable) {
            _ = try failingHandle.resumeRecognitionAfterProbe(
                locale: itIT,
                replayBuffers: [pcm],
                onUpdate: { _, _, _, _, _, _ in }
            )
        }
        #expect(failingHandle.currentRequest() == nil)

        // After stopAudioAndEndInput, resume returns false and attachCancelTaskAction cancels immediately
        activeHandle.stopAudioAndEndInput()
        activeHandle.cancelRecognitionTask()
        #expect(handleCancelCount.get() == 2)
        #expect(try activeHandle.resumeRecognitionAfterProbe(locale: itIT, replayBuffers: [pcm], onUpdate: { _, _, _, _, _, _ in }) == false)
        activeHandle.attachCancelTaskAction { handleCancelCount.modify { $0 += 1 } }
        #expect(handleCancelCount.get() == 3)

        // Default liveResumeTaskStarter, AppleSpeechCaptureDriver & shared result handler
        let handlerSawError = B18LockedBox(false)
        let resultHandler = AppleSpeechCaptureDriver.makeRecognitionResultHandler { text, isFinal, _, _, avgConf, err in
            if text == nil && !isFinal && avgConf == nil && err != nil {
                handlerSawError.modify { $0 = true }
            }
        }
        resultHandler(nil, ZDRVoiceDictationError.cancelled)
        #expect(handlerSawError.get() == true)

        let liveDriver = AppleSpeechCaptureDriver()
        #expect(throws: ZDRVoiceDictationError.onDeviceRecognitionUnavailable) {
            _ = try liveDriver.startHardwareCapture(
                locale: Locale(identifier: "xx-XX"),
                onBuffer: { _, _ in },
                onUpdate: { _, _, _ in }
            )
        }
        #expect(throws: ZDRVoiceDictationError.onDeviceRecognitionUnavailable) {
            _ = try AppleSpeechActiveCaptureHandle.liveResumeTaskStarter(
                Locale(identifier: "xx-XX"),
                SFSpeechAudioBufferRecognitionRequest(),
                { _, _, _, _, _, _ in }
            )
        }

        // 6. Backend probe budget cap, unfound hint fallback, and stop-time baseline-wins flush
        let budgetDriver = B18AutoCaptureDriver()
        let budgetProber = B18MockLanguageProber { locale, _ in
            try? await Task.sleep(nanoseconds: 45_000_000)
            return ZDRVoiceRecognitionSnapshot(
                locale: locale,
                transcript: "weak",
                averageSegmentConfidence: 0.30,
                speechActiveSeconds: 1.0
            )
        }
        let budgetBackend = AppleSpeechVoiceDictationBackend(
            audioSessionController: B18AudioSessionController(),
            captureDriver: budgetDriver,
            autoRestartOnFinal: true,
            candidateProber: budgetProber,
            perCandidateProbeTimeoutNanoseconds: 60_000_000,
            totalProbeBudgetNanoseconds: 30_000_000
        )
        let budgetFinals = B18LockedBox<[String]>([])
        let budgetFinished = B18LockedBox(0)
        try await budgetBackend.startCapture(
            locale: Locale(identifier: "en-US"),
            automaticLanguageCandidates: [
                Locale(identifier: "en-US"),
                Locale(identifier: "fr-FR"),
                Locale(identifier: "de-DE"),
                Locale(identifier: "es-ES")
            ],
            callbacks: VoiceDictationCallbacks(
                onStarted: {}, onAudioLevel: { _ in }, onPartial: { _ in },
                onFinal: { t in budgetFinals.modify { $0.append(t) } },
                onError: { _ in },
                onFinished: { budgetFinished.modify { $0 += 1 } }
            )
        )
        // Italian hint ("it") is NOT in [en-US, fr-FR, de-DE, es-ES] -> exercises unfound-hint fallback
        // and totalProbeBudgetNanoseconds stops probing early after 1 slow candidate!
        budgetDriver.feedAudioBuffer(makeFloatPCMBuffer(durationSeconds: 0.8, amplitude: 0.30))
        budgetDriver.emitUpdate(transcript: "bone shore", isFinal: false, averageConfidence: 0.45)
        await budgetBackend.finishAudioInput()
        #expect(budgetProber.stats.probedLocales.count == 1)
        #expect(budgetFinals.get() == ["bone shore"])
        #expect(budgetFinished.get() == 1)

        // Silent post-pause timestamp reset inside applyPartial resets hasProbedCurrentUtterance
        let resetDriver = B18AutoCaptureDriver()
        let resetProber = B18MockLanguageProber { locale, _ in
            ZDRVoiceRecognitionSnapshot(
                locale: locale,
                transcript: "Ciao come stai oggi",
                averageSegmentConfidence: 0.94,
                speechActiveSeconds: 1.0
            )
        }
        let resetBackend = AppleSpeechVoiceDictationBackend(
            audioSessionController: B18AudioSessionController(),
            captureDriver: resetDriver,
            autoRestartOnFinal: false,
            candidateProber: resetProber
        )
        let resetDetected = B18LockedBox<[Locale]>([])
        try await resetBackend.startCapture(
            locale: Locale(identifier: "en-US"),
            automaticLanguageCandidates: [Locale(identifier: "en-US"), Locale(identifier: "it-IT")],
            callbacks: VoiceDictationCallbacks(
                onStarted: {}, onAudioLevel: { _ in }, onPartial: { _ in }, onFinal: { _ in },
                onDetectedLocale: { l in resetDetected.modify { $0.append(l) } },
                onError: { _ in }, onFinished: {}
            )
        )
        resetDriver.feedAudioBuffer(makeFloatPCMBuffer(durationSeconds: 0.8, amplitude: 0.30))
        resetDriver.emitUpdate(transcript: "First English phrase", isFinal: false, startTime: 0.0, endTime: 0.8, averageConfidence: 0.95)
        // Silent timestamp gap reset -> commits segment 1 and resets probe flag for new utterance!
        resetDriver.emitUpdate(transcript: "Ciao come stai oggi", isFinal: false, startTime: 2.2, endTime: 3.0, averageConfidence: 0.45)
        await waitUntil { !resetDetected.get().isEmpty && (resetDriver.snapshot().activeHandle?.stats.resumeCount ?? 0) == 1 }
        #expect(resetDetected.get().first.map { ZDRVoiceLanguageCatalog.canonicalBCP47($0.identifier) } == "it-IT")
        await resetBackend.tearDownCapture()
    }

    @Test("Cold-start HarnessCoordinator with nil supportedVoiceLocalesProvider loads voice options asynchronously off MainActor")
    @MainActor
    func coldStartAsyncVoiceCandidateLoading() async {
        let coldSuite = "sh.zdr.b18.cold.\(UUID().uuidString)"
        let coldDefaults = UserDefaults(suiteName: coldSuite)!
        defer { coldDefaults.removePersistentDomain(forName: coldSuite) }

        let coldDriver = B18AutoCaptureDriver()
        let coldBackend = AppleSpeechVoiceDictationBackend(
            audioSessionController: B18AudioSessionController(),
            captureDriver: coldDriver,
            autoRestartOnFinal: true
        )
        let coldWrapper = B18AutoVoiceBackendWrapper(inner: coldBackend)
        let coldEngine = OnDeviceVoiceDictationEngine(backend: coldWrapper, stopFlushTimeoutNanoseconds: 100_000_000)

        let coldCoord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: coldDefaults,
            voiceDictationEngine: coldEngine,
            preferredLanguagesProvider: { ["en-US"] },
            supportedVoiceLocalesProvider: { nil },
            voiceLanguageOptionsProvider: {
                [
                    ZDRVoiceLanguageOption(locale: Locale(identifier: "en-US")),
                    ZDRVoiceLanguageOption(locale: Locale(identifier: "it-IT")),
                    ZDRVoiceLanguageOption(locale: Locale(identifier: "ja-JP"))
                ]
            }
        )
        coldCoord.toggleVoiceDictation()
        await waitUntil(timeout: 15.0) { coldDriver.snapshot().handleCount == 1 }
        #expect(coldWrapper.recordedCandidateLists.first?.count == 3)
        coldCoord.cancelVoiceDictation()
        await coldCoord.waitForDictationIdleForTesting()
    }
}
