import AVFoundation
import Foundation
import TinyASR

private final class TinyASRWeakBox<T: AnyObject>: @unchecked Sendable {
    weak var value: T?

    init(_ value: T) {
        self.value = value
    }
}

// MARK: - Language Catalog

/// The 75-language tinyASR catalog exposed through the existing voice UI.
///
/// tinyASR = GPL-3.0-or-later. See TinyASRModels/tinyasr/LICENSE.tinyasr.txt
/// and THIRD_PARTY_NOTICES.md. The iOS application remains private until the
/// planned open-source release.
public enum TinyASRVoiceLanguageCatalog {
    public static func availableOnDeviceOptions() -> [ZDRVoiceLanguageOption] {
        options(requiringAvailableIn: nil)
    }

    internal static func availableOnDeviceOptions(store: TinyASRResourceStore) -> [ZDRVoiceLanguageOption] {
        options(requiringAvailableIn: store)
    }

    private static func options(
        requiringAvailableIn store: TinyASRResourceStore?
    ) -> [ZDRVoiceLanguageOption] {
        var seen: Set<String> = []
        var options: [ZDRVoiceLanguageOption] = []
        for code in TinyASRModelCatalog.automaticLanguageCodes {
            guard let packID = TinyASRModelCatalog.defaultPackForLanguage[code],
                  let localeID = TinyASRModelCatalog.localeIdentifiers[code] else {
                continue
            }
            if let store, !store.isPackAvailable(packID) {
                continue
            }
            let option = ZDRVoiceLanguageOption(locale: Locale(identifier: localeID))
            let key = option.id.lowercased()
            if seen.insert(key).inserted {
                options.append(option)
            }
        }
        return options.sorted {
            $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
    }

    internal static func locale(forTinyASRCode code: String) -> Locale {
        if let identifier = TinyASRModelCatalog.localeIdentifiers[code] {
            return Locale(identifier: identifier)
        }
        return Locale(identifier: code)
    }

    internal static func tinylidCode(for locale: Locale) -> String? {
        let raw = locale.identifier
        let identifier = ZDRVoiceLanguageCatalog.canonicalBCP47(raw)
        let language = (locale.language.languageCode?.identifier ?? identifier.split(separator: "-").first.map(String.init) ?? "")
            .lowercased()
        switch language {
        case "nb", "nn", "no":
            return "no"
        case "ckb":
            return "ku-Sorani"
        case "ku":
            return "ku-Kurmanji"
        default:
            break
        }
        guard TinyASRModelCatalog.defaultPackForLanguage[language] != nil else {
            return nil
        }
        return language
    }
}

// MARK: - Resource Store and C Model Leases

internal enum TinyASRBackendError: Error, LocalizedError, Sendable {
    case assetsMissing
    case modelLoad(String)
    case sessionStart(String)
    case engineOutput(String)

    var errorDescription: String? {
        switch self {
        case .assetsMissing:
            return "Embedded dictation models are missing."
        case .modelLoad(let detail):
            return "Embedded dictation model could not load: \(detail)"
        case .sessionStart(let detail):
            return "Embedded dictation could not start: \(detail)"
        case .engineOutput(let detail):
            return "Embedded dictation returned invalid output: \(detail)"
        }
    }
}

internal final class TinyASRResourceStore: @unchecked Sendable {
    let rootURL: URL
    let availablePackIDs: Set<String>

    init(rootURL: URL) {
        self.rootURL = rootURL
        var packs: Set<String> = []
        for pack in TinyASRModelCatalog.packs {
            if FileManager.default.fileExists(atPath: rootURL.appendingPathComponent(pack.fileName).path) {
                packs.insert(pack.id)
            }
        }
        self.availablePackIDs = packs
    }

    static func bundled() -> TinyASRResourceStore? {
        guard let root = bundledResourceRoot() else { return nil }
        return TinyASRResourceStore(rootURL: root)
    }

    private static func bundledResourceRoot() -> URL? {
        let candidates: [URL?] = [
            Bundle.main.url(forResource: "tinyasr", withExtension: nil),
            Bundle.main.resourceURL?.appendingPathComponent("tinyasr")
        ]
        for candidate in candidates {
            guard let candidate else { continue }
            if FileManager.default.fileExists(atPath: candidate.appendingPathComponent("tinylid.bin").path) {
                return candidate
            }
        }
        return nil
    }

