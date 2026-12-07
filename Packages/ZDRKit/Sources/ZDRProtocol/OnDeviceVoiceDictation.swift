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

internal protocol VoiceAudioSessionControlling: Sendable {
    func activateForDictation() throws
    func deactivateAfterDictation()
}

internal struct SystemVoiceAudioSessionController: VoiceAudioSessionControlling {
    func activateForDictation() throws {
        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.record, mode: .measurement, options: [.duckOthers])
        try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
    }

    func deactivateAfterDictation() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

internal protocol VoiceDictationBackend: Sendable {
    func isOnDeviceAvailable(locale: Locale) -> Bool
    func requestSpeechAuthorization() async -> Bool
    func requestMicrophoneAuthorization() async -> Bool
    func startCapture(locale: Locale, callbacks: VoiceDictationCallbacks) async throws
    func finishAudioInput() async
    func tearDownCapture() async
    func tearDownCaptureDetached()
}

internal extension VoiceDictationBackend {
    func tearDownCaptureDetached() {
        Task.detached(priority: .utility) {
            await self.tearDownCapture()
        }
    }
}

internal protocol VoiceActiveCaptureHandle: AnyObject, Sendable {
    func stopAudioAndEndInput()
    func cancelRecognitionTask()
}

internal protocol VoiceSpeechCaptureDriver: Sendable {
    func isOnDeviceAvailable(locale: Locale) -> Bool
    func startHardwareCapture(
        locale: Locale,
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer, SFSpeechAudioBufferRecognitionRequest) -> Void,
        onUpdate: @escaping @Sendable (_ transcript: String?, _ isFinal: Bool, _ error: Error?) -> Void
    ) throws -> any VoiceActiveCaptureHandle
}

internal final class AppleSpeechActiveCaptureHandle: VoiceActiveCaptureHandle, @unchecked Sendable {
    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var hasTap: Bool

    init(
        engine: AVAudioEngine,
        request: SFSpeechAudioBufferRecognitionRequest,
        task: SFSpeechRecognitionTask?,
        hasTap: Bool = true
    ) {
        self.engine = engine
        self.request = request
        self.task = task
        self.hasTap = hasTap
    }

    func stopAudioAndEndInput() {
        let (eng, req, tap) = lock.withLock {
            () -> (AVAudioEngine?, SFSpeechAudioBufferRecognitionRequest?, Bool) in
            let e = engine
            let r = request
            let t = hasTap
            engine = nil
            request = nil
            hasTap = false
            return (e, r, t)
        }
        if tap {
            eng?.inputNode.removeTap(onBus: 0)
        }
        eng?.stop()
        req?.endAudio()
    }

    func cancelRecognitionTask() {
        let currentTask = lock.withLock { () -> SFSpeechRecognitionTask? in
            let t = task
            task = nil
            return t
        }
        currentTask?.cancel()
    }
}

internal struct AppleSpeechCaptureDriver: VoiceSpeechCaptureDriver {
    func isOnDeviceAvailable(locale: Locale) -> Bool {
        guard let recognizer = SFSpeechRecognizer(locale: locale) else { return false }
        return recognizer.isAvailable && recognizer.supportsOnDeviceRecognition
    }

    func startHardwareCapture(
        locale: Locale,
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer, SFSpeechAudioBufferRecognitionRequest) -> Void,
        onUpdate: @escaping @Sendable (_ transcript: String?, _ isFinal: Bool, _ error: Error?) -> Void
    ) throws -> any VoiceActiveCaptureHandle {
        guard let recognizer = SFSpeechRecognizer(locale: locale),
              recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            throw ZDRVoiceDictationError.onDeviceRecognitionUnavailable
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
            throw ZDRVoiceDictationError.audioSessionFailed
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            onBuffer(buffer, request)
        }

        let task = recognizer.recognitionTask(with: request) { result, error in
            onUpdate(
                result?.bestTranscription.formattedString,
                result?.isFinal ?? false,
                error
            )
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            engine.stop()
            request.endAudio()
            task.cancel()
            throw ZDRVoiceDictationError.audioSessionFailed
        }

        return AppleSpeechActiveCaptureHandle(engine: engine, request: request, task: task)
    }
}

internal final class AppleSpeechVoiceDictationBackend: VoiceDictationBackend, @unchecked Sendable {
    private let lock = NSLock()
    /// Dedicated serial background utility queue for all `AVAudioSession` and `AVAudioEngine`
    /// lifecycle operations so starting/stopping dictation NEVER blocks `@MainActor`.
    private let audioSessionQueue = DispatchQueue(
        label: "sh.zdr.ios.voice-dictation.audio-session",
        qos: .utility
    )
    private let audioSessionController: any VoiceAudioSessionControlling
    private let captureDriver: any VoiceSpeechCaptureDriver
    private var activeHandle: (any VoiceActiveCaptureHandle)?
    private var isAudioSessionActive = false
    private var captureGeneration: UInt64 = 0
    private var lastLevelEmitTime: TimeInterval = 0

