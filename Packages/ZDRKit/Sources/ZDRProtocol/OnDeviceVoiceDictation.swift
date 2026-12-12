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

    public var requiresSettingsPermission: Bool {
        switch self {
        case .speechPermissionDenied, .microphonePermissionDenied:
            return true
        case .onDeviceRecognitionUnavailable, .audioSessionFailed, .recognitionFailed, .cancelled:
            return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .speechPermissionDenied:
            return "Speech recognition access is off. Allow Speech Recognition for ZDR in Settings to dictate."
        case .microphonePermissionDenied:
            return "Microphone access is off. Allow Microphone access for ZDR in Settings to dictate."
        case .onDeviceRecognitionUnavailable:
            return "On-device dictation is not available for this language on this device. Audio is never sent off your device."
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

// MARK: - Multilingual On-Device Speech Catalog

public enum ZDRVoiceLanguageSelection: Sendable, Equatable, Hashable {
    case automatic
    case fixed(String)

    public var rawStorageValue: String {
        switch self {
        case .automatic:
            return "auto"
        case .fixed(let identifier):
            let canonical = ZDRVoiceLanguageCatalog.canonicalBCP47(identifier)
            return canonical.isEmpty ? "auto" : canonical
        }
    }

    public init(rawStorageValue: String?) {
        guard let rawStorageValue else {
            self = .automatic
            return
        }
        let trimmed = rawStorageValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if trimmed.isEmpty || lower == "auto" || lower == "automatic" {
            self = .automatic
        } else {
            self = .fixed(ZDRVoiceLanguageCatalog.canonicalBCP47(trimmed))
        }
    }
}

public struct ZDRVoiceLanguageOption: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let displayName: String
    public let shortCode: String

    public var locale: Locale {
        Locale(identifier: id)
    }

    public init(id: String, displayName: String, shortCode: String) {
        self.id = ZDRVoiceLanguageCatalog.canonicalBCP47(id)
        self.displayName = displayName
        self.shortCode = shortCode.uppercased()
    }

    public init(locale: Locale) {
        let canonical = ZDRVoiceLanguageCatalog.canonicalBCP47(locale.identifier)
        let normalizedLocale = Locale(identifier: canonical)
        let rawName = normalizedLocale.localizedString(forIdentifier: canonical)
            ?? Locale(identifier: "en-US").localizedString(forIdentifier: canonical)
            ?? canonical
        let formattedName: String
        if let first = rawName.first {
            formattedName = String(first).uppercased(with: normalizedLocale) + rawName.dropFirst()
        } else {
            formattedName = canonical
        }
        let code = ZDRVoiceLanguageCatalog.languageCode(for: normalizedLocale)
        self.init(id: canonical, displayName: formattedName, shortCode: code)
    }
}

public enum ZDRVoiceLanguageCatalog: Sendable {
    public static let curatedFallbackIdentifiers: [String] = [
        "en-US",
        "it-IT",
        "es-ES",
        "fr-FR",
        "de-DE",
        "pt-BR",
        "ja-JP",
        "ko-KR",
        "zh-CN",
        "nl-NL"
    ]

    private static let preferredRegionalDefaults: [String: [String]] = [
        "en": ["en-US", "en-GB", "en-AU", "en-CA"],
        "it": ["it-IT", "it-CH"],
        "es": ["es-ES", "es-US", "es-MX"],
        "fr": ["fr-FR", "fr-CA", "fr-CH"],
        "de": ["de-DE", "de-AT", "de-CH"],
        "pt": ["pt-BR", "pt-PT"],
        "zh": ["zh-CN", "zh-TW", "zh-HK"],
        "ja": ["ja-JP"],
        "ko": ["ko-KR"],
        "nl": ["nl-NL", "nl-BE"]
    ]

    public static func canonicalBCP47(_ identifier: String) -> String {
        identifier
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
    }

    public static func languageCode(for locale: Locale) -> String {
        if let code = locale.language.languageCode?.identifier, !code.isEmpty {
            return code.uppercased()
        }
        let canonical = canonicalBCP47(locale.identifier)
        if let prefix = canonical.split(separator: "-").first, !prefix.isEmpty {
            return String(prefix).uppercased()
        }
        return "EN"
    }

    public static func availableOnDeviceOptions(
        supportedLocales: Set<Locale>? = nil,
        onDeviceCheck: ((Locale) -> Bool)? = nil
    ) -> [ZDRVoiceLanguageOption] {
        let sourceLocales = supportedLocales ?? SFSpeechRecognizer.supportedLocales()
        let checker: (Locale) -> Bool = onDeviceCheck ?? { locale in
            SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition == true
        }

        var filtered = sourceLocales.filter { checker($0) }
        if filtered.isEmpty {
            filtered = Set(curatedFallbackIdentifiers.map { Locale(identifier: $0) })
        }

        var deduplicated: [String: ZDRVoiceLanguageOption] = [:]
        for locale in filtered {
            let option = ZDRVoiceLanguageOption(locale: locale)
            let key = option.id.lowercased()
            if deduplicated[key] == nil {
                deduplicated[key] = option
            }
        }
        return deduplicated.values.sorted {
            $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
    }

    public static func loadAvailableOnDeviceOptionsAsync(
        supportedLocales: Set<Locale>? = nil,
        onDeviceCheck: (@Sendable (Locale) -> Bool)? = nil
    ) async -> [ZDRVoiceLanguageOption] {
        await Task.detached(priority: .utility) {
            availableOnDeviceOptions(
                supportedLocales: supportedLocales,
                onDeviceCheck: onDeviceCheck
            )
        }.value
    }

    public static func resolveEffectiveLocale(
        selection: ZDRVoiceLanguageSelection,
        keyboardLanguage: String? = nil,
        preferredLanguages: [String] = Locale.preferredLanguages,
        supportedLocales: Set<Locale>? = nil
    ) -> Locale {
        let candidates = resolvedCandidates(from: supportedLocales)

        switch selection {
        case .fixed(let rawIdentifier):
            let canonical = canonicalBCP47(rawIdentifier)
            if let matched = matchCandidate(for: canonical, in: candidates) {
                return matched
            }
            if !canonical.isEmpty {
                return Locale(identifier: canonical)
            }
            return resolveAutomaticLocale(
                keyboardLanguage: keyboardLanguage,
                preferredLanguages: preferredLanguages,
                candidates: candidates
            )

        case .automatic:
            return resolveAutomaticLocale(
                keyboardLanguage: keyboardLanguage,
                preferredLanguages: preferredLanguages,
                candidates: candidates
            )
        }
    }

    public static func shortBadgeLabel(
        for selection: ZDRVoiceLanguageSelection,
        effectiveLocale: Locale
    ) -> String {
        let code = languageCode(for: effectiveLocale)
        switch selection {
        case .automatic:
            return "Auto · \(code)"
        case .fixed:
            return code
        }
    }

    private static func resolvedCandidates(from supportedLocales: Set<Locale>?) -> [Locale] {
        let raw: Set<Locale>
        if let supportedLocales, !supportedLocales.isEmpty {
            raw = supportedLocales
        } else {
            let systemSupported = SFSpeechRecognizer.supportedLocales()
            raw = systemSupported.isEmpty
                ? Set(curatedFallbackIdentifiers.map { Locale(identifier: $0) })
                : systemSupported
        }
        return raw.sorted {
            canonicalBCP47($0.identifier).lowercased() < canonicalBCP47($1.identifier).lowercased()
        }
    }

    private static func resolveAutomaticLocale(
        keyboardLanguage: String?,
        preferredLanguages: [String],
        candidates: [Locale]
    ) -> Locale {
        var probes: [String] = []
        if let keyboardLanguage {
            probes.append(keyboardLanguage)
        }
        probes.append(contentsOf: preferredLanguages)
        probes.append(Locale.current.identifier)

        for probe in probes {
            if let matched = matchCandidate(for: probe, in: candidates) {
                return matched
            }
        }
        return matchCandidate(for: "en-US", in: candidates)
            ?? candidates.first
            ?? Locale(identifier: "en-US")
    }

    private static func matchCandidate(for rawIdentifier: String, in candidates: [Locale]) -> Locale? {
        let canonical = canonicalBCP47(rawIdentifier)
        let lower = canonical.lowercased()
        guard !lower.isEmpty, lower != "emoji", lower != "dictation" else {
            return nil
        }

        // 1. Exact canonical BCP-47 match (e.g. "it-IT" or "it_IT" -> "it-IT").
        if let exact = candidates.first(where: { canonicalBCP47($0.identifier).lowercased() == lower }) {
            return exact
        }

        // 2. Language-code match normalizing regional variants like "en_IT" -> "en-US" or "it" -> "it-IT".
        let probeLocale = Locale(identifier: canonical)
        let probeLang = languageCode(for: probeLocale).lowercased()
        let probeScript = probeLocale.language.script?.identifier.lowercased()

        let sameLanguage = candidates.filter {
            languageCode(for: $0).lowercased() == probeLang
        }
        guard !sameLanguage.isEmpty else {
            return nil
        }

        if let probeScript {
            let scriptMatched = sameLanguage.filter {
                $0.language.script?.identifier.lowercased() == probeScript
            }
            if let preferred = pickPreferredDefault(from: scriptMatched, languageCode: probeLang) {
                return preferred
            }
        }

        return pickPreferredDefault(from: sameLanguage, languageCode: probeLang)
    }

    private static func pickPreferredDefault(from locales: [Locale], languageCode: String) -> Locale? {
        guard !locales.isEmpty else { return nil }
        if let preferredIDs = preferredRegionalDefaults[languageCode] {
            for id in preferredIDs {
                if let match = locales.first(where: {
                    canonicalBCP47($0.identifier).caseInsensitiveCompare(id) == .orderedSame
                }) {
                    return match
                }
            }
        }
        return locales.first
    }
}

// MARK: - Pause-Safe Transcript Accumulator

/// Preserves pre-existing drafts and multi-utterance dictation across iOS `SFSpeechRecognizer`
/// silence pauses, empty-partial resets, and silent utterance restarts.
public struct ZDRVoiceTranscriptAccumulator: Sendable, Equatable {
    public var baseDraft: String
    public var committedSegments: [String]
    public var currentUtterance: String
    public var lastSegmentStartTime: TimeInterval?
    public var lastSegmentEndTime: TimeInterval?

    public init(
        baseDraft: String = "",
        committedSegments: [String] = [],
        currentUtterance: String = "",
        lastSegmentStartTime: TimeInterval? = nil,
        lastSegmentEndTime: TimeInterval? = nil
    ) {
        self.baseDraft = baseDraft
        self.committedSegments = committedSegments
        self.currentUtterance = currentUtterance
        self.lastSegmentStartTime = lastSegmentStartTime
        self.lastSegmentEndTime = lastSegmentEndTime
    }

    public var composedText: String {
        var result = baseDraft
        for segment in committedSegments {
            result = ZDRVoiceDictationHelpers.mergeTranscript(prefix: result, liveTranscript: segment)
        }
        result = ZDRVoiceDictationHelpers.mergeTranscript(prefix: result, liveTranscript: currentUtterance)
        return result
    }

    @discardableResult
    public mutating func applyPartial(
        _ text: String,
        segmentStartTime: TimeInterval? = nil,
        segmentEndTime: TimeInterval? = nil
    ) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            if !currentUtterance.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                commitCurrentSegment()
            } else {
                currentUtterance = ""
                lastSegmentStartTime = nil
                lastSegmentEndTime = nil
            }
            return composedText
        }

        if !currentUtterance.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           isPostPauseReset(
               incomingText: trimmed,
               segmentStartTime: segmentStartTime,
               segmentEndTime: segmentEndTime
           ) {
            commitCurrentSegment()
        }

        currentUtterance = trimmed
        if let segmentStartTime {
            lastSegmentStartTime = segmentStartTime
        }
        if let segmentEndTime {
            lastSegmentEndTime = segmentEndTime
        }
        return composedText
    }

    @discardableResult
    public mutating func applyFinal(
        _ text: String,
        segmentStartTime: TimeInterval? = nil,
        segmentEndTime: TimeInterval? = nil
    ) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return commitCurrentSegment()
        }

        if !currentUtterance.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           isPostPauseReset(
               incomingText: trimmed,
               segmentStartTime: segmentStartTime,
               segmentEndTime: segmentEndTime
           ) {
            commitCurrentSegment()
        }

        committedSegments.append(trimmed)
        currentUtterance = ""
        lastSegmentStartTime = nil
        lastSegmentEndTime = nil
        return composedText
    }

    @discardableResult
    public mutating func commitCurrentSegment() -> String {
        let trimmed = currentUtterance.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            committedSegments.append(trimmed)
        }
        currentUtterance = ""
        lastSegmentStartTime = nil
        lastSegmentEndTime = nil
        return composedText
    }

    @discardableResult
    public mutating func discardAndRestoreBase() -> String {
        committedSegments.removeAll()
        currentUtterance = ""
        lastSegmentStartTime = nil
        lastSegmentEndTime = nil
        return baseDraft
    }

    private func isPostPauseReset(
        incomingText: String,
        segmentStartTime: TimeInterval?,
        segmentEndTime: TimeInterval?
    ) -> Bool {
        let existingTrimmed = currentUtterance.trimmingCharacters(in: .whitespacesAndNewlines)
        let incomingTrimmed = incomingText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !existingTrimmed.isEmpty, !incomingTrimmed.isEmpty else {
            return false
        }

        let oldWords = Self.normalizedWords(of: existingTrimmed)
        let newWords = Self.normalizedWords(of: incomingTrimmed)
        let sharesFirstPrefix = Self.sharesLeadingWordPrefix(oldWords: oldWords, newWords: newWords)

        // (a) Timestamp reset or post-pause silence gap when not continuing existing prefix.
        if let start = segmentStartTime {
            if let prevStart = lastSegmentStartTime, start + 0.05 < prevStart {
                return true
            }
            if let prevEnd = lastSegmentEndTime,
               prevEnd > 0.25,
               start >= prevEnd + 0.8,
               !sharesFirstPrefix {
                return true
            }
        }

        // (b) Text-shape reset heuristic when timestamps aren't supplied or didn't reset.
        let commonPrefixWords = Self.commonPrefixWordCount(oldWords, newWords)
        if oldWords.count >= 2, commonPrefixWords == 0, !sharesFirstPrefix {
            // Do not split on Apple Speech number/punctuation normalizations
            // (e.g. "two hundred dollars" -> "200 dollars" or >=50% shared words).
            if Self.hasSubstantialWordOverlap(oldWords: oldWords, newWords: newWords)
                || Self.looksLikeNumericOrPunctuationNormalization(oldWords: oldWords, newWords: newWords) {
                return false
            }
            if newWords.count < oldWords.count {
                return true
            }
            if oldWords.count >= 3 {
                let oldJoined = oldWords.joined(separator: " ")
                let newJoined = newWords.joined(separator: " ")
                if !oldJoined.contains(newJoined) && !newJoined.contains(oldJoined) {
                    return true
                }
            }
        }

        return false
    }

    private static let spokenNumberWords: Set<String> = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
        "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen",
        "seventeen", "eighteen", "nineteen", "twenty", "thirty", "forty", "fifty",
        "sixty", "seventy", "eighty", "ninety", "hundred", "thousand", "million",
        "billion", "point", "percent", "dollar", "dollars", "euro", "euros",
        "uno", "due", "tre", "quattro", "cinque", "sei", "sette", "otto", "nove",
        "dieci", "venti", "trenta", "cento", "mille"
    ]

    private static func hasSubstantialWordOverlap(oldWords: [String], newWords: [String]) -> Bool {
        let minCount = min(oldWords.count, newWords.count)
        guard minCount > 0 else { return false }
        let oldSet = Set(oldWords)
        let sharedCount = newWords.reduce(0) { count, word in
            count + (oldSet.contains(word) ? 1 : 0)
        }
        return sharedCount * 2 >= minCount
    }

    private static func looksLikeNumericOrPunctuationNormalization(oldWords: [String], newWords: [String]) -> Bool {
        let newHasDigits = newWords.contains { word in word.unicodeScalars.contains(where: { CharacterSet.decimalDigits.contains($0) }) }
        guard newHasDigits else { return false }
        let oldHasSpokenNumber = oldWords.contains { spokenNumberWords.contains($0) }
        return oldHasSpokenNumber
    }

    private static func normalizedWords(of text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    private static func sharesLeadingWordPrefix(oldWords: [String], newWords: [String]) -> Bool {
        guard let firstOld = oldWords.first, let firstNew = newWords.first else {
            return false
        }
        return firstOld == firstNew || firstNew.hasPrefix(firstOld) || firstOld.hasPrefix(firstNew)
    }

    private static func commonPrefixWordCount(_ lhs: [String], _ rhs: [String]) -> Int {
        var count = 0
        for (a, b) in zip(lhs, rhs) {
            if a == b {
                count += 1
            } else {
                break
            }
        }
        return count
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
    /// Strictly enforces on-device speech recognition so zero audio ever leaves the device.
    public static func configureOnDeviceRequest(_ request: SFSpeechAudioBufferRecognitionRequest) {
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.taskHint = .dictation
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
        do {
            try audioSession.setCategory(
                .playAndRecord,
                mode: .measurement,
                options: [.allowBluetoothHFP, .defaultToSpeaker, .duckOthers]
            )
        } catch {
            try audioSession.setCategory(.record, mode: .measurement, options: [.duckOthers])
        }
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
    func startHardwareCapture(
        locale: Locale,
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer, SFSpeechAudioBufferRecognitionRequest) -> Void,
        onTimedUpdate: @escaping @Sendable (
            _ transcript: String?,
            _ isFinal: Bool,
            _ segmentStartTime: TimeInterval?,
            _ segmentEndTime: TimeInterval?,
            _ error: Error?
        ) -> Void
    ) throws -> any VoiceActiveCaptureHandle
}

internal extension VoiceSpeechCaptureDriver {
    func startHardwareCapture(
        locale: Locale,
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer, SFSpeechAudioBufferRecognitionRequest) -> Void,
        onTimedUpdate: @escaping @Sendable (
            _ transcript: String?,
            _ isFinal: Bool,
            _ segmentStartTime: TimeInterval?,
            _ segmentEndTime: TimeInterval?,
            _ error: Error?
        ) -> Void
    ) throws -> any VoiceActiveCaptureHandle {
        try startHardwareCapture(
            locale: locale,
            onBuffer: onBuffer,
            onUpdate: { transcript, isFinal, error in
                onTimedUpdate(transcript, isFinal, nil, nil, error)
            }
        )
    }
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
        onTimedUpdate: @escaping @Sendable (
            _ transcript: String?,
            _ isFinal: Bool,
            _ segmentStartTime: TimeInterval?,
            _ segmentEndTime: TimeInterval?,
            _ error: Error?
        ) -> Void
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
            let segments = result?.bestTranscription.segments
            let startTime = segments?.first?.timestamp
            let endTime = segments?.last.map { $0.timestamp + $0.duration }
            onTimedUpdate(
                result?.bestTranscription.formattedString,
                result?.isFinal ?? false,
                startTime,
                endTime,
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
    private let autoRestartOnFinal: Bool
    private let notificationCenter: NotificationCenter
    private static let monotonicOrigin = ContinuousClock.now

    internal static func monotonicSeconds() -> TimeInterval {
        let elapsed = monotonicOrigin.duration(to: ContinuousClock.now)
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    private var activeHandle: (any VoiceActiveCaptureHandle)?
    private var activeLocale: Locale?
    private var activeCallbacks: VoiceDictationCallbacks?
    private var isAudioSessionActive = false
    private var isUserStopping = false
    private var captureGeneration: UInt64 = 0
    private var requestGeneration: UInt64 = 0
    private var lastLevelEmitTime: TimeInterval?
    private var accumulator = ZDRVoiceTranscriptAccumulator()
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?

    init(
        audioSessionController: any VoiceAudioSessionControlling = SystemVoiceAudioSessionController(),
        captureDriver: any VoiceSpeechCaptureDriver = AppleSpeechCaptureDriver(),
        autoRestartOnFinal: Bool = false,
        notificationCenter: NotificationCenter = .default
    ) {
        self.audioSessionController = audioSessionController
        self.captureDriver = captureDriver
        self.autoRestartOnFinal = autoRestartOnFinal
        self.notificationCenter = notificationCenter
    }

    deinit {
        removeInterruptionObserver()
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

        let (generation, reqGen) = lock.withLock { () -> (UInt64, UInt64) in
            captureGeneration &+= 1
            requestGeneration &+= 1
            isUserStopping = false
            activeLocale = locale
            activeCallbacks = callbacks
            accumulator = ZDRVoiceTranscriptAccumulator()
            return (captureGeneration, requestGeneration)
        }

        installInterruptionObserver(generation: generation)

        do {
            try await runOnAudioQueueThrowing { [self] in
                guard self.isCurrentGeneration(generation) else {
                    throw CancellationError()
                }

                try self.activateAudioSessionOffMain(generation: generation)

                let handle: any VoiceActiveCaptureHandle
                do {
                    handle = try self.startDriverCapture(
                        locale: locale,
                        callbacks: callbacks,
                        generation: generation,
                        requestGeneration: reqGen
                    )
                } catch {
                    self.deactivateAudioSessionIfOwnedOffMain()
                    throw error
                }

                let committed = self.lock.withLock { () -> Bool in
                    guard self.captureGeneration == generation,
                          self.requestGeneration == reqGen else { return false }
                    self.activeHandle = handle
                    self.lastLevelEmitTime = nil
                    return true
                }

                guard committed else {
                    handle.stopAudioAndEndInput()
                    handle.cancelRecognitionTask()
                    self.deactivateAudioSessionIfOwnedOffMain()
                    throw CancellationError()
                }
            }
        } catch {
            removeInterruptionObserverIfCurrent(generation: generation)
            throw error
        }

        callbacks.onStarted()
    }

    private func startDriverCapture(
        locale: Locale,
        callbacks: VoiceDictationCallbacks,
        generation: UInt64,
        requestGeneration reqGen: UInt64
    ) throws -> any VoiceActiveCaptureHandle {
        try captureDriver.startHardwareCapture(
            locale: locale,
            onBuffer: { [weak self] buffer, request in
                self?.handleAudioBuffer(
                    buffer,
                    request: request,
                    callbacks: callbacks,
                    generation: generation,
                    requestGeneration: reqGen
                )
            },
            onTimedUpdate: { [weak self] transcript, isFinal, startTime, endTime, error in
                self?.handleRecognitionUpdate(
                    transcript: transcript,
                    isFinal: isFinal,
                    segmentStartTime: startTime,
                    segmentEndTime: endTime,
                    error: error,
                    callbacks: callbacks,
                    generation: generation,
                    requestGeneration: reqGen
                )
            }
        )
    }

    private func installInterruptionObserver(generation: UInt64) {
        removeInterruptionObserver()
        let intObserver = notificationCenter.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else {
                return
            }
            self?.handleAudioSessionInterruption(typeRawValue: rawType, generation: generation)
        }
        let routeObserver = notificationCenter.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt else {
                return
            }
            self?.handleAudioSessionRouteChange(reasonRawValue: rawReason, generation: generation)
        }
        let shouldRemoveImmediately = lock.withLock { () -> Bool in
            guard captureGeneration == generation else { return true }
            interruptionObserver = intObserver
            routeChangeObserver = routeObserver
            return false
        }
        if shouldRemoveImmediately {
            notificationCenter.removeObserver(intObserver)
            notificationCenter.removeObserver(routeObserver)
        }
    }

    private func removeInterruptionObserver() {
        let (intObs, routeObs) = lock.withLock { () -> (NSObjectProtocol?, NSObjectProtocol?) in
            let currentInt = interruptionObserver
            let currentRoute = routeChangeObserver
            interruptionObserver = nil
            routeChangeObserver = nil
            return (currentInt, currentRoute)
        }
        if let intObs {
            notificationCenter.removeObserver(intObs)
        }
        if let routeObs {
            notificationCenter.removeObserver(routeObs)
        }
    }

    private func removeInterruptionObserverIfCurrent(generation: UInt64) {
        let (intObs, routeObs) = lock.withLock { () -> (NSObjectProtocol?, NSObjectProtocol?) in
            guard captureGeneration == generation else { return (nil, nil) }
            let currentInt = interruptionObserver
            let currentRoute = routeChangeObserver
            interruptionObserver = nil
            routeChangeObserver = nil
            return (currentInt, currentRoute)
        }
        if let intObs {
            notificationCenter.removeObserver(intObs)
        }
        if let routeObs {
            notificationCenter.removeObserver(routeObs)
        }
    }

    internal func handleAudioSessionRouteChange(reasonRawValue: UInt, generation: UInt64? = nil) {
        guard AVAudioSession.RouteChangeReason(rawValue: reasonRawValue) == .oldDeviceUnavailable else {
            return
        }
        let outcome = lock.withLock { () -> (callbacks: VoiceDictationCallbacks, pendingFinal: String)? in
            if let generation, captureGeneration != generation {
                return nil
            }
            guard let callbacks = activeCallbacks, activeHandle != nil || isAudioSessionActive else {
                return nil
            }
            let committed = accumulator.commitCurrentSegment()
            accumulator = ZDRVoiceTranscriptAccumulator()
            return (callbacks, committed)
        }
        guard let outcome else { return }
        if !outcome.pendingFinal.isEmpty {
            outcome.callbacks.onFinal(outcome.pendingFinal)
        }
        tearDownCaptureDetached()
        outcome.callbacks.onFinished()
    }

    internal func handleAudioSessionInterruption(typeRawValue: UInt, generation: UInt64? = nil) {
        guard AVAudioSession.InterruptionType(rawValue: typeRawValue) == .began else {
            return
        }
        let outcome = lock.withLock { () -> (callbacks: VoiceDictationCallbacks, pendingFinal: String)? in
            if let generation, captureGeneration != generation {
                return nil
            }
            guard let callbacks = activeCallbacks, activeHandle != nil || isAudioSessionActive else {
                return nil
            }
            let committed = accumulator.commitCurrentSegment()
            accumulator = ZDRVoiceTranscriptAccumulator()
            return (callbacks, committed)
        }
        guard let outcome else { return }
        if !outcome.pendingFinal.isEmpty {
            outcome.callbacks.onFinal(outcome.pendingFinal)
        }
        tearDownCaptureDetached()
        outcome.callbacks.onFinished()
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
        now: TimeInterval = AppleSpeechVoiceDictationBackend.monotonicSeconds(),
        generation: UInt64? = nil,
        requestGeneration reqGen: UInt64? = nil
    ) {
        if !matchesGenerations(generation: generation, requestGeneration: reqGen) {
            return
        }
        request.append(buffer)
        let shouldEmit: Bool = lock.withLock {
            if let generation, captureGeneration != generation {
                return false
            }
            if let reqGen, requestGeneration != reqGen {
                return false
            }
            if let previous = lastLevelEmitTime, now - previous < 0.025 {
                return false
            }
            lastLevelEmitTime = now
            return true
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
        handleRecognitionUpdate(
            transcript: transcript,
            isFinal: isFinal,
            segmentStartTime: nil,
            segmentEndTime: nil,
            error: error,
            callbacks: callbacks,
            generation: generation,
            requestGeneration: nil,
            continueListeningOnFinal: nil
        )
    }

    internal func handleRecognitionUpdate(
        transcript: String?,
        isFinal: Bool,
        segmentStartTime: TimeInterval?,
        segmentEndTime: TimeInterval?,
        error: Error?,
        callbacks: VoiceDictationCallbacks,
        generation: UInt64? = nil,
        requestGeneration reqGen: UInt64? = nil,
        continueListeningOnFinal: Bool? = nil
    ) {
        if !matchesGenerations(generation: generation, requestGeneration: reqGen) {
            return
        }
        if let transcript {
            if isFinal {
                let outcome = lock.withLock {
                    () -> (
                        finalText: String,
                        shouldRestart: Bool,
                        locale: Locale?,
                        nextSessionGen: UInt64,
                        nextReqGen: UInt64,
                        oldHandle: (any VoiceActiveCaptureHandle)?
                    ) in
                    let finalized = accumulator.applyFinal(
                        transcript,
                        segmentStartTime: segmentStartTime,
                        segmentEndTime: segmentEndTime
                    )
                    let wantsContinue = continueListeningOnFinal ?? (autoRestartOnFinal && !isUserStopping)
                    if wantsContinue,
                       !isUserStopping,
                       let locale = activeLocale,
                       let existingHandle = activeHandle {
                        accumulator = ZDRVoiceTranscriptAccumulator()
                        requestGeneration &+= 1
                        activeHandle = nil
                        return (finalized, true, locale, captureGeneration, requestGeneration, existingHandle)
                    }
                    accumulator = ZDRVoiceTranscriptAccumulator()
                    return (finalized, false, nil, captureGeneration, requestGeneration, nil)
                }

                if !outcome.finalText.isEmpty {
                    callbacks.onFinal(outcome.finalText)
                }

                if outcome.shouldRestart, let locale = outcome.locale {
                    restartRecognitionSegmentOffMain(
                        oldHandle: outcome.oldHandle,
                        locale: locale,
                        callbacks: callbacks,
                        generation: outcome.nextSessionGen,
                        requestGeneration: outcome.nextReqGen
                    )
                    return
                }

                tearDownCaptureDetached()
                callbacks.onFinished()
                return
            } else {
                let updated = lock.withLock {
                    accumulator.applyPartial(
                        transcript,
                        segmentStartTime: segmentStartTime,
                        segmentEndTime: segmentEndTime
                    )
                }
                if !updated.isEmpty {
                    callbacks.onPartial(updated)
                }
            }
        }
        if let error {
            let mapped = ZDRVoiceDictationHelpers.mapRecognitionError(error)
            let pendingText = lock.withLock { () -> String in
                let committed = accumulator.commitCurrentSegment()
                accumulator = ZDRVoiceTranscriptAccumulator()
                return committed
            }
            if !pendingText.isEmpty {
                callbacks.onFinal(pendingText)
            }
            tearDownCaptureDetached()
            if mapped == .cancelled {
                callbacks.onFinished()
            } else {
                callbacks.onError(mapped)
            }
        }
    }

    private func restartRecognitionSegmentOffMain(
        oldHandle: (any VoiceActiveCaptureHandle)?,
        locale: Locale,
        callbacks: VoiceDictationCallbacks,
        generation: UInt64,
        requestGeneration reqGen: UInt64
    ) {
        audioSessionQueue.async { [self] in
            oldHandle?.stopAudioAndEndInput()
            oldHandle?.cancelRecognitionTask()

            let stillActive = self.lock.withLock {
                self.captureGeneration == generation
                    && self.requestGeneration == reqGen
                    && !self.isUserStopping
            }
            guard stillActive else { return }

            do {
                let newHandle = try self.startDriverCapture(
                    locale: locale,
                    callbacks: callbacks,
                    generation: generation,
                    requestGeneration: reqGen
                )
                let committed = self.lock.withLock { () -> Bool in
                    guard self.captureGeneration == generation,
                          self.requestGeneration == reqGen,
                          !self.isUserStopping else {
                        return false
                    }
                    self.activeHandle = newHandle
                    return true
                }
                if !committed {
                    newHandle.stopAudioAndEndInput()
                    newHandle.cancelRecognitionTask()
                }
            } catch {
                let mapped = ZDRVoiceDictationHelpers.mapRecognitionError(error)
                self.tearDownCaptureDetached()
                if mapped == .cancelled {
                    callbacks.onFinished()
                } else {
                    callbacks.onError(mapped)
                }
            }
        }
    }

    func finishAudioInput() async {
        lock.withLock {
            isUserStopping = true
        }
        await stopAudioCapture(cancelTask: false)
    }

    func tearDownCapture() async {
        removeInterruptionObserver()
        await stopAudioCapture(cancelTask: true)
    }

    func tearDownCaptureDetached() {
        removeInterruptionObserver()
        guard let snapshot = takeCaptureSnapshot(cancelTask: true) else {
            return
        }
        audioSessionQueue.async { [self] in
            self.executeCleanup(snapshot: snapshot)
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

    private func matchesGenerations(generation: UInt64?, requestGeneration reqGen: UInt64?) -> Bool {
        lock.withLock {
            if let generation, captureGeneration != generation {
                return false
            }
            if let reqGen, requestGeneration != reqGen {
                return false
            }
            return true
        }
    }

    private func takeCaptureSnapshot(cancelTask: Bool) -> CaptureCleanupSnapshot? {
        lock.withLock { () -> CaptureCleanupSnapshot? in
            if cancelTask {
                captureGeneration &+= 1
                requestGeneration &+= 1
                isUserStopping = false
                activeLocale = nil
                activeCallbacks = nil
                accumulator = ZDRVoiceTranscriptAccumulator()
            }
            let currentHandle = activeHandle
            let deactivate = isAudioSessionActive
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

    private func executeCleanup(snapshot: CaptureCleanupSnapshot) {
        snapshot.handle?.stopAudioAndEndInput()
        if snapshot.cancelTask {
            snapshot.handle?.cancelRecognitionTask()
        }
        if snapshot.shouldDeactivateSession {
            deactivateAudioSessionIfOwnedOffMain()
        }
    }

    private func stopAudioCapture(cancelTask: Bool) async {
        guard let snapshot = takeCaptureSnapshot(cancelTask: cancelTask) else {
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            audioSessionQueue.async { [self] in
                self.executeCleanup(snapshot: snapshot)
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
    private let stopFlushTimeoutNanoseconds: UInt64
    private let lock = NSLock()
    private var activeContinuation: AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation?
    private var activeStartTask: Task<Void, Never>?
    private var isActiveSession = false
    private var isStopping = false
    private var didReceiveStopFlush = false
    private var stopFlushWaiters: [CheckedContinuation<Void, Never>] = []
    private var sessionToken: UInt64 = 0

    public convenience init() {
        self.init(backend: AppleSpeechVoiceDictationBackend(autoRestartOnFinal: true))
    }

    internal init(
        backend: any VoiceDictationBackend,
        stopFlushTimeoutNanoseconds: UInt64 = 350_000_000
    ) {
        self.backend = backend
        self.stopFlushTimeoutNanoseconds = stopFlushTimeoutNanoseconds
    }

    deinit {
        activeStartTask?.cancel()
        let waiters = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            let current = stopFlushWaiters
            stopFlushWaiters.removeAll()
            return current
        }
        for waiter in waiters {
            waiter.resume()
        }
        backend.tearDownCaptureDetached()
    }

    public var isOnDeviceRecognitionAvailable: Bool {
        let effectiveLocale = ZDRVoiceLanguageCatalog.resolveEffectiveLocale(selection: .automatic)
        return backend.isOnDeviceAvailable(locale: effectiveLocale)
    }

    public func startDictation(locale: Locale = .current) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        return AsyncThrowingStream { continuation in
            let (token, previousTask, previousContinuation, hadPreviousSession, staleWaiters) = self.lock.withLock {
                () -> (
                    UInt64,
                    Task<Void, Never>?,
                    AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation?,
                    Bool,
                    [CheckedContinuation<Void, Never>]
                ) in
                let prevTask = self.activeStartTask
                let prevCont = self.activeContinuation
                let prevActive = self.isActiveSession || prevTask != nil || prevCont != nil
                let waiters = self.stopFlushWaiters
                self.stopFlushWaiters.removeAll()
                self.sessionToken &+= 1
                let nextToken = self.sessionToken
                self.activeStartTask = nil
                self.activeContinuation = continuation
                self.isActiveSession = true
                self.isStopping = false
                self.didReceiveStopFlush = false
                return (nextToken, prevTask, prevCont, prevActive, waiters)
            }

            // Tear down any superseded session cleanly without affecting the newly registered token.
            for waiter in staleWaiters {
                waiter.resume()
            }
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
        let (token, taskToCancel, shouldStop) = lock.withLock {
            () -> (UInt64, Task<Void, Never>?, Bool) in
            guard isActiveSession, !isStopping else {
                return (sessionToken, nil, false)
            }
            isStopping = true
            didReceiveStopFlush = false
            let task = activeStartTask
            return (sessionToken, task, true)
        }
        guard shouldStop else { return }
        taskToCancel?.cancel()

        // Keep `activeContinuation` & `sessionToken` live while ending audio so Apple Speech can
        // flush its trailing final transcript instead of dropping the last spoken words.
        await backend.finishAudioInput()
        await waitForStopFlush(token: token, timeoutNanoseconds: stopFlushTimeoutNanoseconds)

        let (continuationToFinish, waiters, tearDownToken) = lock.withLock {
            () -> (AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation?, [CheckedContinuation<Void, Never>], UInt64?) in
            guard sessionToken == token else {
                return (nil, [], nil)
            }
            let cont = activeContinuation
            let pendingWaiters = stopFlushWaiters
            stopFlushWaiters.removeAll()
            activeStartTask = nil
            activeContinuation = nil
            isActiveSession = false
            isStopping = false
            sessionToken &+= 1
            return (cont, pendingWaiters, sessionToken)
        }
        for waiter in waiters {
            waiter.resume()
        }
        if let continuationToFinish {
            continuationToFinish.yield(.stopped)
            continuationToFinish.finish()
        }
        if let tearDownToken, lock.withLock({ !isActiveSession && sessionToken == tearDownToken }) {
            await backend.tearDownCapture()
        }
    }

    public func cancelDictation() async {
        let (taskToCancel, continuationToFinish, waiters, tearDownToken) = lock.withLock {
            () -> (
                Task<Void, Never>?,
                AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation?,
                [CheckedContinuation<Void, Never>],
                UInt64?
            ) in
            let hadActive = isActiveSession || activeStartTask != nil || activeContinuation != nil
            let task = activeStartTask
            let cont = activeContinuation
            let pendingWaiters = stopFlushWaiters
            stopFlushWaiters.removeAll()
            activeStartTask = nil
            activeContinuation = nil
            isActiveSession = false
            isStopping = false
            if hadActive {
                sessionToken &+= 1
            }
            return (task, cont, pendingWaiters, hadActive ? sessionToken : nil)
        }
        for waiter in waiters {
            waiter.resume()
        }
        taskToCancel?.cancel()
        if let tearDownToken, lock.withLock({ !isActiveSession && sessionToken == tearDownToken }) {
            await backend.tearDownCapture()
        }
        if let continuationToFinish {
            continuationToFinish.yield(.stopped)
            continuationToFinish.finish()
        }
    }

    // MARK: - Internal Session Lifecycle

    private func waitForStopFlush(token: UInt64, timeoutNanoseconds: UInt64) async {
        let alreadyDone = lock.withLock {
            !isActiveSession || sessionToken != token || didReceiveStopFlush
        }
        guard !alreadyDone else { return }

        let timeoutTask = Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(nanoseconds: timeoutNanoseconds)
            self?.signalStopFlush(token: token)
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let shouldResumeImmediately = lock.withLock { () -> Bool in
                guard isActiveSession, sessionToken == token, !didReceiveStopFlush else {
                    return true
                }
                stopFlushWaiters.append(continuation)
                return false
            }
            if shouldResumeImmediately {
                continuation.resume()
            }
        }
        timeoutTask.cancel()
    }

    private func signalStopFlush(token: UInt64) {
        let waiters = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            guard sessionToken == token else { return [] }
            didReceiveStopFlush = true
            let current = stopFlushWaiters
            stopFlushWaiters.removeAll()
            return current
        }
        for waiter in waiters {
            waiter.resume()
        }
    }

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
                guard let self else { return }
                self.yieldIfActive(token: token, .finalTranscript(text))
                let stopping = self.lock.withLock { self.sessionToken == token && self.isStopping }
                if stopping {
                    self.signalStopFlush(token: token)
                }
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
            lock.withLock {
                if sessionToken == token {
                    activeStartTask = nil
                }
            }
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
        let (continuation, waiters) = lock.withLock {
            () -> (AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation?, [CheckedContinuation<Void, Never>]) in
            guard isActiveSession, sessionToken == token else { return (nil, []) }
            isActiveSession = false
            isStopping = false
            didReceiveStopFlush = true
            activeStartTask = nil
            let cont = activeContinuation
            activeContinuation = nil
            let pendingWaiters = stopFlushWaiters
            stopFlushWaiters.removeAll()
            return (cont, pendingWaiters)
        }
        for waiter in waiters {
            waiter.resume()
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
        let (taskToCancel, continuationToFinish, waiters, matched) = lock.withLock {
            () -> (
                Task<Void, Never>?,
                AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation?,
                [CheckedContinuation<Void, Never>],
                Bool
            ) in
            guard sessionToken == token else { return (nil, nil, [], false) }
            sessionToken &+= 1
            let task = activeStartTask
            let cont = activeContinuation
            let pendingWaiters = stopFlushWaiters
            stopFlushWaiters.removeAll()
            activeStartTask = nil
            activeContinuation = nil
            isActiveSession = false
            isStopping = false
            return (task, cont, pendingWaiters, true)
        }
        guard matched else { return }
        for waiter in waiters {
            waiter.resume()
        }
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