    var hasRuntimeAssets: Bool {
        !availablePackIDs.isEmpty
            && fileURL("tinylid.bin") != nil
            && fileURL("silero_vad.onnx") != nil
            && fileURL("tinypar.tpar") != nil
    }

    func isPackAvailable(_ packID: String) -> Bool {
        availablePackIDs.contains(packID)
    }

    func fileURL(_ name: String) -> URL? {
        let url = rootURL.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func packURL(for packID: String) -> URL? {
        guard let pack = TinyASRModelCatalog.packs.first(where: { $0.id == packID }) else {
            return nil
        }
        return fileURL(pack.fileName)
    }
}

private final class TinyASRLoadedModels: @unchecked Sendable {
    let pointer: OpaquePointer
    let packID: String

    init(pointer: OpaquePointer, packID: String) {
        self.pointer = pointer
        self.packID = packID
    }

    deinit {
        tinyasr_free(pointer)
    }
}

private final class TinyASRLoadedLid: @unchecked Sendable {
    let pointer: OpaquePointer

    init(pointer: OpaquePointer) {
        self.pointer = pointer
    }

    deinit {
        tinylid_free(pointer)
    }
}

private final class TinyASRModelCache: @unchecked Sendable {
    static let shared = TinyASRModelCache()

    let models: NSCache<NSString, TinyASRLoadedModels> = {
        let cache = NSCache<NSString, TinyASRLoadedModels>()
        cache.totalCostLimit = 160 * 1024 * 1024
        return cache
    }()
    let lids: NSCache<NSString, TinyASRLoadedLid> = {
        let cache = NSCache<NSString, TinyASRLoadedLid>()
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()

    var workerThreadCount: UInt32 {
        var physicalPerformanceCores: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &physicalPerformanceCores, &size, nil, 0) == 0,
           physicalPerformanceCores > 0 {
            return UInt32(min(max(physicalPerformanceCores, 1), 6))
        }
        let active = ProcessInfo.processInfo.activeProcessorCount
        return UInt32(min(max(active / 2, 1), 4))
    }

    func loadedModels(packID: String, store: TinyASRResourceStore) throws -> TinyASRLoadedModels {
        let key = "\(store.rootURL.standardizedFileURL.path)|\(packID)" as NSString
        if let cached = models.object(forKey: key) {
            return cached
        }
        guard let asrURL = store.packURL(for: packID),
              let vadURL = store.fileURL("silero_vad.onnx") else {
            throw TinyASRBackendError.assetsMissing
        }
        var cError = [CChar](repeating: 0, count: 512)
        let pointer: OpaquePointer? = asrURL.path.withCString { asrPath in
            vadURL.path.withCString { vadPath in
                cError.withUnsafeMutableBufferPointer { buffer in
                    tinyasr_load_file(asrPath, vadPath, buffer.baseAddress, buffer.count)
                }
            }
        }
        guard let pointer else {
            throw TinyASRBackendError.modelLoad(Self.errorText(cError))
        }
        if let paraURL = store.fileURL("tinypar.tpar") {
            let paraOK: Int32 = paraURL.path.withCString { paraPath in
                cError.withUnsafeMutableBufferPointer { buffer in
                    tinyasr_set_para_file(pointer, paraPath, buffer.baseAddress, buffer.count)
                }
            }
            if paraOK != 1 {
                tinyasr_free(pointer)
                throw TinyASRBackendError.modelLoad(Self.errorText(cError))
            }
        }
        tinyasr_set_threads(pointer, workerThreadCount)
        let loaded = TinyASRLoadedModels(pointer: pointer, packID: packID)
        models.setObject(loaded, forKey: key, cost: 48 * 1024 * 1024)
        return loaded
    }

