import AVFoundation
#if canImport(Accelerate)
import Accelerate
#endif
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

    private static func isSystemDictationDisabledReason(_ reason: String) -> Bool {
        let lower = reason.lowercased()
        return lower.contains("disabled") && (lower.contains("dictation") || lower.contains("siri"))
    }

    public var requiresSettingsPermission: Bool {
        switch self {
        case .speechPermissionDenied, .microphonePermissionDenied:
            return true
        case .recognitionFailed(let reason):
            return Self.isSystemDictationDisabledReason(reason)
        case .onDeviceRecognitionUnavailable, .audioSessionFailed, .cancelled:
            return false
        }
    }

    /// Stable, privacy-safe classification for telemetry triage. It separates
    /// the expected user-setting / device-locale conditions (dictation off in
    /// iOS Settings, permission denied, on-device model unavailable) from
    /// failures that may indicate a real capture/recognition bug.
    public var telemetryReason: String {
        switch self {
        case .speechPermissionDenied:
            return "speech_permission_denied"
        case .microphonePermissionDenied:
            return "microphone_permission_denied"
        case .onDeviceRecognitionUnavailable:
            return "on_device_unavailable"
        case .audioSessionFailed:
            return "audio_session_failed"
        case .recognitionFailed(let reason):
            return Self.isSystemDictationDisabledReason(reason)
                ? "system_dictation_disabled"
                : "recognition_failed"
        case .cancelled:
            return "cancelled"
        }
    }

    /// True when the failure is an expected user-setting or device-locale
    /// condition that the user can resolve (or that the device simply does not
    /// support), not a defect in the dictation pipeline.
    public var isExpectedUserCondition: Bool {
        switch self {
        case .speechPermissionDenied, .microphonePermissionDenied, .onDeviceRecognitionUnavailable:
            return true
        case .recognitionFailed(let reason):
            return Self.isSystemDictationDisabledReason(reason)
        case .audioSessionFailed, .cancelled:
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
            return "On-device dictation is unavailable on this device. Audio is never sent off your device."
        case .audioSessionFailed:
            return "Could not start the microphone right now. Try again in a moment."
        case .recognitionFailed(let reason):
            if Self.isSystemDictationDisabledReason(reason) {
                return "Dictation is turned off in Settings. Turn on Enable Dictation under Settings > General > Keyboard."
            }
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

    internal static let preferredRegionalDefaults: [String: [String]] = [
        "en": ["en-US", "en-GB", "en-AU", "en-CA"],
        "es": ["es-ES", "es-US", "es-MX", "es-419"],
        "zh": ["zh-CN", "zh-TW", "zh-HK"],
        "hi": ["hi-IN"],
        "ar": ["ar-SA", "ar-AE", "ar-EG"],
        "pt": ["pt-BR", "pt-PT"],
        "fr": ["fr-FR", "fr-CA", "fr-CH"],
        "de": ["de-DE", "de-AT", "de-CH"],
        "it": ["it-IT", "it-CH"],
        "ja": ["ja-JP"],
        "ko": ["ko-KR"],
        "ru": ["ru-RU"],
        "tr": ["tr-TR"],
        "nl": ["nl-NL", "nl-BE"],
        "pl": ["pl-PL"],
        "uk": ["uk-UA"],
        "sv": ["sv-SE"],
        "da": ["da-DK"],
        "fi": ["fi-FI"],
        "nb": ["nb-NO"],
        "el": ["el-GR"],
        "he": ["he-IL"],
        "th": ["th-TH"],
        "vi": ["vi-VN"],
        "id": ["id-ID"],
        "cs": ["cs-CZ"],
        "ro": ["ro-RO"],
        "hu": ["hu-HU"],
        "sk": ["sk-SK"],
        "hr": ["hr-HR"],
        "ca": ["ca-ES"],
        "ms": ["ms-MY"]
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

    private static let systemInstalledLocalesLock = NSLock()
    nonisolated(unsafe) private static var cachedSystemInstalledLocales: Set<Locale>?

    internal static func systemInstalledOnDeviceLocales() -> Set<Locale> {
        systemInstalledLocalesLock.withLock {
            if let cached = cachedSystemInstalledLocales {
                return cached
            }
            let installed = SFSpeechRecognizer.supportedLocales().filter { locale in
                SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition == true
            }
            cachedSystemInstalledLocales = installed
            return installed
        }
    }

    public static func availableOnDeviceOptions(
        supportedLocales: Set<Locale>? = nil,
        onDeviceCheck: ((Locale) -> Bool)? = nil
    ) -> [ZDRVoiceLanguageOption] {
        var filtered: Set<Locale>
        if supportedLocales == nil && onDeviceCheck == nil {
            filtered = systemInstalledOnDeviceLocales()
        } else {
            let sourceLocales = supportedLocales ?? SFSpeechRecognizer.supportedLocales()
            let checker: (Locale) -> Bool = onDeviceCheck ?? { locale in
                SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition == true
            }
            filtered = sourceLocales.filter { checker($0) }
        }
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
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(
                    returning: availableOnDeviceOptions(
                        supportedLocales: supportedLocales,
                        onDeviceCheck: onDeviceCheck
                    )
                )
            }
        }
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

    private static let systemSupportedCandidatesLock = NSLock()
    nonisolated(unsafe) private static var cachedSystemSupportedCandidates: [Locale]?

    private static func resolvedCandidates(from supportedLocales: Set<Locale>?) -> [Locale] {
        if let supportedLocales, !supportedLocales.isEmpty {
            return supportedLocales
                .map { (locale: $0, key: canonicalBCP47($0.identifier).lowercased()) }
                .sorted { $0.key < $1.key }
                .map(\.locale)
        }
        return systemSupportedCandidatesLock.withLock {
            if let cached = cachedSystemSupportedCandidates {
                return cached
            }
            let systemSupported = SFSpeechRecognizer.supportedLocales()
            let raw = systemSupported.isEmpty
                ? Set(curatedFallbackIdentifiers.map { Locale(identifier: $0) })
                : systemSupported
            let sorted = raw
                .map { (locale: $0, key: canonicalBCP47($0.identifier).lowercased()) }
                .sorted { $0.key < $1.key }
                .map(\.locale)
            cachedSystemSupportedCandidates = sorted
            return sorted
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
    public var baseDraft: String {
        didSet { rebuildCommittedPrefix() }
    }
    public var committedSegments: [String] {
        get { _committedSegments }
        set {
            _committedSegments = newValue
            rebuildCommittedPrefix()
        }
    }
    private var _committedSegments: [String]
    private var cachedCommittedPrefix: String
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
        self._committedSegments = committedSegments
        self.cachedCommittedPrefix = Self.computeCommittedPrefix(
            baseDraft: baseDraft,
            committedSegments: committedSegments
        )
        self.currentUtterance = currentUtterance
        self.lastSegmentStartTime = lastSegmentStartTime
        self.lastSegmentEndTime = lastSegmentEndTime
    }

    public var composedText: String {
        ZDRVoiceDictationHelpers.mergeTranscript(
            prefix: cachedCommittedPrefix,
            liveTranscript: currentUtterance
        )
    }

    private mutating func appendCommittedSegment(_ segment: String) {
        _committedSegments.append(segment)
        cachedCommittedPrefix = ZDRVoiceDictationHelpers.mergeTranscript(
            prefix: cachedCommittedPrefix,
            liveTranscript: segment
        )
    }

    private mutating func rebuildCommittedPrefix() {
        cachedCommittedPrefix = Self.computeCommittedPrefix(
            baseDraft: baseDraft,
            committedSegments: _committedSegments
        )
    }

    private static func computeCommittedPrefix(
        baseDraft: String,
        committedSegments: [String]
    ) -> String {
        var result = baseDraft
        for segment in committedSegments {
            result = ZDRVoiceDictationHelpers.mergeTranscript(prefix: result, liveTranscript: segment)
        }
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

        appendCommittedSegment(trimmed)
        currentUtterance = ""
        lastSegmentStartTime = nil
        lastSegmentEndTime = nil
        return composedText
    }

    @discardableResult
    public mutating func replaceCurrentUtterance(_ text: String) -> String {
        currentUtterance = text.trimmingCharacters(in: .whitespacesAndNewlines)
        lastSegmentStartTime = nil
        lastSegmentEndTime = nil
        return composedText
    }

    @discardableResult
    public mutating func commitCurrentSegment() -> String {
        let trimmed = currentUtterance.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            appendCommittedSegment(trimmed)
        }
        currentUtterance = ""
        lastSegmentStartTime = nil
        lastSegmentEndTime = nil
        return composedText
    }

    @discardableResult
    public mutating func discardAndRestoreBase() -> String {
        _committedSegments.removeAll()
        cachedCommittedPrefix = baseDraft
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
    case detectedLocale(Locale)
    case revisedSegment(String)
    case stopped
}

public protocol ZDRVoiceDictationEngine: Sendable {
    var isOnDeviceRecognitionAvailable: Bool { get }
    func startDictation(locale: Locale) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error>
    func startDictation(
        locale: Locale,
        automaticLanguageCandidates: [Locale]
    ) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error>
    func stopDictation() async
    func cancelDictation() async
}

public extension ZDRVoiceDictationEngine {
    func startDictation() -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        startDictation(locale: .current)
    }

    func startDictation(
        locale: Locale,
        automaticLanguageCandidates: [Locale]
    ) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        startDictation(locale: locale)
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

    /// Computes the mean positive confidence (`> 0`) across `SFTranscriptionSegment` entries,
    /// returning `nil` if no positive confidence values have been reported yet.
    public static func averageSegmentConfidence(from segments: [SFTranscriptionSegment]?) -> Double? {
        guard let segments, !segments.isEmpty else { return nil }
        return averageSegmentConfidence(fromValues: segments.map { Double($0.confidence) })
    }

    internal static func averageSegmentConfidence(fromValues confidences: [Double]) -> Double? {
        var sum = 0.0
        var count = 0
        for value in confidences where value > 0.0 {
            sum += min(max(value, 0.0), 1.0)
            count += 1
        }
        guard count > 0 else { return nil }
        return sum / Double(count)
    }

    /// Computes a smooth normalized microphone level in `0.0 ... 1.0` from mono PCM float samples.
    public static func normalizedAudioLevel(from samples: [Float]) -> Double {
        guard !samples.isEmpty else { return 0.0 }
        let rms: Double
        #if canImport(Accelerate)
        var rmsFloat: Float = 0.0
        samples.withUnsafeBufferPointer { buf in
            vDSP_rmsqv(buf.baseAddress!, 1, &rmsFloat, vDSP_Length(buf.count))
        }
        rms = Double(rmsFloat)
        #else
        var sumSquares: Double = 0.0
        for sample in samples {
            let value = Double(sample)
            sumSquares += value * value
        }
        rms = sqrt(sumSquares / Double(samples.count))
        #endif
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
        let rms: Double
        #if canImport(Accelerate)
        var rmsFloat: Float = 0.0
        vDSP_rmsqv(channelPointer, 1, &rmsFloat, vDSP_Length(frameCount))
        rms = Double(rmsFloat)
        #else
        var sumSquares: Double = 0.0
        for index in 0..<frameCount {
            let value = Double(channelPointer[index])
            sumSquares += value * value
        }
        rms = sqrt(sumSquares / Double(frameCount))
        #endif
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
    let onDetectedLocale: @Sendable (Locale) -> Void
    let onRevisedSegment: @Sendable (String) -> Void
    let onError: @Sendable (ZDRVoiceDictationError) -> Void
    let onFinished: @Sendable () -> Void

    init(
        onStarted: @escaping @Sendable () -> Void,
        onAudioLevel: @escaping @Sendable (Double) -> Void,
        onPartial: @escaping @Sendable (String) -> Void,
        onFinal: @escaping @Sendable (String) -> Void,
        onDetectedLocale: @escaping @Sendable (Locale) -> Void = { _ in },
        onRevisedSegment: @escaping @Sendable (String) -> Void = { _ in },
        onError: @escaping @Sendable (ZDRVoiceDictationError) -> Void,
        onFinished: @escaping @Sendable () -> Void
    ) {
        self.onStarted = onStarted
        self.onAudioLevel = onAudioLevel
        self.onPartial = onPartial
        self.onFinal = onFinal
        self.onDetectedLocale = onDetectedLocale
        self.onRevisedSegment = onRevisedSegment
        self.onError = onError
        self.onFinished = onFinished
    }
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
    func startCapture(
        locale: Locale,
        automaticLanguageCandidates: [Locale],
        callbacks: VoiceDictationCallbacks
    ) async throws
    func finishAudioInput() async
    func tearDownCapture() async
    func tearDownCaptureDetached()
}

internal extension VoiceDictationBackend {
    func startCapture(
        locale: Locale,
        automaticLanguageCandidates: [Locale],
        callbacks: VoiceDictationCallbacks
    ) async throws {
        try await startCapture(locale: locale, callbacks: callbacks)
    }

    func tearDownCaptureDetached() {
        Task.detached(priority: .utility) {
            await self.tearDownCapture()
        }
    }
}

internal typealias VoiceTimedUpdateHandler = @Sendable (
    _ transcript: String?,
    _ isFinal: Bool,
    _ segmentStartTime: TimeInterval?,
    _ segmentEndTime: TimeInterval?,
    _ averageConfidence: Double?,
    _ error: Error?
) -> Void

internal struct SendablePCMBufferList: @unchecked Sendable {
    let buffers: [AVAudioPCMBuffer]

    init(_ buffers: [AVAudioPCMBuffer]) {
        self.buffers = buffers
    }

    func zeroizeAll() {
        for buffer in buffers {
            ZDRVoiceUtteranceAudioBuffer.zeroize(buffer)
        }
    }
}

internal protocol VoiceActiveCaptureHandle: AnyObject, Sendable {
    func stopAudioAndEndInput()
    func cancelRecognitionTask()
    func pauseRecognitionForProbe()
    func resumeRecognitionAfterProbe(
        locale: Locale,
        replayBuffers: [AVAudioPCMBuffer],
        onUpdate: @escaping VoiceTimedUpdateHandler
    ) throws -> Bool
}

internal extension VoiceActiveCaptureHandle {
    func pauseRecognitionForProbe() {}

    func resumeRecognitionAfterProbe(
        locale: Locale,
        replayBuffers: [AVAudioPCMBuffer],
        onUpdate: @escaping VoiceTimedUpdateHandler
    ) throws -> Bool {
        false
    }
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
    func startHardwareCapture(
        locale: Locale,
        onAudioBuffer: @escaping @Sendable (AVAudioPCMBuffer, SFSpeechAudioBufferRecognitionRequest?) -> Void,
        onDetailedUpdate: @escaping VoiceTimedUpdateHandler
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

    func startHardwareCapture(
        locale: Locale,
        onAudioBuffer: @escaping @Sendable (AVAudioPCMBuffer, SFSpeechAudioBufferRecognitionRequest?) -> Void,
        onDetailedUpdate: @escaping VoiceTimedUpdateHandler
    ) throws -> any VoiceActiveCaptureHandle {
        try startHardwareCapture(
            locale: locale,
            onBuffer: { buffer, request in
                onAudioBuffer(buffer, request)
            },
            onTimedUpdate: { transcript, isFinal, startTime, endTime, error in
                onDetailedUpdate(transcript, isFinal, startTime, endTime, nil, error)
            }
        )
    }
}

internal final class AppleSpeechActiveCaptureHandle: VoiceActiveCaptureHandle, @unchecked Sendable {
    internal typealias ResumeTaskStarter = @Sendable (
        _ locale: Locale,
        _ request: SFSpeechAudioBufferRecognitionRequest,
        _ onUpdate: @escaping VoiceTimedUpdateHandler
    ) throws -> @Sendable () -> Void

    private let lock = NSLock()
    private let resumeTaskStarter: ResumeTaskStarter
    private var engine: AVAudioEngine?
    private var isActive: Bool
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var cancelTaskAction: (@Sendable () -> Void)?
    private var stopAudioAction: (@Sendable () -> Void)?
    private var hasTap: Bool

    internal typealias RecognizerStarter = @Sendable (
        _ locale: Locale,
        _ request: SFSpeechAudioBufferRecognitionRequest,
        _ resultHandler: @escaping @Sendable (SFSpeechRecognitionResult?, Error?) -> Void
    ) throws -> any SpeechTaskCancelable

    internal static func makeLiveResumeTaskStarter(
        recognizerStarter: @escaping RecognizerStarter = AppleSpeechCaptureDriver.liveRecognitionTaskStarter
    ) -> ResumeTaskStarter {
        { locale, request, onUpdate in
            let task = try recognizerStarter(
                locale,
                request,
                AppleSpeechCaptureDriver.makeRecognitionResultHandler(onUpdate)
            )
            let box = CancelableSpeechTaskBox(task)
            return { box.cancel() }
        }
    }

    internal static let liveResumeTaskStarter: ResumeTaskStarter = makeLiveResumeTaskStarter()

    init(
        engine: AVAudioEngine?,
        request: SFSpeechAudioBufferRecognitionRequest,
        task: (any SpeechTaskCancelable)?,
        hasTap: Bool = true,
        stopAudioAction: (@Sendable () -> Void)? = nil,
        resumeTaskStarter: @escaping ResumeTaskStarter = AppleSpeechActiveCaptureHandle.liveResumeTaskStarter
    ) {
        self.engine = engine
        self.isActive = true
        self.request = request
        if let task {
            let box = CancelableSpeechTaskBox(task)
            self.cancelTaskAction = { box.cancel() }
        }
        self.hasTap = hasTap
        self.stopAudioAction = stopAudioAction
        self.resumeTaskStarter = resumeTaskStarter
    }

    func currentRequest() -> SFSpeechAudioBufferRecognitionRequest? {
        lock.withLock { request }
    }

    func attachCancelTaskAction(_ cancelAction: @escaping @Sendable () -> Void) {
        let shouldCancel = lock.withLock { () -> Bool in
            guard isActive else { return true }
            cancelTaskAction = cancelAction
            return false
        }
        if shouldCancel {
            cancelAction()
        }
    }

    func pauseRecognitionForProbe() {
        let (oldReq, oldCancel) = lock.withLock {
            () -> (SFSpeechAudioBufferRecognitionRequest?, (@Sendable () -> Void)?) in
            let r = request
            let c = cancelTaskAction
            request = nil
            cancelTaskAction = nil
            return (r, c)
        }
        oldReq?.endAudio()
        oldCancel?()
    }

    func resumeRecognitionAfterProbe(
        locale: Locale,
        replayBuffers: [AVAudioPCMBuffer],
        onUpdate: @escaping VoiceTimedUpdateHandler
    ) throws -> Bool {
        guard lock.withLock({ isActive }) else { return false }

        let newRequest = SFSpeechAudioBufferRecognitionRequest()
        ZDRVoiceDictationHelpers.configureOnDeviceRequest(newRequest)
        guard newRequest.requiresOnDeviceRecognition else {
            throw ZDRVoiceDictationError.onDeviceRecognitionUnavailable
        }

        for buffer in replayBuffers {
            newRequest.append(buffer)
        }

        let attachedRequest = lock.withLock { () -> Bool in
            guard isActive else { return false }
            request = newRequest
            return true
        }
        guard attachedRequest else {
            newRequest.endAudio()
            return false
        }

        do {
            let cancelAction = try resumeTaskStarter(locale, newRequest, onUpdate)
            attachCancelTaskAction(cancelAction)
            return true
        } catch {
            lock.withLock {
                if request === newRequest {
                    request = nil
                }
            }
            newRequest.endAudio()
            throw error
        }
    }

    func stopAudioAndEndInput() {
        let (eng, req, tap, customStop) = lock.withLock {
            () -> (AVAudioEngine?, SFSpeechAudioBufferRecognitionRequest?, Bool, (@Sendable () -> Void)?) in
            let e = engine
            let r = request
            let t = hasTap
            let s = stopAudioAction
            isActive = false
            engine = nil
            request = nil
            hasTap = false
            stopAudioAction = nil
            return (e, r, t, s)
        }
        if let customStop {
            customStop()
        } else {
            if tap {
                eng?.inputNode.removeTap(onBus: 0)
            }
            eng?.stop()
        }
        req?.endAudio()
    }

    func cancelRecognitionTask() {
        let currentCancel = lock.withLock { () -> (@Sendable () -> Void)? in
            let c = cancelTaskAction
            cancelTaskAction = nil
            return c
        }
        currentCancel?()
    }
}

internal struct AppleSpeechCaptureDriver: VoiceSpeechCaptureDriver {
    internal protocol AudioEngineAdapter: AnyObject, Sendable {
        var inputSampleRate: Double { get }
        var inputChannelCount: UInt32 { get }
        func installInputTap(
            bufferSize: AVAudioFrameCount,
            handler: @escaping @Sendable (AVAudioPCMBuffer) -> Void
        )
        func removeInputTap()
        func prepare()
        func start() throws
        func stop()
    }

    internal typealias AudioEngineFactory = @Sendable () -> any AudioEngineAdapter
    internal typealias RecognizerAvailabilityCheck = @Sendable (Locale) -> Bool
    internal typealias RecognitionTaskStarter = @Sendable (
        _ locale: Locale,
        _ request: SFSpeechAudioBufferRecognitionRequest,
        _ resultHandler: @escaping @Sendable (SFSpeechRecognitionResult?, Error?) -> Void
    ) throws -> any SpeechTaskCancelable

    private let availabilityCheck: RecognizerAvailabilityCheck
    private let audioEngineFactory: AudioEngineFactory
    private let taskStarter: RecognitionTaskStarter

    internal static func liveRecognitionTaskStarter(
        locale: Locale,
        request: SFSpeechAudioBufferRecognitionRequest,
        resultHandler: @escaping @Sendable (SFSpeechRecognitionResult?, Error?) -> Void
    ) throws -> any SpeechTaskCancelable {
        guard let recognizer = SFSpeechRecognizer(locale: locale),
              recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            throw ZDRVoiceDictationError.onDeviceRecognitionUnavailable
        }
        return recognizer.recognitionTask(with: request, resultHandler: resultHandler)
    }

    init(
        availabilityCheck: @escaping RecognizerAvailabilityCheck = { locale in
            guard let recognizer = SFSpeechRecognizer(locale: locale) else { return false }
            return recognizer.isAvailable && recognizer.supportsOnDeviceRecognition
        },
        audioEngineFactory: @escaping AudioEngineFactory = { AVAudioEngine() },
        taskStarter: @escaping RecognitionTaskStarter = AppleSpeechCaptureDriver.liveRecognitionTaskStarter
    ) {
        self.availabilityCheck = availabilityCheck
        self.audioEngineFactory = audioEngineFactory
        self.taskStarter = taskStarter
    }

    internal static func makeRecognitionResultHandler(
        _ onDetailedUpdate: @escaping VoiceTimedUpdateHandler
    ) -> @Sendable (SFSpeechRecognitionResult?, Error?) -> Void {
        { result, error in
            let segments = result?.bestTranscription.segments
            let startTime = segments?.first?.timestamp
            let endTime = segments?.last.map { $0.timestamp + $0.duration }
            let avgConf = ZDRVoiceDictationHelpers.averageSegmentConfidence(from: segments)
            onDetailedUpdate(
                result?.bestTranscription.formattedString,
                result?.isFinal ?? false,
                startTime,
                endTime,
                avgConf,
                error
            )
        }
    }

    func isOnDeviceAvailable(locale: Locale) -> Bool {
        availabilityCheck(locale)
    }

    func startHardwareCapture(
        locale: Locale,
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer, SFSpeechAudioBufferRecognitionRequest) -> Void,
        onUpdate: @escaping @Sendable (_ transcript: String?, _ isFinal: Bool, _ error: Error?) -> Void
    ) throws -> any VoiceActiveCaptureHandle {
        try startHardwareCapture(
            locale: locale,
            onAudioBuffer: { buf, req in if let req { onBuffer(buf, req) } },
            onDetailedUpdate: { text, final, _, _, _, err in onUpdate(text, final, err) }
        )
    }

    func startHardwareCapture(
        locale: Locale,
        onAudioBuffer: @escaping @Sendable (AVAudioPCMBuffer, SFSpeechAudioBufferRecognitionRequest?) -> Void,
        onDetailedUpdate: @escaping VoiceTimedUpdateHandler
    ) throws -> any VoiceActiveCaptureHandle {
        guard availabilityCheck(locale) else {
            throw ZDRVoiceDictationError.onDeviceRecognitionUnavailable
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        ZDRVoiceDictationHelpers.configureOnDeviceRequest(request)
        guard request.requiresOnDeviceRecognition else {
            throw ZDRVoiceDictationError.onDeviceRecognitionUnavailable
        }

        let engine = audioEngineFactory()
        guard engine.inputSampleRate > 0, engine.inputChannelCount > 0 else {
            throw ZDRVoiceDictationError.audioSessionFailed
        }

        let stopAudioAction: @Sendable () -> Void = {
            engine.removeInputTap()
            engine.stop()
        }
        let handle = AppleSpeechActiveCaptureHandle(
            engine: nil,
            request: request,
            task: nil,
            hasTap: false,
            stopAudioAction: stopAudioAction
        )

        engine.installInputTap(bufferSize: 1024) { [weak handle] buffer in
            onAudioBuffer(buffer, handle?.currentRequest())
        }

        let task = try taskStarter(
            locale,
            request,
            Self.makeRecognitionResultHandler(onDetailedUpdate)
        )
        let box = CancelableSpeechTaskBox(task)
        handle.attachCancelTaskAction { box.cancel() }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            handle.stopAudioAndEndInput()
            handle.cancelRecognitionTask()
            throw ZDRVoiceDictationError.audioSessionFailed
        }

        return handle
    }
}

extension AVAudioEngine: AppleSpeechCaptureDriver.AudioEngineAdapter {
    var inputSampleRate: Double { inputNode.outputFormat(forBus: 0).sampleRate }
    var inputChannelCount: UInt32 { inputNode.outputFormat(forBus: 0).channelCount }

    func installInputTap(
        bufferSize: AVAudioFrameCount,
        handler: @escaping @Sendable (AVAudioPCMBuffer) -> Void
    ) {
        let format = inputNode.outputFormat(forBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: bufferSize, format: format) { buffer, _ in
            handler(buffer)
        }
    }

    func removeInputTap() {
        inputNode.removeTap(onBus: 0)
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
    private let candidateProber: any VoiceLanguageCandidateProbing
    private let perCandidateProbeTimeoutNanoseconds: UInt64
    private let totalProbeBudgetNanoseconds: UInt64
    private let autoRestartOnFinal: Bool
    private let notificationCenter: NotificationCenter
    private let speechAuthorizer: @Sendable () async -> Bool
    private let microphoneAuthorizer: @Sendable () async -> Bool
    private let utteranceBuffer = ZDRVoiceUtteranceAudioBuffer()
    private static let monotonicOrigin = ContinuousClock.now

    internal static func monotonicSeconds() -> TimeInterval {
        let elapsed = monotonicOrigin.duration(to: ContinuousClock.now)
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    private var activeHandle: (any VoiceActiveCaptureHandle)?
    private var activeLocale: Locale?
    private var activeCallbacks: VoiceDictationCallbacks?
    private var automaticCandidates: [Locale] = []
    private var hasProbedCurrentUtterance = false
    private var isProbingLanguage = false
    private var latestUtteranceConfidence: Double?
    private var activeProbeTask: Task<Void, Never>?
    private var probeCompletionWaiters: [CheckedContinuation<Void, Never>] = []
    private var isAudioSessionActive = false
    private var isUserStopping = false
    private var captureGeneration: UInt64 = 0
    private var requestGeneration: UInt64 = 0
    private var handleGeneration: UInt64 = 0
    private var lastLevelEmitTime: TimeInterval?
    private var accumulator = ZDRVoiceTranscriptAccumulator()
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?

    init(
        audioSessionController: any VoiceAudioSessionControlling = SystemVoiceAudioSessionController(),
        captureDriver: any VoiceSpeechCaptureDriver = AppleSpeechCaptureDriver(),
        autoRestartOnFinal: Bool = false,
        notificationCenter: NotificationCenter = .default,
        candidateProber: any VoiceLanguageCandidateProbing = AppleSpeechLanguageCandidateProber(),
        perCandidateProbeTimeoutNanoseconds: UInt64 = 650_000_000,
        totalProbeBudgetNanoseconds: UInt64 = 2_600_000_000,
        speechAuthorizer: (@Sendable () async -> Bool)? = nil,
        microphoneAuthorizer: (@Sendable () async -> Bool)? = nil
    ) {
        self.audioSessionController = audioSessionController
        self.captureDriver = captureDriver
        self.autoRestartOnFinal = autoRestartOnFinal
        self.notificationCenter = notificationCenter
        self.candidateProber = candidateProber
        self.perCandidateProbeTimeoutNanoseconds = max(1_000_000, perCandidateProbeTimeoutNanoseconds)
        self.totalProbeBudgetNanoseconds = max(1_000_000, totalProbeBudgetNanoseconds)
        self.speechAuthorizer = speechAuthorizer ?? {
            await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        }
        self.microphoneAuthorizer = microphoneAuthorizer ?? {
            await AVAudioApplication.requestRecordPermission()
        }
    }

    deinit {
        removeInterruptionObserver()
        let (probeTask, waiters) = lock.withLock {
            () -> (Task<Void, Never>?, [CheckedContinuation<Void, Never>]) in
            let t = activeProbeTask
            activeProbeTask = nil
            isProbingLanguage = false
            let w = probeCompletionWaiters
            probeCompletionWaiters.removeAll()
            return (t, w)
        }
        probeTask?.cancel()
        for waiter in waiters {
            waiter.resume()
        }
        utteranceBuffer.zeroizeAndClear()
    }

    func isOnDeviceAvailable(locale: Locale) -> Bool {
        captureDriver.isOnDeviceAvailable(locale: locale)
    }

    func requestSpeechAuthorization() async -> Bool {
        await speechAuthorizer()
    }

    func requestMicrophoneAuthorization() async -> Bool {
        await microphoneAuthorizer()
    }

    func startCapture(locale: Locale, callbacks: VoiceDictationCallbacks) async throws {
        try await startCapture(
            locale: locale,
            automaticLanguageCandidates: [],
            callbacks: callbacks
        )
    }

    func startCapture(
        locale: Locale,
        automaticLanguageCandidates: [Locale],
        callbacks: VoiceDictationCallbacks
    ) async throws {
        guard isOnDeviceAvailable(locale: locale) else {
            throw ZDRVoiceDictationError.onDeviceRecognitionUnavailable
        }

        let (generation, reqGen, handleGen, previousProbeTask, staleWaiters) = lock.withLock {
            () -> (UInt64, UInt64, UInt64, Task<Void, Never>?, [CheckedContinuation<Void, Never>]) in
            captureGeneration &+= 1
            requestGeneration &+= 1
            handleGeneration &+= 1
            isUserStopping = false
            activeLocale = locale
            activeCallbacks = callbacks
            automaticCandidates = automaticLanguageCandidates
            hasProbedCurrentUtterance = false
            isProbingLanguage = false
            latestUtteranceConfidence = nil
            let prevProbe = activeProbeTask
            activeProbeTask = nil
            let waiters = probeCompletionWaiters
            probeCompletionWaiters.removeAll()
            accumulator = ZDRVoiceTranscriptAccumulator()
            return (captureGeneration, requestGeneration, handleGeneration, prevProbe, waiters)
        }
        previousProbeTask?.cancel()
        for waiter in staleWaiters {
            waiter.resume()
        }
        utteranceBuffer.zeroizeAndClear()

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
                        requestGeneration: reqGen,
                        handleGeneration: handleGen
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
            utteranceBuffer.zeroizeAndClear()
            throw error
        }

        callbacks.onStarted()
    }

    private func startDriverCapture(
        locale: Locale,
        callbacks: VoiceDictationCallbacks,
        generation: UInt64,
        requestGeneration reqGen: UInt64,
        handleGeneration handleGen: UInt64
    ) throws -> any VoiceActiveCaptureHandle {
        try captureDriver.startHardwareCapture(
            locale: locale,
            onAudioBuffer: { [weak self] buffer, request in
                self?.handleAudioBuffer(
                    buffer,
                    request: request,
                    callbacks: callbacks,
                    generation: generation,
                    requestGeneration: nil,
                    handleGeneration: handleGen
                )
            },
            onDetailedUpdate: { [weak self] transcript, isFinal, startTime, endTime, averageConfidence, error in
                self?.handleRecognitionUpdate(
                    transcript: transcript,
                    isFinal: isFinal,
                    segmentStartTime: startTime,
                    segmentEndTime: endTime,
                    averageConfidence: averageConfidence,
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
        utteranceBuffer.zeroizeAndClear()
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
        utteranceBuffer.zeroizeAndClear()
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
        request: SFSpeechAudioBufferRecognitionRequest?,
        callbacks: VoiceDictationCallbacks,
        now: TimeInterval = AppleSpeechVoiceDictationBackend.monotonicSeconds(),
        generation: UInt64? = nil,
        requestGeneration reqGen: UInt64? = nil,
        handleGeneration handleGen: UInt64? = nil
    ) {
        let state = lock.withLock {
            () -> (
                valid: Bool,
                shouldBuffer: Bool,
                shouldAppendRequest: Bool,
                shouldEmitLevel: Bool,
                canCheckEmptySpeechProbe: Bool,
                activeLocale: Locale?,
                sessionGen: UInt64
            ) in
            if let generation, captureGeneration != generation {
                return (false, false, false, false, false, nil, 0)
            }
            if let reqGen, requestGeneration != reqGen {
                return (false, false, false, false, false, nil, 0)
            }
            if let handleGen, handleGeneration != handleGen {
                return (false, false, false, false, false, nil, 0)
            }
            let emitLevel: Bool
            if let previous = lastLevelEmitTime, now - previous < 0.025 {
                emitLevel = false
            } else {
                lastLevelEmitTime = now
                emitLevel = true
            }
            let multiLang = automaticCandidates.count > 1
            let shouldBuffer = multiLang && (!hasProbedCurrentUtterance || isProbingLanguage)
            let emptyUtterance = accumulator.currentUtterance.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let canProbe = multiLang && !hasProbedCurrentUtterance && !isProbingLanguage && !isUserStopping && emptyUtterance
            return (true, shouldBuffer, !isProbingLanguage, emitLevel, canProbe, activeLocale, captureGeneration)
        }
        guard state.valid else { return }

        let level: Double?
        if state.shouldBuffer || state.shouldEmitLevel {
            level = ZDRVoiceDictationHelpers.normalizedAudioLevel(from: buffer)
        } else {
            level = nil
        }

        if state.shouldBuffer {
            utteranceBuffer.append(buffer, normalizedLevel: level)
        }
        if state.shouldAppendRequest {
            request?.append(buffer)
        }
        if state.shouldEmitLevel, let level {
            callbacks.onAudioLevel(level)
        }

        if state.canCheckEmptySpeechProbe,
           let locale = state.activeLocale,
           utteranceBuffer.speechActiveSeconds >= 1.2 {
            let snapshot = ZDRVoiceRecognitionSnapshot(
                locale: locale,
                transcript: "",
                averageSegmentConfidence: nil,
                speechActiveSeconds: utteranceBuffer.speechActiveSeconds
            )
            let decision = ZDRVoiceLanguageScorer.evaluateProbeTrigger(current: snapshot, isStopCheck: false)
            if decision.shouldProbe {
                triggerLanguageProbeIfEligible(
                    baselineSnapshot: snapshot,
                    decision: decision,
                    callbacks: callbacks,
                    generation: state.sessionGen
                )
            }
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
            averageConfidence: nil,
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
        averageConfidence: Double? = nil,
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
                        nextHandleGen: UInt64,
                        oldHandle: (any VoiceActiveCaptureHandle)?
                    ) in
                    let finalized = accumulator.applyFinal(
                        transcript,
                        segmentStartTime: segmentStartTime,
                        segmentEndTime: segmentEndTime
                    )
                    hasProbedCurrentUtterance = false
                    latestUtteranceConfidence = nil
                    let wantsContinue = continueListeningOnFinal ?? (autoRestartOnFinal && !isUserStopping)
                    if wantsContinue,
                       !isUserStopping,
                       let locale = activeLocale,
                       let existingHandle = activeHandle {
                        accumulator = ZDRVoiceTranscriptAccumulator()
                        requestGeneration &+= 1
                        handleGeneration &+= 1
                        activeHandle = nil
                        return (
                            finalized,
                            true,
                            locale,
                            captureGeneration,
                            requestGeneration,
                            handleGeneration,
                            existingHandle
                        )
                    }
                    accumulator = ZDRVoiceTranscriptAccumulator()
                    return (finalized, false, nil, captureGeneration, requestGeneration, handleGeneration, nil)
                }

                utteranceBuffer.zeroizeAndClear()

                if !outcome.finalText.isEmpty {
                    callbacks.onFinal(outcome.finalText)
                }

                if outcome.shouldRestart, let locale = outcome.locale {
                    restartRecognitionSegmentOffMain(
                        oldHandle: outcome.oldHandle,
                        locale: locale,
                        callbacks: callbacks,
                        generation: outcome.nextSessionGen,
                        requestGeneration: outcome.nextReqGen,
                        handleGeneration: outcome.nextHandleGen
                    )
                    return
                }

                tearDownCaptureDetached()
                callbacks.onFinished()
                return
            } else {
                let partialState = lock.withLock {
                    () -> (
                        updated: String,
                        probeContext: (locale: Locale, utterance: String, confidence: Double?, sessionGen: UInt64)?
                    ) in
                    guard !isProbingLanguage else {
                        return ("", nil)
                    }
                    let priorCommittedCount = accumulator.committedSegments.count
                    let updated = accumulator.applyPartial(
                        transcript,
                        segmentStartTime: segmentStartTime,
                        segmentEndTime: segmentEndTime
                    )
                    if accumulator.committedSegments.count > priorCommittedCount {
                        hasProbedCurrentUtterance = false
                        latestUtteranceConfidence = averageConfidence
                    } else if let averageConfidence {
                        latestUtteranceConfidence = averageConfidence
                    }
                    if automaticCandidates.count > 1,
                       !hasProbedCurrentUtterance,
                       !isUserStopping,
                       let locale = activeLocale {
                        return (
                            updated,
                            (locale, accumulator.currentUtterance, latestUtteranceConfidence, captureGeneration)
                        )
                    }
                    return (updated, nil)
                }
                if !partialState.updated.isEmpty {
                    callbacks.onPartial(partialState.updated)
                }
                if let ctx = partialState.probeContext, utteranceBuffer.bufferCount > 0 {
                    let snapshot = ZDRVoiceRecognitionSnapshot(
                        locale: ctx.locale,
                        transcript: ctx.utterance,
                        averageSegmentConfidence: ctx.confidence,
                        speechActiveSeconds: utteranceBuffer.speechActiveSeconds
                    )
                    let decision = ZDRVoiceLanguageScorer.evaluateProbeTrigger(current: snapshot, isStopCheck: false)
                    if decision.shouldProbe {
                        triggerLanguageProbeIfEligible(
                            baselineSnapshot: snapshot,
                            decision: decision,
                            callbacks: callbacks,
                            generation: ctx.sessionGen
                        )
                    } else if decision.reason == "confident_match", snapshot.wordCount >= 4 {
                        lock.withLock {
                            if captureGeneration == ctx.sessionGen && !isProbingLanguage {
                                hasProbedCurrentUtterance = true
                            }
                        }
                    }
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
            utteranceBuffer.zeroizeAndClear()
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

    // MARK: - Automatic All-Language Probing & Seamless Task Switch

    private func triggerLanguageProbeIfEligible(
        baselineSnapshot: ZDRVoiceRecognitionSnapshot,
        decision: ZDRVoiceProbeDecision,
        callbacks: VoiceDictationCallbacks,
        generation: UInt64
    ) {
        let probeSetup = lock.withLock {
            () -> (
                handle: (any VoiceActiveCaptureHandle)?,
                activeLocale: Locale,
                candidates: [Locale]
            )? in
            guard captureGeneration == generation,
                  !hasProbedCurrentUtterance,
                  !isProbingLanguage,
                  !isUserStopping,
                  automaticCandidates.count > 1,
                  let locale = activeLocale else {
                return nil
            }
            hasProbedCurrentUtterance = true
            isProbingLanguage = true
            requestGeneration &+= 1
            return (activeHandle, locale, automaticCandidates)
        }
        guard let probeSetup else { return }

        let probeTask = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.executeMidUtteranceProbe(
                baselineSnapshot: baselineSnapshot,
                decision: decision,
                activeLocale: probeSetup.activeLocale,
                candidates: probeSetup.candidates,
                handle: probeSetup.handle,
                callbacks: callbacks,
                generation: generation
            )
        }
        let shouldCancel = lock.withLock { () -> Bool in
            guard captureGeneration == generation, isProbingLanguage else { return true }
            activeProbeTask = probeTask
            return false
        }
        if shouldCancel {
            probeTask.cancel()
        }
    }

    private func orderedProbeCandidates(
        from candidates: [Locale],
        excluding activeLocale: Locale,
        hintedLanguageCode: String?
    ) -> [Locale] {
        let activeLang = ZDRVoiceLanguageScorer.normalizeLanguageCode(
            ZDRVoiceLanguageCatalog.languageCode(for: activeLocale)
        )
        let filtered = candidates.filter {
            ZDRVoiceLanguageScorer.normalizeLanguageCode(ZDRVoiceLanguageCatalog.languageCode(for: $0)) != activeLang
        }
        guard let rawHint = hintedLanguageCode, !rawHint.isEmpty else {
            return filtered
        }
        let hintLang = ZDRVoiceLanguageScorer.normalizeLanguageCode(rawHint)
        guard let hintIdx = filtered.firstIndex(where: {
            ZDRVoiceLanguageScorer.normalizeLanguageCode(ZDRVoiceLanguageCatalog.languageCode(for: $0)) == hintLang
        }) else {
            return filtered
        }
        var reordered = filtered
        let hinted = reordered.remove(at: hintIdx)
        reordered.insert(hinted, at: 0)
        return reordered
    }

    private func runSequentialCandidateProbe(
        baselineSnapshot: ZDRVoiceRecognitionSnapshot,
        decision: ZDRVoiceProbeDecision,
        activeLocale: Locale,
        candidates: [Locale],
        probeBufferList: SendablePCMBufferList,
        generation: UInt64
    ) async -> (winner: ZDRVoiceLanguageScore, switched: Bool) {
        let baselineScore = ZDRVoiceLanguageScorer.score(baselineSnapshot)
        let probeOrder = orderedProbeCandidates(
            from: candidates,
            excluding: activeLocale,
            hintedLanguageCode: decision.hintedLanguageCode
        )
        guard !probeOrder.isEmpty, !probeBufferList.buffers.isEmpty else {
            return (baselineScore, false)
        }

        var scoredCandidates: [ZDRVoiceLanguageScore] = []
        let deadline = ContinuousClock.now.advanced(
            by: .nanoseconds(Int64(totalProbeBudgetNanoseconds))
        )

        for candidateLocale in probeOrder {
            if Task.isCancelled || !isCurrentGeneration(generation) {
                break
            }
            let remaining = ContinuousClock.now.duration(to: deadline)
            let remainingSeconds = Double(remaining.components.seconds)
                + Double(remaining.components.attoseconds) / 1e18
            if remainingSeconds <= 0.02, !scoredCandidates.isEmpty {
                break
            }
            let clampedRemainingNanos = UInt64(max(20_000_000, remainingSeconds * 1_000_000_000))
            let timeoutNanos = min(perCandidateProbeTimeoutNanoseconds, clampedRemainingNanos)

            if let snapshot = await candidateProber.probe(
                locale: candidateLocale,
                buffers: probeBufferList.buffers,
                timeoutNanoseconds: timeoutNanos
            ) {
                if Task.isCancelled || !isCurrentGeneration(generation) {
                    break
                }
                let normalized = ZDRVoiceRecognitionSnapshot(
                    locale: snapshot.locale,
                    transcript: snapshot.transcript,
                    averageSegmentConfidence: snapshot.averageSegmentConfidence,
                    speechActiveSeconds: max(snapshot.speechActiveSeconds, baselineSnapshot.speechActiveSeconds)
                )
                let candidateScore = ZDRVoiceLanguageScorer.score(normalized)
                scoredCandidates.append(candidateScore)

                let beatsBaseline = baselineScore.transcript.isEmpty
                    || candidateScore.compositeScore >= baselineScore.compositeScore + ZDRVoiceLanguageScorer.minimumImprovementMargin
                if candidateScore.compositeScore >= ZDRVoiceLanguageScorer.earlyAcceptThreshold && beatsBaseline {
                    break
                }
            }
        }

        let winner = ZDRVoiceLanguageScorer.selectBestCandidate(
            baseline: baselineScore,
            candidates: scoredCandidates
        )
        let activeLang = ZDRVoiceLanguageScorer.normalizeLanguageCode(
            ZDRVoiceLanguageCatalog.languageCode(for: activeLocale)
        )
        let winnerLang = ZDRVoiceLanguageScorer.normalizeLanguageCode(
            ZDRVoiceLanguageCatalog.languageCode(for: winner.locale)
        )
        return (winner, winnerLang != activeLang)
    }

    private func executeMidUtteranceProbe(
        baselineSnapshot: ZDRVoiceRecognitionSnapshot,
        decision: ZDRVoiceProbeDecision,
        activeLocale: Locale,
        candidates: [Locale],
        handle: (any VoiceActiveCaptureHandle)?,
        callbacks: VoiceDictationCallbacks,
        generation: UInt64
    ) async {
        // 1. Pause live recognition task on audio queue while keeping AVAudioEngine tap running.
        if let handle {
            await runOnAudioQueue {
                handle.pauseRecognitionForProbe()
            }
        }

        guard isCurrentGeneration(generation), !Task.isCancelled else {
            finishProbingAndWakeWaiters(generation: generation)
            return
        }

        // 2. Probe candidate locales sequentially against a <= 5s deep-copied utterance snapshot.
        let probeBuffers = SendablePCMBufferList(utteranceBuffer.snapshot(maxDurationSeconds: 5.0))
        defer { probeBuffers.zeroizeAll() }

        let (winner, switched) = await runSequentialCandidateProbe(
            baselineSnapshot: baselineSnapshot,
            decision: decision,
            activeLocale: activeLocale,
            candidates: candidates,
            probeBufferList: probeBuffers,
            generation: generation
        )

        // 3. Apply winner atomically and check if user stopped while probe was running.
        let postProbe = lock.withLock {
            () -> (
                stillCurrent: Bool,
                stopping: Bool,
                targetLocale: Locale,
                revisedText: String?,
                finalTextIfStopping: String,
                nextReqGen: UInt64,
                nextHandleGen: UInt64,
                currentHandle: (any VoiceActiveCaptureHandle)?
            ) in
            guard captureGeneration == generation else {
                return (false, false, activeLocale, nil, "", requestGeneration, handleGeneration, nil)
            }
            var revised: String?
            if switched {
                self.activeLocale = winner.locale
                if !winner.transcript.isEmpty {
                    revised = accumulator.replaceCurrentUtterance(winner.transcript)
                }
            }
            let target = self.activeLocale ?? activeLocale
            if isUserStopping {
                let committed = accumulator.commitCurrentSegment()
                accumulator = ZDRVoiceTranscriptAccumulator()
                return (true, true, target, revised, committed, requestGeneration, handleGeneration, activeHandle)
            }
            requestGeneration &+= 1
            return (true, false, target, revised, "", requestGeneration, handleGeneration, activeHandle)
        }

        guard postProbe.stillCurrent else {
            finishProbingAndWakeWaiters(generation: generation)
            return
        }

        if switched {
            callbacks.onDetectedLocale(postProbe.targetLocale)
            if let revised = postProbe.revisedText, !revised.isEmpty {
                callbacks.onRevisedSegment(revised)
            }
        }

        if postProbe.stopping {
            utteranceBuffer.zeroizeAndClear()
            if !postProbe.finalTextIfStopping.isEmpty {
                callbacks.onFinal(postProbe.finalTextIfStopping)
            }
            callbacks.onFinished()
            finishProbingAndWakeWaiters(generation: generation)
            return
        }

        // 4. Resume live recognition seamlessly on targetLocale, replaying full utterance buffer.
        let replayList = SendablePCMBufferList(utteranceBuffer.snapshot())
        defer { replayList.zeroizeAll() }

        let resumeSucceeded: Bool
        do {
            resumeSucceeded = try await runOnAudioQueueReturning { [self] () throws -> Bool in
                guard self.isCurrentGeneration(generation) else { return true }
                guard let currentHandle = postProbe.currentHandle else { return false }
                let nextReqGen = postProbe.nextReqGen
                let inPlace = try currentHandle.resumeRecognitionAfterProbe(
                    locale: postProbe.targetLocale,
                    replayBuffers: replayList.buffers,
                    onUpdate: { [weak self] transcript, isFinal, startTime, endTime, averageConfidence, error in
                        self?.handleRecognitionUpdate(
                            transcript: transcript,
                            isFinal: isFinal,
                            segmentStartTime: startTime,
                            segmentEndTime: endTime,
                            averageConfidence: averageConfidence,
                            error: error,
                            callbacks: callbacks,
                            generation: generation,
                            requestGeneration: nextReqGen
                        )
                    }
                )
                if inPlace {
                    return true
                }
                // Fallback for mock drivers that don't support in-place task replacement: restart driver.
                currentHandle.stopAudioAndEndInput()
                currentHandle.cancelRecognitionTask()
                let nextHandleGen = self.lock.withLock { () -> UInt64 in
                    self.handleGeneration &+= 1
                    return self.handleGeneration
                }
                let newHandle = try self.startDriverCapture(
                    locale: postProbe.targetLocale,
                    callbacks: callbacks,
                    generation: generation,
                    requestGeneration: nextReqGen,
                    handleGeneration: nextHandleGen
                )
                let committed = self.lock.withLock { () -> Bool in
                    guard self.captureGeneration == generation,
                          self.requestGeneration == nextReqGen,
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
                return true
            }
        } catch {
            let mapped = ZDRVoiceDictationHelpers.mapRecognitionError(error)
            tearDownCaptureDetached()
            if mapped == .cancelled {
                callbacks.onFinished()
            } else {
                callbacks.onError(mapped)
            }
            finishProbingAndWakeWaiters(generation: generation)
            return
        }

        _ = resumeSucceeded
        finishProbingAndWakeWaiters(generation: generation)
    }

    private func finishProbingAndWakeWaiters(generation: UInt64) {
        let waiters = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            if captureGeneration == generation {
                isProbingLanguage = false
                activeProbeTask = nil
            }
            let current = probeCompletionWaiters
            probeCompletionWaiters.removeAll()
            return current
        }
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func waitForActiveProbeToFinish() async {
        let alreadyDone = lock.withLock { !isProbingLanguage }
        guard !alreadyDone else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeImmediately = lock.withLock { () -> Bool in
                guard isProbingLanguage else { return true }
                probeCompletionWaiters.append(continuation)
                return false
            }
            if resumeImmediately {
                continuation.resume()
            }
        }
    }

    private func restartRecognitionSegmentOffMain(
        oldHandle: (any VoiceActiveCaptureHandle)?,
        locale: Locale,
        callbacks: VoiceDictationCallbacks,
        generation: UInt64,
        requestGeneration reqGen: UInt64,
        handleGeneration handleGen: UInt64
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
                    requestGeneration: reqGen,
                    handleGeneration: handleGen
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
        let stopPlan = lock.withLock {
            () -> (
                awaitInFlightProbe: Bool,
                stopProbe: (
                    generation: UInt64,
                    locale: Locale,
                    candidates: [Locale],
                    callbacks: VoiceDictationCallbacks,
                    baselineSnapshot: ZDRVoiceRecognitionSnapshot,
                    decision: ZDRVoiceProbeDecision,
                    handle: (any VoiceActiveCaptureHandle)?
                )?
            ) in
            isUserStopping = true
            if isProbingLanguage {
                return (true, nil)
            }
            let speechSec = utteranceBuffer.speechActiveSeconds
            if automaticCandidates.count > 1,
               !hasProbedCurrentUtterance,
               speechSec >= 0.45,
               utteranceBuffer.bufferCount > 0,
               let locale = activeLocale,
               let callbacks = activeCallbacks {
                let snapshot = ZDRVoiceRecognitionSnapshot(
                    locale: locale,
                    transcript: accumulator.currentUtterance,
                    averageSegmentConfidence: latestUtteranceConfidence,
                    speechActiveSeconds: speechSec
                )
                let decision = ZDRVoiceLanguageScorer.evaluateProbeTrigger(current: snapshot, isStopCheck: true)
                if decision.shouldProbe {
                    hasProbedCurrentUtterance = true
                    isProbingLanguage = true
                    requestGeneration &+= 1
                    return (
                        false,
                        (captureGeneration, locale, automaticCandidates, callbacks, snapshot, decision, activeHandle)
                    )
                }
            }
            return (false, nil)
        }

        if stopPlan.awaitInFlightProbe {
            await waitForActiveProbeToFinish()
            utteranceBuffer.zeroizeAndClear()
            await stopAudioCapture(cancelTask: true)
            return
        }

        if let stopProbe = stopPlan.stopProbe {
            // Stop microphone and cancel old live recognition task before offline probing (zero code 209).
            await runOnAudioQueue {
                stopProbe.handle?.stopAudioAndEndInput()
                stopProbe.handle?.cancelRecognitionTask()
            }

            let probeBuffers = SendablePCMBufferList(utteranceBuffer.snapshot(maxDurationSeconds: 5.0))
            utteranceBuffer.zeroizeAndClear()
            defer { probeBuffers.zeroizeAll() }

            let (winner, switched) = await runSequentialCandidateProbe(
                baselineSnapshot: stopProbe.baselineSnapshot,
                decision: stopProbe.decision,
                activeLocale: stopProbe.locale,
                candidates: stopProbe.candidates,
                probeBufferList: probeBuffers,
                generation: stopProbe.generation
            )

            let finalOutcome = lock.withLock {
                () -> (stillCurrent: Bool, revised: String?, finalText: String, winnerLocale: Locale) in
                guard captureGeneration == stopProbe.generation else {
                    return (false, nil, "", stopProbe.locale)
                }
                var revised: String?
                if switched {
                    activeLocale = winner.locale
                    if !winner.transcript.isEmpty {
                        revised = accumulator.replaceCurrentUtterance(winner.transcript)
                    }
                }
                let committed = accumulator.commitCurrentSegment()
                accumulator = ZDRVoiceTranscriptAccumulator()
                return (true, revised, committed, winner.locale)
            }

            finishProbingAndWakeWaiters(generation: stopProbe.generation)
            await runOnAudioQueue { [self] in
                self.deactivateAudioSessionIfOwnedOffMain()
            }

            guard finalOutcome.stillCurrent else { return }
            if switched {
                stopProbe.callbacks.onDetectedLocale(finalOutcome.winnerLocale)
                if let revised = finalOutcome.revised, !revised.isEmpty {
                    stopProbe.callbacks.onRevisedSegment(revised)
                }
            }
            if !finalOutcome.finalText.isEmpty {
                stopProbe.callbacks.onFinal(finalOutcome.finalText)
            }
            stopProbe.callbacks.onFinished()
            return
        }

        utteranceBuffer.zeroizeAndClear()
        await stopAudioCapture(cancelTask: false)
    }

    func tearDownCapture() async {
        removeInterruptionObserver()
        utteranceBuffer.zeroizeAndClear()
        await stopAudioCapture(cancelTask: true)
    }

    func tearDownCaptureDetached() {
        removeInterruptionObserver()
        utteranceBuffer.zeroizeAndClear()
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
        let (snapshot, probeTask, waiters) = lock.withLock {
            () -> (CaptureCleanupSnapshot?, Task<Void, Never>?, [CheckedContinuation<Void, Never>]) in
            var cancelledProbe: Task<Void, Never>?
            var pendingWaiters: [CheckedContinuation<Void, Never>] = []
            if cancelTask {
                captureGeneration &+= 1
                requestGeneration &+= 1
                handleGeneration &+= 1
                isUserStopping = false
                activeLocale = nil
                activeCallbacks = nil
                automaticCandidates = []
                hasProbedCurrentUtterance = false
                isProbingLanguage = false
                latestUtteranceConfidence = nil
                cancelledProbe = activeProbeTask
                activeProbeTask = nil
                pendingWaiters = probeCompletionWaiters
                probeCompletionWaiters.removeAll()
                accumulator = ZDRVoiceTranscriptAccumulator()
            }
            let currentHandle = activeHandle
            let deactivate = isAudioSessionActive
            if cancelTask {
                activeHandle = nil
            }
            guard currentHandle != nil || deactivate else {
                return (nil, cancelledProbe, pendingWaiters)
            }
            return (
                CaptureCleanupSnapshot(
                    handle: currentHandle,
                    cancelTask: cancelTask,
                    shouldDeactivateSession: deactivate
                ),
                cancelledProbe,
                pendingWaiters
            )
        }
        probeTask?.cancel()
        for waiter in waiters {
            waiter.resume()
        }
        return snapshot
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

    private func runOnAudioQueue(
        _ work: @escaping @Sendable () -> Void
    ) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            audioSessionQueue.async {
                work()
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

    private func runOnAudioQueueReturning<T: Sendable>(
        _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            audioSessionQueue.async {
                do {
                    continuation.resume(returning: try work())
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
        self.init(
            backend: TinyASRVoiceDictationBackend(),
            stopFlushTimeoutNanoseconds: 2_000_000_000
        )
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
        let supportedLocales = Set(
            TinyASRVoiceLanguageCatalog.availableOnDeviceOptions().map(\.locale)
        )
        let effectiveLocale = ZDRVoiceLanguageCatalog.resolveEffectiveLocale(
            selection: .automatic,
            supportedLocales: supportedLocales.isEmpty ? nil : supportedLocales
        )
        return backend.isOnDeviceAvailable(locale: effectiveLocale)
    }

    public func startDictation(locale: Locale = .current) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        startDictation(locale: locale, automaticLanguageCandidates: [])
    }

    public func startDictation(
        locale: Locale,
        automaticLanguageCandidates: [Locale]
    ) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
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
                await self.runStartSequence(
                    token: token,
                    locale: locale,
                    automaticLanguageCandidates: automaticLanguageCandidates
                )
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
        locale: Locale,
        automaticLanguageCandidates: [Locale]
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
            onDetectedLocale: { [weak self] detected in
                self?.yieldIfActive(token: token, .detectedLocale(detected))
            },
            onRevisedSegment: { [weak self] revised in
                self?.yieldIfActive(token: token, .revisedSegment(revised))
            },
            onError: { [weak self] err in
                self?.finishStream(token: token, with: err, emitStopped: false)
            },
            onFinished: { [weak self] in
                self?.finishStream(token: token, with: nil, emitStopped: true)
            }
        )

        do {
            try await backend.startCapture(
                locale: locale,
                automaticLanguageCandidates: automaticLanguageCandidates,
                callbacks: callbacks
            )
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
