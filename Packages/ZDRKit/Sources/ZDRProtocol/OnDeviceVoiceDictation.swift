import AVFoundation
import Foundation
import Speech
import ZDRCrypto

// MARK: - Plain-English Voice Dictation Errors

public enum ZDRVoiceDictationError: Error, LocalizedError, Sendable, Equatable {
    case speechPermissionDenied
    case microphonePermissionDenied
    case onDeviceRecognitionUnavailable
    case audioSessionFailed
    case recognitionFailed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .speechPermissionDenied:
            return "Speech recognition access is off. Allow Speech Recognition for ZDR in iPhone Settings to dictate."
        case .microphonePermissionDenied:
            return "Microphone access is off. Allow Microphone access for ZDR in iPhone Settings to dictate."
        case .onDeviceRecognitionUnavailable:
            return "On-device dictation is not available for this language on this iPhone. Audio is never sent off your device."
        case .audioSessionFailed:
            return "Could not start the microphone right now. Try again in a moment."
        case .recognitionFailed(let reason):
            let cleaned = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty
                ? "Dictation stopped unexpectedly. Please try again."
                : cleaned
        case .cancelled:
            return "Dictation was canceled."
        }
    }
}

// MARK: - Dictation Events & Testable Engine Protocol

public enum ZDRVoiceDictationEvent: Sendable, Equatable {
    case started
    case audioLevel(Double)
    case partialTranscript(String)
    case finalTranscript(String)
    case stopped
}

public protocol ZDRVoiceDictationEngine: Sendable {
    var isOnDeviceRecognitionAvailable: Bool { get }
    func startDictation(locale: Locale) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error>
    func stopDictation() async
    func cancelDictation() async
}

public extension ZDRVoiceDictationEngine {
    func startDictation() -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        startDictation(locale: .current)
    }
}

// MARK: - Pure Testable Helpers (Zero Audio Retention, Fail-Closed On-Device Config)

public enum ZDRVoiceDictationHelpers: Sendable {
    /// Strictly enforces on-device speech recognition so zero audio ever leaves the iPhone.
    public static func configureOnDeviceRequest(_ request: SFSpeechAudioBufferRecognitionRequest) {
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
    }

    /// Computes a smooth normalized microphone level in `0.0 ... 1.0` from mono PCM float samples.
    public static func normalizedAudioLevel(from samples: [Float]) -> Double {
        guard !samples.isEmpty else { return 0.0 }
        var sumSquares: Double = 0.0
        for sample in samples {
            let value = Double(sample)
            sumSquares += value * value
        }
        let rms = sqrt(sumSquares / Double(samples.count))
        guard rms > 0.00001 else { return 0.0 }
        let decibels = 20.0 * log10(rms)
        // Map -50 dB (quiet room) ... -6 dB (strong speech) cleanly onto 0.0 ... 1.0.
        let minDb = -50.0
        let maxDb = -6.0
        let normalized = (decibels - minDb) / (maxDb - minDb)
        return min(max(normalized, 0.0), 1.0)
    }

    /// Computes a normalized microphone level directly from a live `AVAudioPCMBuffer` without retaining samples.
    public static func normalizedAudioLevel(from buffer: AVAudioPCMBuffer) -> Double {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0, let channelData = buffer.floatChannelData else {
            return 0.0
        }
        let channelPointer = channelData[0]
        var sumSquares: Double = 0.0
        for index in 0..<frameCount {
            let value = Double(channelPointer[index])
            sumSquares += value * value
        }
        let rms = sqrt(sumSquares / Double(frameCount))
        guard rms > 0.00001 else { return 0.0 }
        let decibels = 20.0 * log10(rms)
        let normalized = (decibels + 50.0) / 44.0
        return min(max(normalized, 0.0), 1.0)
    }

    /// Merges a pre-existing composer draft prefix with the active spoken transcript cleanly.
    public static func mergeTranscript(prefix: String, liveTranscript: String) -> String {
        let spoken = liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoken.isEmpty else { return prefix }
        guard !prefix.isEmpty else { return spoken }
        if let last = prefix.last, last.isWhitespace || last.isNewline {
            return prefix + spoken
        }
        return prefix + " " + spoken
    }

    /// Maps framework errors into calm plain-English `ZDRVoiceDictationError` values.
    public static func mapRecognitionError(_ error: Error) -> ZDRVoiceDictationError {
        if let voiceError = error as? ZDRVoiceDictationError {
            return voiceError
        }
        if error is CancellationError {
            return .cancelled
        }
        let nsError = error as NSError
        // Apple Speech / Assistant framework cancellation codes (216 = cancelled, 301 = request canceled).
        if nsError.code == 216 || nsError.code == 301 {
            return .cancelled
        }
        // On-device model / local recognition unavailable codes (1101, 1107).
        if nsError.code == 1101 || nsError.code == 1107 {
            return .onDeviceRecognitionUnavailable
        }
        let scrubbed = SecretScanner.redact(error.localizedDescription).redacted
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if scrubbed.isEmpty {
            return .recognitionFailed("Dictation stopped unexpectedly. Please try again.")
        }
        return .recognitionFailed(scrubbed)
    }
}