    func loadedLid(store: TinyASRResourceStore) throws -> TinyASRLoadedLid {
        let key = store.rootURL.standardizedFileURL.path as NSString
        if let cached = lids.object(forKey: key) {
            return cached
        }
        guard let lidURL = store.fileURL("tinylid.bin"),
              let vadURL = store.fileURL("silero_vad.onnx") else {
            throw TinyASRBackendError.assetsMissing
        }
        let lidBytes = try Data(contentsOf: lidURL)
        var pointer: OpaquePointer?
        lidBytes.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            pointer = tinylid_load(bytes.baseAddress, bytes.count)
        }
        guard let pointer else {
            throw TinyASRBackendError.modelLoad("invalid tinylid.bin")
        }
        let vadBytes = try Data(contentsOf: vadURL)
        let vadStatus: Int32 = vadBytes.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            return tinylid_set_vad(pointer, bytes.baseAddress, bytes.count)
        }
        guard vadStatus == 0 else {
            tinylid_free(pointer)
            throw TinyASRBackendError.modelLoad("Silero VAD could not be loaded")
        }
        let loaded = TinyASRLoadedLid(pointer: pointer)
        lids.setObject(loaded, forKey: key, cost: 8 * 1024 * 1024)
        return loaded
    }

    private static func errorText(_ bytes: [CChar]) -> String {
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress, base.pointee != 0 else { return "unknown model error" }
            return String(cString: base)
        }
    }
}

// MARK: - Streaming Recognizer

internal struct TinyASRWordDTO: Decodable {
    let text: String
    let join: Bool?
}

private struct TinyASREventDTO: Decodable {
    let type: String
    let words: [TinyASRWordDTO]?
    let open: [TinyASRWordDTO]?
    let tail: [TinyASRWordDTO]?
}