    init(
        audioSessionController: any VoiceAudioSessionControlling = SystemVoiceAudioSessionController(),
        captureDriver: any VoiceSpeechCaptureDriver = AppleSpeechCaptureDriver()
    ) {
        self.audioSessionController = audioSessionController
        self.captureDriver = captureDriver
    }

    func isOnDeviceAvailable(locale: Locale) -> Bool {
        captureDriver.isOnDeviceAvailable(locale: locale)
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

    func startCapture(locale: Locale, callbacks: VoiceDictationCallbacks) async throws {
        guard isOnDeviceAvailable(locale: locale) else {
            throw ZDRVoiceDictationError.onDeviceRecognitionUnavailable
        }

        let generation = lock.withLock { () -> UInt64 in
            captureGeneration &+= 1
            return captureGeneration
        }

        try await runOnAudioQueueThrowing { [self] in
            guard self.isCurrentGeneration(generation) else {
                throw CancellationError()
            }

            try self.activateAudioSessionOffMain(generation: generation)

            let handle: any VoiceActiveCaptureHandle
            do {
                handle = try self.captureDriver.startHardwareCapture(
                    locale: locale,
                    onBuffer: { [weak self] buffer, request in
                        self?.handleAudioBuffer(
                            buffer,
                            request: request,
                            callbacks: callbacks,
                            generation: generation
                        )
                    },
                    onUpdate: { [weak self] transcript, isFinal, error in
                        self?.handleRecognitionUpdate(
                            transcript: transcript,
                            isFinal: isFinal,
                            error: error,
                            callbacks: callbacks,
                            generation: generation
                        )
                    }
                )
            } catch {
                self.deactivateAudioSessionIfOwnedOffMain()
                throw error
            }

            let committed = self.lock.withLock { () -> Bool in
                guard self.captureGeneration == generation else { return false }
                self.activeHandle = handle
                self.lastLevelEmitTime = 0
                return true
            }

            guard committed else {
                handle.stopAudioAndEndInput()
                handle.cancelRecognitionTask()
                self.deactivateAudioSessionIfOwnedOffMain()
                throw CancellationError()
            }
        }

        callbacks.onStarted()
    }

    internal func activateAudioSessionOffMain(generation: UInt64? = nil) throws {
        do {
            try audioSessionController.activateForDictation()
        } catch {
            throw ZDRVoiceDictationError.audioSessionFailed
        }
        let stillValid = lock.withLock { () -> Bool in
            if let generation, captureGeneration != generation {
                return false
            }
            isAudioSessionActive = true
            return true
        }
        if !stillValid {
            audioSessionController.deactivateAfterDictation()
            throw CancellationError()
        }
    }

    internal func deactivateAudioSessionIfOwnedOffMain() {
        let shouldDeactivate = lock.withLock { () -> Bool in
            guard isAudioSessionActive else { return false }
            isAudioSessionActive = false
            return true
        }
        if shouldDeactivate {
            audioSessionController.deactivateAfterDictation()
        }
    }

    /// Runs an `AVAudioSession` activation/deactivation probe strictly on the background utility queue.
    internal func activateSessionForTesting() async throws {
        try await runOnAudioQueueThrowing { [self] in
            try self.activateAudioSessionOffMain()
        }
    }

    internal func handleAudioBuffer(
        _ buffer: AVAudioPCMBuffer,
        request: SFSpeechAudioBufferRecognitionRequest,
        callbacks: VoiceDictationCallbacks,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime,
        generation: UInt64? = nil
    ) {
        if let generation, !isCurrentGeneration(generation) {
            return
        }
        request.append(buffer)
        let shouldEmit: Bool = lock.withLock {
            if let generation, captureGeneration != generation {
                return false
            }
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
        callbacks: VoiceDictationCallbacks,
        generation: UInt64? = nil
    ) {
        if let generation, !isCurrentGeneration(generation) {
            return
        }
        if let transcript {
            if isFinal {
                callbacks.onFinal(transcript)
                tearDownCaptureDetached()
                callbacks.onFinished()
                return
            } else {
                callbacks.onPartial(transcript)
            }
        }
        if let error {
            let mapped = ZDRVoiceDictationHelpers.mapRecognitionError(error)
            tearDownCaptureDetached()
            if mapped == .cancelled {
                callbacks.onFinished()
            } else {
                callbacks.onError(mapped)
            }
        }
    }

    func finishAudioInput() async {
        await stopAudioCapture(cancelTask: false)
    }

    func tearDownCapture() async {
        await stopAudioCapture(cancelTask: true)
    }

    func tearDownCaptureDetached() {
        guard let snapshot = takeCaptureSnapshot(cancelTask: true) else {
            return
        }
        let controller = audioSessionController
        audioSessionQueue.async {
            Self.executeCleanup(snapshot: snapshot, controller: controller)
        }
    }

    private struct CaptureCleanupSnapshot: @unchecked Sendable {
        let handle: (any VoiceActiveCaptureHandle)?
        let cancelTask: Bool
        let shouldDeactivateSession: Bool
    }

    private func isCurrentGeneration(_ generation: UInt64) -> Bool {
        lock.withLock { captureGeneration == generation }
    }

    private func takeCaptureSnapshot(cancelTask: Bool) -> CaptureCleanupSnapshot? {
        lock.withLock { () -> CaptureCleanupSnapshot? in
            if cancelTask {
                captureGeneration &+= 1
            }
            let currentHandle = activeHandle
            let deactivate = isAudioSessionActive
            isAudioSessionActive = false
            if cancelTask {
                activeHandle = nil
            }
            guard currentHandle != nil || deactivate else {
                return nil
            }
            return CaptureCleanupSnapshot(
                handle: currentHandle,
                cancelTask: cancelTask,
                shouldDeactivateSession: deactivate
            )
        }
    }

    private static func executeCleanup(
        snapshot: CaptureCleanupSnapshot,
        controller: any VoiceAudioSessionControlling
    ) {
        snapshot.handle?.stopAudioAndEndInput()
        if snapshot.cancelTask {
            snapshot.handle?.cancelRecognitionTask()
        }
        if snapshot.shouldDeactivateSession {
            controller.deactivateAfterDictation()
        }
    }

    private func stopAudioCapture(cancelTask: Bool) async {
        guard let snapshot = takeCaptureSnapshot(cancelTask: cancelTask) else {
            return
        }
        let controller = audioSessionController
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            audioSessionQueue.async {
                Self.executeCleanup(snapshot: snapshot, controller: controller)
                continuation.resume()
            }
        }
    }

    private func runOnAudioQueueThrowing(
        _ work: @escaping @Sendable () throws -> Void
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            audioSessionQueue.async {
                do {
                    try work()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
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
    private var sessionToken: UInt64 = 0

    public convenience init() {
        self.init(backend: AppleSpeechVoiceDictationBackend())
    }

    internal init(backend: any VoiceDictationBackend) {
        self.backend = backend
    }

    deinit {
        activeStartTask?.cancel()
        backend.tearDownCaptureDetached()
    }

    public var isOnDeviceRecognitionAvailable: Bool {
        backend.isOnDeviceAvailable(locale: .current)
    }

    public func startDictation(locale: Locale = .current) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        return AsyncThrowingStream { continuation in
            let (token, previousTask, previousContinuation, hadPreviousSession) = self.lock.withLock {
                () -> (UInt64, Task<Void, Never>?, AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation?, Bool) in
                let prevTask = self.activeStartTask
                let prevCont = self.activeContinuation
                let prevActive = self.isActiveSession || prevTask != nil || prevCont != nil
                self.sessionToken &+= 1
                let nextToken = self.sessionToken
                self.activeStartTask = nil
                self.activeContinuation = continuation
                self.isActiveSession = true
                return (nextToken, prevTask, prevCont, prevActive)
            }

            // Tear down any superseded session cleanly without affecting the newly registered token.
            previousTask?.cancel()
            previousContinuation?.finish()

            // Detached at `.utility` priority so permission checks and AVAudioSession activation
            // never inherit `@MainActor` even when `startDictation` is invoked from UI code.
            let startTask = Task.detached(priority: .utility) { [weak self] in
                guard let self else {
                    continuation.finish()
                    return
                }
                if hadPreviousSession {
                    await self.backend.tearDownCapture()
                }
                await self.runStartSequence(token: token, locale: locale)
            }

            let shouldCancelImmediately = self.lock.withLock { () -> Bool in
                guard self.sessionToken == token else { return true }
                self.activeStartTask = startTask
                return false
            }
            if shouldCancelImmediately {
                startTask.cancel()
            }

            continuation.onTermination = { [weak self] _ in
                self?.cancelIfCurrentDetached(token: token, emitStopped: false)
            }
        }
    }

    public func stopDictation() async {
        let (taskToCancel, continuationToFinish, wasActive) = lock.withLock {
            () -> (Task<Void, Never>?, AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation?, Bool) in
            let active = isActiveSession
            let task = activeStartTask
            let cont = activeContinuation
            activeStartTask = nil
            activeContinuation = nil
            isActiveSession = false
            if active || task != nil || cont != nil {
                sessionToken &+= 1
            }
            return (task, cont, active)
        }
        taskToCancel?.cancel()
        guard wasActive else { return }

        await backend.finishAudioInput()
        if let continuationToFinish {
            continuationToFinish.yield(.stopped)
            continuationToFinish.finish()
        }
        await backend.tearDownCapture()
    }

    public func cancelDictation() async {
        let (taskToCancel, continuationToFinish) = lock.withLock {
            () -> (Task<Void, Never>?, AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation?) in
            let task = activeStartTask
            let cont = activeContinuation
            activeStartTask = nil
            activeContinuation = nil
            isActiveSession = false
            if task != nil || cont != nil {
                sessionToken &+= 1
            }
            return (task, cont)
        }
        taskToCancel?.cancel()
        await backend.tearDownCapture()
        if let continuationToFinish {
            continuationToFinish.yield(.stopped)
            continuationToFinish.finish()
        }
    }

    // MARK: - Internal Session Lifecycle

    private func isCurrentSession(_ token: UInt64) -> Bool {
        lock.withLock { isActiveSession && sessionToken == token }
    }

    private func runStartSequence(
        token: UInt64,
        locale: Locale
    ) async {
        guard isCurrentSession(token), !Task.isCancelled else {
            finishStream(token: token, with: nil, emitStopped: true)
            return
        }

        let speechAllowed = await backend.requestSpeechAuthorization()
        guard isCurrentSession(token), !Task.isCancelled else {
            finishStream(token: token, with: nil, emitStopped: true)
            return
        }
        guard speechAllowed else {
            finishStream(token: token, with: ZDRVoiceDictationError.speechPermissionDenied, emitStopped: false)
            return
        }

        let micAllowed = await backend.requestMicrophoneAuthorization()
        guard isCurrentSession(token), !Task.isCancelled else {
            finishStream(token: token, with: nil, emitStopped: true)
            return
        }
        guard micAllowed else {
            finishStream(token: token, with: ZDRVoiceDictationError.microphonePermissionDenied, emitStopped: false)
            return
        }

        // Fail closed BEFORE touching the microphone if on-device recognition is unavailable.
        guard backend.isOnDeviceAvailable(locale: locale) else {
            finishStream(token: token, with: ZDRVoiceDictationError.onDeviceRecognitionUnavailable, emitStopped: false)
            return
        }

        let callbacks = VoiceDictationCallbacks(
            onStarted: { [weak self] in
                self?.yieldIfActive(token: token, .started)
            },
            onAudioLevel: { [weak self] level in
                let clamped = min(max(level, 0.0), 1.0)
                self?.yieldIfActive(token: token, .audioLevel(clamped))
            },
            onPartial: { [weak self] text in
                self?.yieldIfActive(token: token, .partialTranscript(text))
            },
            onFinal: { [weak self] text in
                self?.yieldIfActive(token: token, .finalTranscript(text))
            },
            onError: { [weak self] err in
                self?.finishStream(token: token, with: err, emitStopped: false)
            },
            onFinished: { [weak self] in
                self?.finishStream(token: token, with: nil, emitStopped: true)
            }
        )

        do {
            try await backend.startCapture(locale: locale, callbacks: callbacks)
        } catch {
            guard isCurrentSession(token) else { return }
            let mapped = ZDRVoiceDictationHelpers.mapRecognitionError(error)
            await backend.tearDownCapture()
            if mapped == .cancelled {
                finishStream(token: token, with: nil, emitStopped: true)
            } else {
                finishStream(token: token, with: mapped, emitStopped: false)
            }
        }
    }

    private func yieldIfActive(token: UInt64, _ event: ZDRVoiceDictationEvent) {
        let continuation = lock.withLock { () -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation? in
            guard isActiveSession, sessionToken == token else { return nil }
            return activeContinuation
        }
        continuation?.yield(event)
    }

    private func finishStream(token: UInt64, with error: Error?, emitStopped: Bool) {
        let continuation = lock.withLock { () -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation? in
            guard isActiveSession, sessionToken == token else { return nil }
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

    private func cancelIfCurrentDetached(token: UInt64, emitStopped: Bool) {
        let (taskToCancel, continuationToFinish, matched) = lock.withLock {
            () -> (Task<Void, Never>?, AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation?, Bool) in
            guard sessionToken == token else { return (nil, nil, false) }
            sessionToken &+= 1
            let task = activeStartTask
            let cont = activeContinuation
            activeStartTask = nil
            activeContinuation = nil
            isActiveSession = false
            return (task, cont, true)
        }
        guard matched else { return }
        taskToCancel?.cancel()
        backend.tearDownCaptureDetached()
        if let continuationToFinish {
            if emitStopped {
                continuationToFinish.yield(.stopped)
            }
            continuationToFinish.finish()
        }
    }
}

public typealias OnDeviceVoiceDictation = OnDeviceVoiceDictationEngine