// MARK: - Internal Live Capture Backend Seam

internal struct VoiceDictationCallbacks: Sendable {
    let onStarted: @Sendable () -> Void
    let onAudioLevel: @Sendable (Double) -> Void
    let onPartial: @Sendable (String) -> Void
    let onFinal: @Sendable (String) -> Void
    let onError: @Sendable (ZDRVoiceDictationError) -> Void
    let onFinished: @Sendable () -> Void
}

internal protocol VoiceDictationBackend: Sendable {
    func isOnDeviceAvailable(locale: Locale) -> Bool
    func requestSpeechAuthorization() async -> Bool
    func requestMicrophoneAuthorization() async -> Bool
    func startCapture(locale: Locale, callbacks: VoiceDictationCallbacks) throws
    func finishAudioInput()
    func tearDownCapture()
}

internal final class AppleSpeechVoiceDictationBackend: VoiceDictationBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var hasTapInstalled = false
    private var lastLevelEmitTime: TimeInterval = 0

    func isOnDeviceAvailable(locale: Locale) -> Bool {
        guard let recognizer = SFSpeechRecognizer(locale: locale) else { return false }
        return recognizer.isAvailable && recognizer.supportsOnDeviceRecognition
    }

    func requestSpeechAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    func requestMicrophoneAuthorization() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    func startCapture(locale: Locale, callbacks: VoiceDictationCallbacks) throws {
        guard let recognizer = SFSpeechRecognizer(locale: locale),
              recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            throw ZDRVoiceDictationError.onDeviceRecognitionUnavailable
        }

        let audioSession = AVAudioSession.sharedInstance()
        do {
            try audioSession.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            throw ZDRVoiceDictationError.audioSessionFailed
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        ZDRVoiceDictationHelpers.configureOnDeviceRequest(request)
        guard request.requiresOnDeviceRecognition else {
            throw ZDRVoiceDictationError.onDeviceRecognitionUnavailable
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
            throw ZDRVoiceDictationError.audioSessionFailed
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.handleAudioBuffer(buffer, request: request, callbacks: callbacks)
        }

        let task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            self?.handleRecognitionUpdate(
                transcript: result?.bestTranscription.formattedString,
                isFinal: result?.isFinal ?? false,
                error: error,
                callbacks: callbacks
            )
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            task.cancel()
            try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
            throw ZDRVoiceDictationError.audioSessionFailed
        }

        lock.withLock {
            self.audioEngine = engine
            self.recognitionRequest = request
            self.recognitionTask = task
            self.hasTapInstalled = true
            self.lastLevelEmitTime = 0
        }

        callbacks.onStarted()
    }

    internal func handleAudioBuffer(
        _ buffer: AVAudioPCMBuffer,
        request: SFSpeechAudioBufferRecognitionRequest,
        callbacks: VoiceDictationCallbacks,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        request.append(buffer)
        let shouldEmit: Bool = lock.withLock {
            if now - lastLevelEmitTime >= 0.025 {
                lastLevelEmitTime = now
                return true
            }
            return false
        }
        if shouldEmit {
            let level = ZDRVoiceDictationHelpers.normalizedAudioLevel(from: buffer)
            callbacks.onAudioLevel(level)
        }
    }

    internal func handleRecognitionUpdate(
        transcript: String?,
        isFinal: Bool,
        error: Error?,
        callbacks: VoiceDictationCallbacks
    ) {
        if let transcript {
            if isFinal {
                callbacks.onFinal(transcript)
                tearDownCapture()
                callbacks.onFinished()
                return
            } else {
                callbacks.onPartial(transcript)
            }
        }
        if let error {
            let mapped = ZDRVoiceDictationHelpers.mapRecognitionError(error)
            tearDownCapture()
            if mapped == .cancelled {
                callbacks.onFinished()
            } else {
                callbacks.onError(mapped)
            }
        }
    }

    func finishAudioInput() {
        stopAudioCapture(cancelTask: false)
    }

    func tearDownCapture() {
        stopAudioCapture(cancelTask: true)
    }

    private func stopAudioCapture(cancelTask: Bool) {
        let (engine, request, task, hadTap) = lock.withLock {
            () -> (AVAudioEngine?, SFSpeechAudioBufferRecognitionRequest?, SFSpeechRecognitionTask?, Bool) in
            let currentEngine = audioEngine
            let currentRequest = recognitionRequest
            let currentTask = cancelTask ? recognitionTask : nil
            let tap = hasTapInstalled
            hasTapInstalled = false
            if cancelTask {
                audioEngine = nil
                recognitionRequest = nil
                recognitionTask = nil
            }
            return (currentEngine, currentRequest, currentTask, tap)
        }
        if hadTap {
            engine?.inputNode.removeTap(onBus: 0)
        }
        engine?.stop()
        request?.endAudio()
        task?.cancel()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

// MARK: - Live On-Device Voice Dictation Engine

/// 100% on-device private voice dictation engine backed by Apple's `Speech` + `AVAudioEngine`.
/// Strictly requires on-device recognition (`requiresOnDeviceRecognition = true`) and retains zero audio.
public final class OnDeviceVoiceDictationEngine: ZDRVoiceDictationEngine, @unchecked Sendable {
    private let backend: any VoiceDictationBackend
    private let lock = NSLock()
    private var activeContinuation: AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation?
    private var activeStartTask: Task<Void, Never>?
    private var isActiveSession = false

    public convenience init() {
        self.init(backend: AppleSpeechVoiceDictationBackend())
    }

    internal init(backend: any VoiceDictationBackend) {
        self.backend = backend
    }

    deinit {
        activeStartTask?.cancel()
        backend.tearDownCapture()
    }

    public var isOnDeviceRecognitionAvailable: Bool {
        backend.isOnDeviceAvailable(locale: .current)
    }

    public func startDictation(locale: Locale = .current) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        // Cancel any previously active dictation before starting a new session.
        cancelInternal(emitStopped: false)

        return AsyncThrowingStream { continuation in
            self.lock.withLock {
                self.activeContinuation = continuation
                self.isActiveSession = true
            }

            let startTask = Task { [weak self] in
                guard let self else {
                    continuation.finish()
                    return
                }
                await self.runStartSequence(locale: locale, continuation: continuation)
            }

            self.lock.withLock {
                self.activeStartTask = startTask
            }

            continuation.onTermination = { [weak self] _ in
                self?.cancelInternal(emitStopped: false)
            }
        }
    }

    public func stopDictation() async {
        let shouldFinish = lock.withLock { () -> Bool in
            activeStartTask?.cancel()
            activeStartTask = nil
            return isActiveSession
        }
        guard shouldFinish else { return }

        backend.finishAudioInput()
        finishStream(with: nil, emitStopped: true)
        backend.tearDownCapture()
    }

    public func cancelDictation() async {
        cancelInternal(emitStopped: true)
    }

    // MARK: - Internal Session Lifecycle

    private func runStartSequence(
        locale: Locale,
        continuation: AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation
    ) async {
        let speechAllowed = await backend.requestSpeechAuthorization()
        guard !Task.isCancelled else {
            finishStream(with: nil, emitStopped: true)
            return
        }
        guard speechAllowed else {
            finishStream(with: ZDRVoiceDictationError.speechPermissionDenied, emitStopped: false)
            return
        }

        let micAllowed = await backend.requestMicrophoneAuthorization()
        guard !Task.isCancelled else {
            finishStream(with: nil, emitStopped: true)
            return
        }
        guard micAllowed else {
            finishStream(with: ZDRVoiceDictationError.microphonePermissionDenied, emitStopped: false)
            return
        }

        // Fail closed BEFORE touching the microphone if on-device recognition is unavailable.
        guard backend.isOnDeviceAvailable(locale: locale) else {
            finishStream(with: ZDRVoiceDictationError.onDeviceRecognitionUnavailable, emitStopped: false)
            return
        }

        let callbacks = VoiceDictationCallbacks(
            onStarted: { [weak self] in
                self?.yieldIfActive(.started)
            },
            onAudioLevel: { [weak self] level in
                let clamped = min(max(level, 0.0), 1.0)
                self?.yieldIfActive(.audioLevel(clamped))
            },
            onPartial: { [weak self] text in
                self?.yieldIfActive(.partialTranscript(text))
            },
            onFinal: { [weak self] text in
                self?.yieldIfActive(.finalTranscript(text))
            },
            onError: { [weak self] err in
                self?.finishStream(with: err, emitStopped: false)
            },
            onFinished: { [weak self] in
                self?.finishStream(with: nil, emitStopped: true)
            }
        )

        do {
            try backend.startCapture(locale: locale, callbacks: callbacks)
        } catch {
            let mapped = ZDRVoiceDictationHelpers.mapRecognitionError(error)
            backend.tearDownCapture()
            finishStream(with: mapped, emitStopped: false)
        }
    }

    private func yieldIfActive(_ event: ZDRVoiceDictationEvent) {
        let continuation = lock.withLock { () -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation? in
            guard isActiveSession else { return nil }
            return activeContinuation
        }
        continuation?.yield(event)
    }

    private func finishStream(with error: Error?, emitStopped: Bool) {
        let continuation = lock.withLock { () -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation? in
            guard isActiveSession else { return nil }
            isActiveSession = false
            activeStartTask = nil
            let cont = activeContinuation
            activeContinuation = nil
            return cont
        }
        guard let continuation else { return }
        if let error {
            continuation.finish(throwing: error)
        } else {
            if emitStopped {
                continuation.yield(.stopped)
            }
            continuation.finish()
        }
    }

    private func cancelInternal(emitStopped: Bool) {
        let taskToCancel = lock.withLock { () -> Task<Void, Never>? in
            let task = activeStartTask
            activeStartTask = nil
            return task
        }
        taskToCancel?.cancel()
        backend.tearDownCapture()
        finishStream(with: nil, emitStopped: emitStopped)
    }
}

public typealias OnDeviceVoiceDictation = OnDeviceVoiceDictationEngine