internal enum TinyASRTranscriptFormatter {
    static func text(from words: [TinyASRWordDTO]) -> String {
        var result = ""
        for word in words {
            if word.text.isEmpty { continue }
            if result.isEmpty {
                result = word.text
            } else if word.join == true {
                result += word.text
            } else {
                result += " " + word.text
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

internal final class TinyASRStreamingRecognizer {
    private let models: TinyASRLoadedModels
    private var session: OpaquePointer?
    private var committed: [TinyASRWordDTO] = []
    private var open: [TinyASRWordDTO] = []
    private var tail: [TinyASRWordDTO] = []
    private var lastEmittedText = ""

    init(store: TinyASRResourceStore, packID: String, language: String) throws {
        let lease = try TinyASRModelCache.shared.loadedModels(packID: packID, store: store)
        var cError = [CChar](repeating: 0, count: 512)
        let created: OpaquePointer? = language.withCString { languageCString in
            cError.withUnsafeMutableBufferPointer { buffer in
                tinyasr_session_new(lease.pointer, languageCString, nil, 4, 0, buffer.baseAddress, buffer.count)
            }
        }
        guard let created else {
            let detail = cError.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress, base.pointee != 0 else { return "unknown session error" }
                return String(cString: base)
            }
            throw TinyASRBackendError.sessionStart(detail)
        }
        self.models = lease
        self.session = created
    }

    deinit {
        if let session {
            tinyasr_session_free(session)
        }
    }

    func push(_ samples: [Float]) throws -> String? {
        guard let session, !samples.isEmpty else { return nil }
        let events: UnsafePointer<CChar>? = samples.withUnsafeBufferPointer { buffer in
            tinyasr_session_push(session, buffer.baseAddress, buffer.count)
        }
        return try apply(events)
    }

    func finish() throws -> String? {
        guard let session else { return nil }
        let events = tinyasr_session_finish(session)
        let updated: String?
        do {
            updated = try apply(events)
        } catch {
            tinyasr_session_free(session)
            self.session = nil
            throw error
        }
        tinyasr_session_free(session)
        self.session = nil
        return updated
    }

    private func apply(_ events: UnsafePointer<CChar>?) throws -> String? {
        guard let events else { return nil }
        let json = String(cString: events)
        guard json != "[]", !json.isEmpty else { return nil }
        guard let data = json.data(using: .utf8) else {
            throw TinyASRBackendError.engineOutput("non-UTF8 event stream")
        }
        let decoded: [TinyASREventDTO]
        do {
            decoded = try JSONDecoder().decode([TinyASREventDTO].self, from: data)
        } catch {
            let preview = String(json.prefix(240))
            throw TinyASRBackendError.engineOutput("malformed event stream (\(error)): \(preview)")
        }
        for event in decoded {
            switch event.type {
            case "commit":
                committed.append(contentsOf: event.words ?? [])
                open = []
                tail = []
            case "replace":
                committed = event.words ?? []
                open = []
                tail = []
            case "partial":
                open = event.open ?? []
                tail = event.tail ?? []
            default:
                break
            }
        }
        let full = TinyASRTranscriptFormatter.text(from: committed + open + tail)
        guard full != lastEmittedText else { return nil }
        lastEmittedText = full
        return full
    }
}

internal final class TinyASRSpokenLanguageDetector {
    private let lid: TinyASRLoadedLid
    private let candidates: String

    init(store: TinyASRResourceStore) throws {
        let available = TinyASRModelCatalog.automaticLanguageCodes.filter { code in
            guard let pack = TinyASRModelCatalog.defaultPackForLanguage[code] else { return false }
            return store.isPackAvailable(pack)
        }
        guard !available.isEmpty else {
            throw TinyASRBackendError.assetsMissing
        }
        self.lid = try TinyASRModelCache.shared.loadedLid(store: store)
        self.candidates = available.joined(separator: ",")
    }

    func detect(samples: [Float]) -> String? {
        guard !samples.isEmpty else { return nil }
        var language = [CChar](repeating: 0, count: 32)
        var probability: Float = 0
        let result: Int32 = candidates.withCString { candidateCString in
            samples.withUnsafeBufferPointer { audioBuffer in
                language.withUnsafeMutableBufferPointer { languageBuffer in
                    tinylid_detect(
                        lid.pointer,
                        audioBuffer.baseAddress,
                        audioBuffer.count,
                        candidateCString,
                        languageBuffer.baseAddress,
                        languageBuffer.count,
                        &probability
                    )
                }
            }
        }
        guard result == 1 else { return nil }
        let code: String? = language.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress, base.pointee != 0 else { return nil }
            let value = String(cString: base)
            return value.isEmpty ? nil : value
        }
        guard let code,
              let pack = TinyASRModelCatalog.defaultPackForLanguage[code],
              !pack.isEmpty else {
            return nil
        }
        return code
    }
}

// MARK: - AVAudioEngine + TinyASR Backend

/// On-device, offline dictation backed by the embedded tinyASR engine.
///
/// Audio is captured from the microphone, resampled to 16 kHz mono float in
/// memory, and fed directly to tinyASR. No audio leaves the process. The
/// initial utterance buffer is spoken-language-identified by tinylid and then
/// replayed through the selected multilingual pack, so automatic language is
/// the default without any speech setting.
internal final class TinyASRVoiceDictationBackend: VoiceDictationBackend, @unchecked Sendable {
    private let store: TinyASRResourceStore?
    private let audioSessionController: any VoiceAudioSessionControlling
    private let notificationCenter: NotificationCenter
    private let microphoneAuthorizer: @Sendable () async -> Bool
    private let audioQueue = DispatchQueue(label: "sh.zdr.ios.tinyasr.audio", qos: .userInitiated)
    private let inferenceQueue = DispatchQueue(label: "sh.zdr.ios.tinyasr.inference", qos: .userInitiated)
    private let lock = NSLock()
    private let resampler = TinyASRAudioResampler()
    private static let monotonicOrigin = ContinuousClock.now

    private static func monotonicSeconds() -> TimeInterval {
        let elapsed = monotonicOrigin.duration(to: ContinuousClock.now)
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    private var captureGeneration: UInt64 = 0
    private var activeCallbacks: VoiceDictationCallbacks?
    private var isActive = false
    private var isStopping = false
    private var didFinish = false

    // audioQueue-only state
    private var audioEngine: AVAudioEngine?
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?

    // inferenceQueue-only state
    private var detector: TinyASRSpokenLanguageDetector?
    private var recognizer: TinyASRStreamingRecognizer?
    private var automaticLanguage = true
    private var initialSamples: [Float] = []
    private var pendingSamples: [Float] = []
    private var detectionSchedule = TinyASRDetectionSchedule()
    private var lastLevelEmitTime: TimeInterval = 0
    private var lastEmittedPartial = ""

    init(
        resourceRootURL: URL? = nil,
        audioSessionController: any VoiceAudioSessionControlling = SystemVoiceAudioSessionController(),
        notificationCenter: NotificationCenter = .default,
        microphoneAuthorizer: (@Sendable () async -> Bool)? = nil
    ) {
        if let resourceRootURL {
            self.store = TinyASRResourceStore(rootURL: resourceRootURL)
        } else {
            self.store = TinyASRResourceStore.bundled()
        }
        self.audioSessionController = audioSessionController
        self.notificationCenter = notificationCenter
        self.microphoneAuthorizer = microphoneAuthorizer ?? {
            await AVAudioApplication.requestRecordPermission()
        }
    }

    deinit {
        // Last line of defense: any inference state still retained when the
        // backend is released must not leave microphone PCM in freed heap memory.
        TinyASRAudioSampleHygiene.zeroize(&initialSamples)
        TinyASRAudioSampleHygiene.zeroize(&pendingSamples)
        if let interruptionObserver {
            notificationCenter.removeObserver(interruptionObserver)
        }
        if let routeChangeObserver {
            notificationCenter.removeObserver(routeChangeObserver)
        }
    }

    func isOnDeviceAvailable(locale: Locale) -> Bool {
        guard let store, store.hasRuntimeAssets else { return false }
        return !store.availablePackIDs.isEmpty
    }

    func requestSpeechAuthorization() async -> Bool {
        // tinyASR runs fully in-process; no Apple Speech Recognition permission is required.
        true
    }

    func requestMicrophoneAuthorization() async -> Bool {
        await microphoneAuthorizer()
    }

    func startCapture(locale: Locale, callbacks: VoiceDictationCallbacks) async throws {
        try await startCapture(locale: locale, automaticLanguageCandidates: [], callbacks: callbacks)
    }

    func startCapture(
        locale: Locale,
        automaticLanguageCandidates: [Locale],
        callbacks: VoiceDictationCallbacks
    ) async throws {
        guard let store, store.hasRuntimeAssets else {
            throw ZDRVoiceDictationError.onDeviceRecognitionUnavailable
        }
        let automatic = !automaticLanguageCandidates.isEmpty
        let fixedCode: String?
        if automatic {
            fixedCode = nil
        } else {
            guard let code = TinyASRVoiceLanguageCatalog.tinylidCode(for: locale) else {
                throw ZDRVoiceDictationError.onDeviceRecognitionUnavailable
            }
            fixedCode = code
        }

        let generation = lock.withLock { () -> UInt64 in
            captureGeneration &+= 1
            activeCallbacks = callbacks
            isActive = true
            isStopping = false
            didFinish = false
            return captureGeneration
        }
        await stopAudioCapture()

        do {
            try await onInferenceQueueThrowing {
                self.resetInferenceState()
                self.automaticLanguage = automatic
                if automatic {
                    self.detector = try TinyASRSpokenLanguageDetector(store: store)
                    self.recognizer = nil
                } else if let fixedCode {
                    self.detector = nil
                    self.recognizer = try self.makeRecognizer(for: fixedCode, store: store)
                }
            }
            try await startAudioCapture(generation: generation)
        } catch {
            await stopAudioCapture()
            await onInferenceQueue { self.resetInferenceState() }
            lock.withLock {
                if captureGeneration == generation {
                    isActive = false
                    activeCallbacks = nil
                }
            }
            throw error
        }
        callbacks.onStarted()
    }

    func finishAudioInput() async {
        let generation: UInt64? = lock.withLock {
            guard isActive, !didFinish else { return nil }
            didFinish = true
            isStopping = true
            return captureGeneration
        }
        guard let generation else { return }
        await stopAudioCapture()
        await onInferenceQueue {
            self.finishInference(generation: generation, closeStream: false)
        }
    }

    func tearDownCapture() async {
        lock.withLock {
            captureGeneration &+= 1
            activeCallbacks = nil
            isActive = false
            isStopping = false
            didFinish = true
        }
        await stopAudioCapture()
        await onInferenceQueue {
            self.resetInferenceState()
        }
    }

    // MARK: Capture lifecycle (audioQueue)

    private func startAudioCapture(generation: UInt64) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            audioQueue.async {
                do {
                    guard self.isCurrentGeneration(generation) else {
                        throw CancellationError()
                    }
                    self.stopAudioOnQueue(deactivate: false)
                    try self.audioSessionController.activateForDictation()
                    let engine = AVAudioEngine()
                    let input = engine.inputNode
                    let format = input.outputFormat(forBus: 0)
                    guard format.sampleRate > 0, format.channelCount > 0 else {
                        self.audioSessionController.deactivateAfterDictation()
                        throw ZDRVoiceDictationError.audioSessionFailed
                    }
                    let weakSelf = TinyASRWeakBox(self)
                    input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                        weakSelf.value?.receiveAudioBuffer(buffer, generation: generation)
                    }
                    engine.prepare()
                    do {
                        try engine.start()
                    } catch {
                        input.removeTap(onBus: 0)
                        self.audioSessionController.deactivateAfterDictation()
                        throw ZDRVoiceDictationError.audioSessionFailed
                    }
                    guard self.isCurrentGeneration(generation) else {
                        input.removeTap(onBus: 0)
                        engine.stop()
                        self.audioSessionController.deactivateAfterDictation()
                        throw CancellationError()
                    }
                    self.audioEngine = engine
                    self.installAudioObservers(generation: generation)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func stopAudioCapture() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            audioQueue.async {
                self.stopAudioOnQueue(deactivate: true)
                continuation.resume()
            }
        }
    }

    private func stopAudioOnQueue(deactivate: Bool) {
        removeAudioObserversOnQueue()
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            audioEngine = nil
        }
        if deactivate {
            audioSessionController.deactivateAfterDictation()
        }
    }

    private func installAudioObservers(generation: UInt64) {
        removeAudioObserversOnQueue()
        let interruption = notificationCenter.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else {
                return
            }
            self?.handleAudioEnded(generation: generation)
        }
        let route = notificationCenter.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else {
                return
            }
            self?.handleAudioEnded(generation: generation)
        }
        interruptionObserver = interruption
        routeChangeObserver = route
    }

    private func removeAudioObserversOnQueue() {
        if let interruptionObserver {
            notificationCenter.removeObserver(interruptionObserver)
            self.interruptionObserver = nil
        }
        if let routeChangeObserver {
            notificationCenter.removeObserver(routeChangeObserver)
            self.routeChangeObserver = nil
        }
    }

    private func handleAudioEnded(generation: UInt64) {
        let shouldFinish = lock.withLock {
            captureGeneration == generation && isActive && !didFinish
        }
        guard shouldFinish else { return }
        lock.withLock {
            didFinish = true
            isStopping = true
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            await self.stopAudioCapture()
            await self.onInferenceQueue {
                self.finishInference(generation: generation, closeStream: true)
            }
        }
    }

    // MARK: Audio intake and resampling

    private func receiveAudioBuffer(_ buffer: AVAudioPCMBuffer, generation: UInt64) {
        guard isCurrentGeneration(generation) else { return }
        guard let copy = ZDRVoiceUtteranceAudioBuffer.deepCopy(buffer) else { return }
        let safeBuffers = SendablePCMBufferList([copy])
        inferenceQueue.async { [weak self] in
            guard let self else { return }
            defer { safeBuffers.zeroizeAll() }
            guard let buffer = safeBuffers.buffers.first else { return }
            self.processAudioBuffer(buffer, generation: generation)
        }
    }

    private func processAudioBuffer(_ buffer: AVAudioPCMBuffer, generation: UInt64) {
        guard isCurrentGeneration(generation),
              let callbacks = currentCallbacks(generation: generation) else {
            return
        }
        var samples: [Float] = []
        defer { TinyASRAudioSampleHygiene.zeroize(&samples) }
        do {
            samples = try resampler.convert(buffer)
        } catch {
            emitError(
                .recognitionFailed("Microphone audio could not be processed. Try again."),
                callbacks: callbacks,
                generation: generation
            )
            return
        }
        guard !samples.isEmpty else { return }
        let now = Self.monotonicSeconds()
        if now - lastLevelEmitTime >= 0.025 {
            lastLevelEmitTime = now
            callbacks.onAudioLevel(ZDRVoiceDictationHelpers.normalizedAudioLevel(from: samples))
        }
        feed(samples: samples, callbacks: callbacks, generation: generation)
    }

    // MARK: Inference (inferenceQueue)

    private func feed(samples: [Float], callbacks: VoiceDictationCallbacks, generation: UInt64) {
        if recognizer == nil {
            guard automaticLanguage else { return }
            initialSamples.append(contentsOf: samples)
            let drop = detectionSchedule.trimIfNeeded(sampleCount: initialSamples.count)
            if drop > 0 {
                TinyASRAudioSampleHygiene.zeroize(&initialSamples, range: 0..<drop)
                initialSamples.removeFirst(drop)
            }
            if detectionSchedule.shouldAttemptDetection(sampleCount: initialSamples.count) {
                detectionSchedule.recordAttempt(sampleCount: initialSamples.count)
                attemptAutomaticStart(callbacks: callbacks, generation: generation)
            }
            return
        }
        pendingSamples.append(contentsOf: samples)
        if pendingSamples.count >= 3_200 {
            flushPending(callbacks: callbacks, generation: generation)
        }
    }

    private func attemptAutomaticStart(callbacks: VoiceDictationCallbacks, generation: UInt64) {
        guard let store, let detector else { return }
        guard let language = detector.detect(samples: initialSamples),
              let pack = TinyASRModelCatalog.defaultPackForLanguage[language],
              store.isPackAvailable(pack) else {
            return
        }
        do {
            let recognizer = try TinyASRStreamingRecognizer(store: store, packID: pack, language: language)
            self.recognizer = recognizer
            self.automaticLanguage = false
            callbacks.onDetectedLocale(TinyASRVoiceLanguageCatalog.locale(forTinyASRCode: language))
            var initial = initialSamples
            initialSamples.removeAll(keepingCapacity: false)
            defer { TinyASRAudioSampleHygiene.zeroize(&initial) }
            detectionSchedule.reset()
            if let text = try pushSamples(initial, to: recognizer) {
                emitPartial(text, callbacks: callbacks)
            }
        } catch {
            emitError(.onDeviceRecognitionUnavailable, callbacks: callbacks, generation: generation)
        }
    }

    private func flushPending(callbacks: VoiceDictationCallbacks, generation: UInt64) {
        guard let recognizer else { return }
        var chunk = pendingSamples
        pendingSamples.removeAll(keepingCapacity: false)
        defer { TinyASRAudioSampleHygiene.zeroize(&chunk) }
        if chunk.count > 3_200 {
            let remainder = chunk.count % 3_200
            if remainder > 0 {
                pendingSamples.append(contentsOf: chunk[(chunk.count - remainder)...])
                chunk.removeLast(remainder)
            }
        }
        do {
            if let text = try pushSamples(chunk, to: recognizer) {
                emitPartial(text, callbacks: callbacks)
            }
        } catch {
            emitError(.onDeviceRecognitionUnavailable, callbacks: callbacks, generation: generation)
        }
    }

    private func pushSamples(_ samples: [Float], to recognizer: TinyASRStreamingRecognizer) throws -> String? {
        var latest: String?
        var offset = 0
        while offset < samples.count {
            let end = min(offset + 3_200, samples.count)
            var chunk = Array(samples[offset..<end])
            defer { TinyASRAudioSampleHygiene.zeroize(&chunk) }
            if let text = try recognizer.push(chunk) {
                latest = text
            }
            offset = end
        }
        return latest
    }

    private func finishInference(generation: UInt64, closeStream: Bool) {
        guard isCurrentGeneration(generation),
              let callbacks = currentCallbacks(generation: generation) else {
            return
        }
        do {
            // Drain the resampler's carried filter tail before the recognizer's
            // final full-context pass. The microphone has already stopped.
            var tail = try resampler.flush()
            defer { TinyASRAudioSampleHygiene.zeroize(&tail) }
            if !tail.isEmpty {
                if recognizer != nil {
                    pendingSamples.append(contentsOf: tail)
                } else if automaticLanguage {
                    initialSamples.append(contentsOf: tail)
                }
            }
            if recognizer == nil, automaticLanguage, let store, let detector {
                guard let language = detector.detect(samples: initialSamples),
                      let pack = TinyASRModelCatalog.defaultPackForLanguage[language],
                      store.isPackAvailable(pack) else {
                    completeStop(callbacks: callbacks, closeStream: closeStream, generation: generation)
                    return
                }
                let created = try TinyASRStreamingRecognizer(store: store, packID: pack, language: language)
                recognizer = created
                automaticLanguage = false
                callbacks.onDetectedLocale(TinyASRVoiceLanguageCatalog.locale(forTinyASRCode: language))
                if let text = try pushSamples(initialSamples, to: created) {
                    emitPartial(text, callbacks: callbacks)
                }
            }
            if let recognizer {
                if !pendingSamples.isEmpty {
                    var pending = pendingSamples
                    pendingSamples.removeAll(keepingCapacity: false)
                    defer { TinyASRAudioSampleHygiene.zeroize(&pending) }
                    if let text = try pushSamples(pending, to: recognizer) {
                        emitPartial(text, callbacks: callbacks)
                    }
                }
                if let text = try recognizer.finish() {
                    emitPartial(text, callbacks: callbacks)
                }
            }
            completeStop(callbacks: callbacks, closeStream: closeStream, generation: generation)
        } catch {
            let mappedError: ZDRVoiceDictationError
            if error is TinyASRAudioResamplerError {
                mappedError = .recognitionFailed("Microphone audio could not be processed. Try again.")
            } else {
                mappedError = .onDeviceRecognitionUnavailable
            }
            emitError(mappedError, callbacks: callbacks, generation: generation)
            resetInferenceState()
            lock.withLock {
                if captureGeneration == generation {
                    isActive = false
                    isStopping = false
                }
            }
        }
    }

    private func completeStop(
        callbacks: VoiceDictationCallbacks,
        closeStream: Bool,
        generation: UInt64
    ) {
        // Current full transcript has been streamed via partial events. An empty final
        // commits the accumulator's current utterance without duplicating text, and
        // signals OnDeviceVoiceDictationEngine's stop-flush barrier.
        callbacks.onFinal("")
        if closeStream {
            callbacks.onFinished()
        }
        resetInferenceState()
        lock.withLock {
            if captureGeneration == generation {
                isActive = false
                isStopping = false
            }
        }
    }

    private func emitPartial(_ text: String, callbacks: VoiceDictationCallbacks) {
        guard text != lastEmittedPartial else { return }
        lastEmittedPartial = text
        callbacks.onPartial(text)
    }

    private func emitError(
        _ error: ZDRVoiceDictationError,
        callbacks: VoiceDictationCallbacks,
        generation: UInt64
    ) {
        guard isCurrentGeneration(generation) else { return }
        callbacks.onError(error)
        resetInferenceState()
        lock.withLock {
            if captureGeneration == generation {
                isActive = false
                isStopping = false
            }
        }
        Task.detached(priority: .utility) { [weak self] in
            await self?.stopAudioCapture()
        }
    }

    private func makeRecognizer(for language: String, store: TinyASRResourceStore) throws -> TinyASRStreamingRecognizer {
        guard let pack = TinyASRModelCatalog.defaultPackForLanguage[language] else {
            throw TinyASRBackendError.assetsMissing
        }
        return try TinyASRStreamingRecognizer(store: store, packID: pack, language: language)
    }

    private func resetInferenceState() {
        recognizer = nil
        detector = nil
        if !initialSamples.isEmpty {
            TinyASRAudioSampleHygiene.zeroize(&initialSamples)
            initialSamples.removeAll(keepingCapacity: false)
        }
        if !pendingSamples.isEmpty {
            TinyASRAudioSampleHygiene.zeroize(&pendingSamples)
            pendingSamples.removeAll(keepingCapacity: false)
        }
        detectionSchedule.reset()
        lastLevelEmitTime = 0
        lastEmittedPartial = ""
        automaticLanguage = true
        resampler.reset()
    }

    // MARK: Generation / callbacks / queue helpers

    private func isCurrentGeneration(_ generation: UInt64) -> Bool {
        lock.withLock { captureGeneration == generation && isActive }
    }

    private func currentCallbacks(generation: UInt64) -> VoiceDictationCallbacks? {
        lock.withLock {
            guard captureGeneration == generation, isActive, activeCallbacks != nil else { return nil }
            return activeCallbacks
        }
    }

    private func onInferenceQueue(_ work: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            inferenceQueue.async {
                work()
                continuation.resume()
            }
        }
    }

    private func onInferenceQueueThrowing(_ work: @escaping @Sendable () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            inferenceQueue.async {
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
