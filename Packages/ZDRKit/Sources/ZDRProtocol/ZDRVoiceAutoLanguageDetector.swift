import AVFoundation
import Foundation
import NaturalLanguage
import Speech
import ZDRCrypto

// MARK: - RAM-Only Zeroizing Utterance PCM Ring Buffer

/// Bounded RAM-only ring buffer retaining deep-copied PCM slices for the active utterance only.
/// Explicitly overwrites every sample buffer with zeros (`memset`) on eviction, clear, and `deinit`
/// so zero voice audio ever persists in RAM or touches disk.
public final class ZDRVoiceUtteranceAudioBuffer: @unchecked Sendable {
    private struct StoredSlice {
        let buffer: AVAudioPCMBuffer
        let durationSeconds: TimeInterval
        let isSpeechActive: Bool
    }

    private let lock = NSLock()
    public let maxDurationSeconds: TimeInterval
    public let speechActivityThreshold: Double

    private var slices: [StoredSlice?] = []
    private var headIndex: Int = 0
    private var _totalDurationSeconds: TimeInterval = 0.0
    private var _speechActiveSeconds: TimeInterval = 0.0

    public init(
        maxDurationSeconds: TimeInterval = 10.0,
        speechActivityThreshold: Double = 0.08
    ) {
        self.maxDurationSeconds = max(0.5, maxDurationSeconds)
        self.speechActivityThreshold = min(max(speechActivityThreshold, 0.0), 1.0)
    }

    deinit {
        zeroizeAndClear()
    }

    public var speechActiveSeconds: TimeInterval {
        lock.withLock { _speechActiveSeconds }
    }

    public var totalDurationSeconds: TimeInterval {
        lock.withLock { _totalDurationSeconds }
    }

    public var bufferCount: Int {
        lock.withLock { slices.count - headIndex }
    }

    /// Deep-copies `buffer` into an independent PCM buffer, updates duration & speech-activity
    /// counters, and zeroizes/evicts oldest slices whenever `totalDurationSeconds > maxDurationSeconds`.
    public func append(_ buffer: AVAudioPCMBuffer, normalizedLevel: Double? = nil) {
        guard buffer.frameLength > 0,
              buffer.format.sampleRate > 0,
              buffer.format.channelCount > 0,
              let copy = Self.deepCopy(buffer) else {
            return
        }

        let level = normalizedLevel ?? ZDRVoiceDictationHelpers.normalizedAudioLevel(from: copy)
        let duration = Double(copy.frameLength) / copy.format.sampleRate
        let isActive = level >= speechActivityThreshold

        let evictedBuffers: [AVAudioPCMBuffer] = lock.withLock {
            slices.append(
                StoredSlice(
                    buffer: copy,
                    durationSeconds: duration,
                    isSpeechActive: isActive
                )
            )
            _totalDurationSeconds += duration
            if isActive {
                _speechActiveSeconds += duration
            }

            var evicted: [AVAudioPCMBuffer] = []
            while _totalDurationSeconds > maxDurationSeconds, slices.count - headIndex > 1 {
                let oldest = slices[headIndex]!
                slices[headIndex] = nil
                headIndex += 1
                _totalDurationSeconds = max(0.0, _totalDurationSeconds - oldest.durationSeconds)
                if oldest.isSpeechActive {
                    _speechActiveSeconds = max(0.0, _speechActiveSeconds - oldest.durationSeconds)
                }
                evicted.append(oldest.buffer)
            }
            if headIndex >= 64 && headIndex * 2 >= slices.count {
                slices.removeFirst(headIndex)
                headIndex = 0
            }
            return evicted
        }

        for evicted in evictedBuffers {
            Self.zeroize(evicted)
        }
    }

    /// Returns chronologically ordered independent deep copies of the buffered utterance PCM slices,
    /// optionally capped to the most recent `maxDurationSeconds`.
    public func snapshot(maxDurationSeconds: TimeInterval? = nil) -> [AVAudioPCMBuffer] {
        if let maxDurationSeconds, maxDurationSeconds <= 0 {
            return []
        }

        let selected: [AVAudioPCMBuffer] = lock.withLock {
            guard slices.count > headIndex else { return [] }
            guard let cap = maxDurationSeconds else {
                var all: [AVAudioPCMBuffer] = []
                all.reserveCapacity(slices.count - headIndex)
                for idx in headIndex..<slices.count {
                    all.append(slices[idx]!.buffer)
                }
                return all
            }

            var chosen: [AVAudioPCMBuffer] = []
            var accumulated: TimeInterval = 0.0
            for idx in stride(from: slices.count - 1, through: headIndex, by: -1) {
                let slice = slices[idx]!
                if !chosen.isEmpty, accumulated + slice.durationSeconds > cap + 0.000_001 {
                    break
                }
                chosen.append(slice.buffer)
                accumulated += slice.durationSeconds
                if accumulated >= cap {
                    break
                }
            }
            return chosen.reversed()
        }

        return selected.compactMap { Self.deepCopy($0) }
    }

    /// Overwrites every sample channel in every stored PCM buffer with zeros via `memset`
    /// and clears all retained buffers and counters immediately.
    public func zeroizeAndClear() {
        let toWipe: [AVAudioPCMBuffer] = lock.withLock {
            var buffers: [AVAudioPCMBuffer] = []
            buffers.reserveCapacity(slices.count - headIndex)
            for idx in headIndex..<slices.count {
                buffers.append(slices[idx]!.buffer)
            }
            slices.removeAll(keepingCapacity: false)
            headIndex = 0
            _totalDurationSeconds = 0.0
            _speechActiveSeconds = 0.0
            return buffers
        }
        for buffer in toWipe {
            Self.zeroize(buffer)
        }
    }

    /// Exposes the internally retained buffers strictly for unit tests verifying in-place RAM zeroization.
    internal func retainedBuffersForTesting() -> [AVAudioPCMBuffer] {
        lock.withLock {
            var buffers: [AVAudioPCMBuffer] = []
            buffers.reserveCapacity(slices.count - headIndex)
            for idx in headIndex..<slices.count {
                buffers.append(slices[idx]!.buffer)
            }
            return buffers
        }
    }

    internal static func deepCopy(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard source.frameLength > 0,
              let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength) else {
            return nil
        }
        copy.frameLength = source.frameLength
        let frames = Int(source.frameLength)
        let channels = Int(source.format.channelCount)
        let isInterleaved = source.format.isInterleaved
        let bufferCount = isInterleaved ? 1 : channels
        let samplesPerBuffer = isInterleaved ? (frames * channels) : frames

        if let src = source.floatChannelData, let dst = copy.floatChannelData {
            let byteCount = samplesPerBuffer * MemoryLayout<Float>.stride
            for index in 0..<bufferCount {
                memcpy(dst[index], src[index], byteCount)
            }
            return copy
        }
        if let src = source.int16ChannelData, let dst = copy.int16ChannelData {
            let byteCount = samplesPerBuffer * MemoryLayout<Int16>.stride
            for index in 0..<bufferCount {
                memcpy(dst[index], src[index], byteCount)
            }
            return copy
        }
        if let src = source.int32ChannelData, let dst = copy.int32ChannelData {
            let byteCount = samplesPerBuffer * MemoryLayout<Int32>.stride
            for index in 0..<bufferCount {
                memcpy(dst[index], src[index], byteCount)
            }
            return copy
        }
        return nil
    }

    internal static func zeroize(_ buffer: AVAudioPCMBuffer) {
        let frames = Int(max(buffer.frameLength, buffer.frameCapacity))
        let channels = Int(buffer.format.channelCount)
        guard frames > 0, channels > 0 else { return }
        let isInterleaved = buffer.format.isInterleaved
        let bufferCount = isInterleaved ? 1 : channels
        let samplesPerBuffer = isInterleaved ? (frames * channels) : frames

        if let data = buffer.floatChannelData {
            let byteCount = samplesPerBuffer * MemoryLayout<Float>.stride
            for index in 0..<bufferCount {
                memset(data[index], 0, byteCount)
            }
        } else if let data = buffer.int16ChannelData {
            let byteCount = samplesPerBuffer * MemoryLayout<Int16>.stride
            for index in 0..<bufferCount {
                memset(data[index], 0, byteCount)
            }
        } else if let data = buffer.int32ChannelData {
            let byteCount = samplesPerBuffer * MemoryLayout<Int32>.stride
            for index in 0..<bufferCount {
                memset(data[index], 0, byteCount)
            }
        }
        buffer.frameLength = 0
    }
}

// MARK: - Recognition Snapshots, Probe Decisions & Multilingual Scorer

public struct ZDRVoiceRecognitionSnapshot: Sendable, Equatable {
    public let locale: Locale
    public let transcript: String
    public let averageSegmentConfidence: Double?
    public let speechActiveSeconds: TimeInterval

    public init(
        locale: Locale,
        transcript: String,
        averageSegmentConfidence: Double?,
        speechActiveSeconds: TimeInterval
    ) {
        self.locale = locale
        self.transcript = transcript
        self.averageSegmentConfidence = averageSegmentConfidence
        self.speechActiveSeconds = max(0.0, speechActiveSeconds)
    }

    public var wordCount: Int {
        ZDRVoiceLanguageScorer.effectiveWordCount(for: transcript)
    }
}

public struct ZDRVoiceProbeDecision: Sendable, Equatable {
    public let shouldProbe: Bool
    public let hintedLanguageCode: String?
    public let reason: String

    public init(shouldProbe: Bool, hintedLanguageCode: String?, reason: String) {
        self.shouldProbe = shouldProbe
        self.hintedLanguageCode = hintedLanguageCode
        self.reason = reason
    }
}

public struct ZDRVoiceLanguageScore: Sendable, Equatable {
    public let locale: Locale
    public let transcript: String
    public let compositeScore: Double
    public let nlLanguageProbability: Double
    public let acousticConfidence: Double?
    public let coverageScore: Double
    public let detectedDominantLanguage: String?

    public init(
        locale: Locale,
        transcript: String,
        compositeScore: Double,
        nlLanguageProbability: Double,
        acousticConfidence: Double?,
        coverageScore: Double,
        detectedDominantLanguage: String?
    ) {
        self.locale = locale
        self.transcript = transcript
        self.compositeScore = compositeScore
        self.nlLanguageProbability = nlLanguageProbability
        self.acousticConfidence = acousticConfidence
        self.coverageScore = coverageScore
        self.detectedDominantLanguage = detectedDominantLanguage
    }
}

public enum ZDRVoiceLanguageScorer: Sendable {
    public static let earlyAcceptThreshold: Double = 0.80
    public static let minimumImprovementMargin: Double = 0.10

    /// Normalizes ISO-639 / BCP-47 language codes so `NLLanguageRecognizer` and
    /// `ZDRVoiceLanguageCatalog.languageCode(for:)` align consistently
    /// (e.g., `zh-Hans`/`zh-Hant` -> `"zh"`, `no`/`nb`/`nn` -> `"nb"`, `iw` -> `"he"`, `in` -> `"id"`).
    public static func normalizeLanguageCode(_ raw: String) -> String {
        let canonical = ZDRVoiceLanguageCatalog.canonicalBCP47(raw).lowercased()
        guard !canonical.isEmpty else { return "" }
        let primary = canonical.split(separator: "-").first.map(String.init) ?? canonical
        switch primary {
        case "zh", "cmn", "wuu":
            return "zh"
        case "no", "nb", "nn":
            return "nb"
        case "iw":
            return "he"
        case "in":
            return "id"
        default:
            return primary
        }
    }

    /// Counts word units cleanly across both space-delimited scripts (Latin, Cyrillic, Arabic, etc.)
    /// and non-space-delimited scripts (CJK ideographs, Hiragana, Katakana, Thai).
    public static func effectiveWordCount(for text: String) -> Int {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }

        var units = 0
        var inSpaceDelimitedWord = false
        var nonSpaceScriptRun = 0

        func flushRuns() {
            if inSpaceDelimitedWord {
                units += 1
                inSpaceDelimitedWord = false
            }
            if nonSpaceScriptRun > 0 {
                units += max(1, (nonSpaceScriptRun + 1) / 2)
                nonSpaceScriptRun = 0
            }
        }

        for scalar in trimmed.unicodeScalars {
            if isNonSpaceDelimitedScriptScalar(scalar) {
                if inSpaceDelimitedWord {
                    units += 1
                    inSpaceDelimitedWord = false
                }
                nonSpaceScriptRun += 1
            } else if CharacterSet.alphanumerics.contains(scalar) {
                if nonSpaceScriptRun > 0 {
                    units += max(1, (nonSpaceScriptRun + 1) / 2)
                    nonSpaceScriptRun = 0
                }
                inSpaceDelimitedWord = true
            } else {
                flushRuns()
            }
        }
        flushRuns()
        return units
    }

    /// Runs Apple's on-device `NLLanguageRecognizer` and normalizes language probabilities to
    /// canonical lowercase ISO-639 codes matching `ZDRVoiceLanguageCatalog`.
    public static func detectLanguageHypotheses(for text: String) -> [String: Double] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [:] }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        let rawHypotheses = recognizer.languageHypotheses(withMaximum: 5)

        var normalized: [String: Double] = [:]
        for (language, probability) in rawHypotheses {
            guard language != .undetermined else { continue }
            let code = normalizeLanguageCode(language.rawValue)
            guard !code.isEmpty, code != "und" else { continue }
            normalized[code] = min(1.0, (normalized[code] ?? 0.0) + probability)
        }
        return normalized
    }

    /// Decides whether the current recognition snapshot warrants probing alternate installed
    /// on-device languages, keeping zero overhead when the active language is already confident.
    public static func evaluateProbeTrigger(
        current: ZDRVoiceRecognitionSnapshot,
        isStopCheck: Bool
    ) -> ZDRVoiceProbeDecision {
        let activeLang = normalizeLanguageCode(ZDRVoiceLanguageCatalog.languageCode(for: current.locale))
        let trimmed = current.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = current.wordCount

        // 1. Non-Latin script mismatch (immediate trigger with script-derived hint).
        if !trimmed.isEmpty,
           let scriptMismatchLang = detectNonLatinScriptMismatch(in: trimmed, activeLanguage: activeLang) {
            return ZDRVoiceProbeDecision(
                shouldProbe: true,
                hintedLanguageCode: scriptMismatchLang,
                reason: "script_mismatch"
            )
        }

        let hypotheses = trimmed.isEmpty ? [:] : detectLanguageHypotheses(for: trimmed)
        let dominant = hypotheses.max(by: { $0.value < $1.value })
        let activeProb = hypotheses[activeLang] ?? 0.0
        let dominantIfDifferent: String? = {
            guard let dominant, dominant.key != activeLang, dominant.value >= 0.25 else {
                return nil
            }
            return dominant.key
        }()

        // 2. Strong NaturalLanguage mismatch against the active locale.
        if let dominant, dominant.key != activeLang {
            let strongMultiWord = words >= 2 && dominant.value >= 0.55
            let strongSingleWord = words == 1 && trimmed.count >= 5 && dominant.value >= 0.72
            if strongMultiWord || strongSingleWord {
                return ZDRVoiceProbeDecision(
                    shouldProbe: true,
                    hintedLanguageCode: dominant.key,
                    reason: "nl_mismatch"
                )
            }
        }

        // 3. Active speech energy with zero recognized transcript.
        let emptySpeechThreshold: TimeInterval = isStopCheck ? 0.55 : 1.2
        if words == 0 && current.speechActiveSeconds >= emptySpeechThreshold {
            return ZDRVoiceProbeDecision(
                shouldProbe: true,
                hintedLanguageCode: nil,
                reason: "speech_without_text"
            )
        }

        // 4. Low acoustic confidence or weak native language fit once enough speech has accrued.
        let fitTimingThreshold: TimeInterval = isStopCheck ? 0.45 : 1.3
        if current.speechActiveSeconds >= fitTimingThreshold || words >= 3 {
            if let confidence = current.averageSegmentConfidence, confidence < 0.74 {
                return ZDRVoiceProbeDecision(
                    shouldProbe: true,
                    hintedLanguageCode: dominantIfDifferent,
                    reason: "low_acoustic_confidence"
                )
            }
            if words >= 2,
               activeProb < 0.45,
               (current.averageSegmentConfidence ?? 0.5) < 0.85 {
                return ZDRVoiceProbeDecision(
                    shouldProbe: true,
                    hintedLanguageCode: dominantIfDifferent,
                    reason: "low_nl_fit"
                )
            }
        }

        // 5. Confident match — skip probing completely.
        return ZDRVoiceProbeDecision(
            shouldProbe: false,
            hintedLanguageCode: nil,
            reason: "confident_match"
        )
    }

    /// Computes a composite `0.0 ... 1.0` fit score blending `NLLanguageRecognizer` fit (45%),
    /// acoustic segment confidence (35%), and transcript-to-speech coverage (20%) with script
    /// consistency boosts and strong mismatch penalties.
    public static func score(_ snapshot: ZDRVoiceRecognitionSnapshot) -> ZDRVoiceLanguageScore {
        let trimmed = snapshot.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ZDRVoiceLanguageScore(
                locale: snapshot.locale,
                transcript: "",
                compositeScore: 0.0,
                nlLanguageProbability: 0.0,
                acousticConfidence: snapshot.averageSegmentConfidence,
                coverageScore: 0.0,
                detectedDominantLanguage: nil
            )
        }

        let targetLang = normalizeLanguageCode(ZDRVoiceLanguageCatalog.languageCode(for: snapshot.locale))
        let hypotheses = detectLanguageHypotheses(for: trimmed)
        let dominant = hypotheses.max(by: { $0.value < $1.value })
        let rawNLProb = hypotheses[targetLang] ?? 0.0

        var effectiveNLProb = rawNLProb
        var mismatchPenalty = 0.0

        if detectNonLatinScriptMismatch(in: trimmed, activeLanguage: targetLang) != nil {
            effectiveNLProb = min(effectiveNLProb, 0.05)
            mismatchPenalty = 0.25
        } else if hasNativeScriptMatch(in: trimmed, language: targetLang) {
            effectiveNLProb = max(effectiveNLProb, 0.88)
        } else if let dominant,
                  dominant.key != targetLang,
                  dominant.value >= 0.75,
                  rawNLProb < 0.15 {
            mismatchPenalty = 0.25
        }

        let acousticComponent = min(max(snapshot.averageSegmentConfidence ?? 0.55, 0.0), 1.0)
        let expectedUnits = max(1.0, snapshot.speechActiveSeconds * 1.1)
        let coverageComponent = min(1.0, Double(snapshot.wordCount) / expectedUnits)

        let rawComposite = (0.45 * effectiveNLProb)
            + (0.35 * acousticComponent)
            + (0.20 * coverageComponent)
            - mismatchPenalty
        let composite = min(max(rawComposite, 0.0), 1.0)

        return ZDRVoiceLanguageScore(
            locale: snapshot.locale,
            transcript: trimmed,
            compositeScore: composite,
            nlLanguageProbability: effectiveNLProb,
            acousticConfidence: snapshot.averageSegmentConfidence,
            coverageScore: coverageComponent,
            detectedDominantLanguage: dominant?.key
        )
    }

    /// Selects the highest-scoring candidate only when it decisively beats `baseline` by at least
    /// `minimumImprovementMargin` (or recovers non-empty speech from an empty baseline), preventing
    /// thrashing on short international cognates.
    public static func selectBestCandidate(
        baseline: ZDRVoiceLanguageScore,
        candidates: [ZDRVoiceLanguageScore]
    ) -> ZDRVoiceLanguageScore {
        var best: ZDRVoiceLanguageScore?
        for candidate in candidates {
            let trimmed = candidate.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let currentBest = best {
                if candidate.compositeScore > currentBest.compositeScore {
                    best = candidate
                }
            } else {
                best = candidate
            }
        }

        guard let best else {
            return baseline
        }

        if baseline.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return best.compositeScore >= 0.35 ? best : baseline
        }

        if best.compositeScore >= baseline.compositeScore + minimumImprovementMargin {
            return best
        }
        return baseline
    }

    // MARK: - Unicode Script Analysis Helpers

    private static func isNonSpaceDelimitedScriptScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x3040...0x309F).contains(v) // Hiragana
            || (0x30A0...0x30FF).contains(v) // Katakana
            || (0x3400...0x4DBF).contains(v) // CJK Extension A
            || (0x4E00...0x9FFF).contains(v) // CJK Unified Ideographs
            || (0x0E00...0x0E7F).contains(v) // Thai
    }

    private struct ScriptProfile {
        var hiraganaKatakana = 0
        var cjkIdeographs = 0
        var hangul = 0
        var cyrillic = 0
        var ukrainianSpecific = 0
        var arabic = 0
        var hebrew = 0
        var greek = 0
        var devanagari = 0
        var thai = 0
    }

    private static func analyzeScripts(in text: String) -> ScriptProfile {
        var profile = ScriptProfile()
        for scalar in text.unicodeScalars {
            let v = scalar.value
            switch v {
            case 0x3040...0x309F, 0x30A0...0x30FF:
                profile.hiraganaKatakana += 1
            case 0x3400...0x4DBF, 0x4E00...0x9FFF:
                profile.cjkIdeographs += 1
            case 0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F:
                profile.hangul += 1
            case 0x0400...0x04FF:
                profile.cyrillic += 1
                if v == 0x0404 || v == 0x0454 || v == 0x0406 || v == 0x0456
                    || v == 0x0407 || v == 0x0457 || v == 0x0490 || v == 0x0491 {
                    profile.ukrainianSpecific += 1
                }
            case 0x0600...0x06FF, 0x0750...0x077F:
                profile.arabic += 1
            case 0x0590...0x05FF:
                profile.hebrew += 1
            case 0x0370...0x03FF:
                profile.greek += 1
            case 0x0900...0x097F:
                profile.devanagari += 1
            case 0x0E00...0x0E7F:
                profile.thai += 1
            default:
                break
            }
        }
        return profile
    }

    private static func detectNonLatinScriptMismatch(in text: String, activeLanguage: String) -> String? {
        let p = analyzeScripts(in: text)
        if p.hiraganaKatakana > 0 {
            return activeLanguage == "ja" ? nil : "ja"
        }
        if p.hangul > 0 {
            return activeLanguage == "ko" ? nil : "ko"
        }
        if p.cjkIdeographs > 0 {
            return (activeLanguage == "zh" || activeLanguage == "ja") ? nil : "zh"
        }
        if p.cyrillic > 0 {
            let cyrillicLangs: Set<String> = ["ru", "uk", "bg", "sr", "mk", "be", "kk"]
            if cyrillicLangs.contains(activeLanguage) { return nil }
            return p.ukrainianSpecific > 0 ? "uk" : "ru"
        }
        if p.arabic > 0 {
            let arabicLangs: Set<String> = ["ar", "fa", "ur"]
            return arabicLangs.contains(activeLanguage) ? nil : "ar"
        }
        if p.hebrew > 0 {
            return activeLanguage == "he" ? nil : "he"
        }
        if p.greek > 0 {
            return activeLanguage == "el" ? nil : "el"
        }
        if p.devanagari > 0 {
            let devanagariLangs: Set<String> = ["hi", "mr", "ne"]
            return devanagariLangs.contains(activeLanguage) ? nil : "hi"
        }
        if p.thai > 0 {
            return activeLanguage == "th" ? nil : "th"
        }
        return nil
    }

    private static func hasNativeScriptMatch(in text: String, language: String) -> Bool {
        let p = analyzeScripts(in: text)
        switch language {
        case "ja":
            return (p.hiraganaKatakana + p.cjkIdeographs) > 0
        case "zh":
            return p.cjkIdeographs > 0 && p.hiraganaKatakana == 0
        case "ko":
            return p.hangul > 0
        case "ru", "uk", "bg", "sr", "mk", "be", "kk":
            return p.cyrillic > 0
        case "ar", "fa", "ur":
            return p.arabic > 0
        case "he":
            return p.hebrew > 0
        case "el":
            return p.greek > 0
        case "hi", "mr", "ne":
            return p.devanagari > 0
        case "th":
            return p.thai > 0
        default:
            return false
        }
    }
}

// MARK: - All-Installed Language Candidate Prioritization

public extension ZDRVoiceLanguageCatalog {
    /// Global priority order spanning 32 major world languages for automatic all-language probing.
    static let globalPriorityLanguageCodes: [String] = [
        "en", "es", "zh", "hi", "ar", "pt", "fr", "de", "it", "ja",
        "ko", "ru", "tr", "nl", "pl", "uk", "sv", "da", "fi", "nb",
        "el", "he", "th", "vi", "id", "cs", "ro", "hu", "sk", "hr",
        "ca", "ms"
    ]

    /// Discovers ALL on-device supported locales, deduplicates strictly to one canonical primary
    /// locale per ISO-639 language family, and orders them:
    /// 1. `hintedLanguageCode`
    /// 2. `recentDetectedIdentifiers` (MRU)
    /// 3. `preferredLanguages` (iOS Settings order)
    /// 4. `globalPriorityLanguageCodes`
    /// 5. Remaining installed on-device languages alphabetically (zero truncation).
    static func automaticCandidateLocales(
        preferredLanguages: [String] = Locale.preferredLanguages,
        recentDetectedIdentifiers: [String] = [],
        hintedLanguageCode: String? = nil,
        supportedLocales: Set<Locale>? = nil,
        onDeviceCheck: ((Locale) -> Bool)? = nil
    ) -> [Locale] {
        let installed: Set<Locale>
        if supportedLocales == nil && onDeviceCheck == nil {
            installed = systemInstalledOnDeviceLocales()
        } else {
            let sourceLocales = supportedLocales ?? SFSpeechRecognizer.supportedLocales()
            let checker: (Locale) -> Bool = onDeviceCheck ?? { locale in
                SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition == true
            }
            installed = sourceLocales.filter { checker($0) }
        }
        guard !installed.isEmpty else { return [] }

        var groupedByLang: [String: [Locale]] = [:]
        for locale in installed {
            let lang = ZDRVoiceLanguageScorer.normalizeLanguageCode(languageCode(for: locale))
            guard !lang.isEmpty else { continue }
            groupedByLang[lang, default: []].append(locale)
        }

        let canonicalRecent = recentDetectedIdentifiers.map { canonicalBCP47($0).lowercased() }
        let canonicalPreferred = preferredLanguages.map { canonicalBCP47($0).lowercased() }

        var canonicalByLang: [String: Locale] = [:]
        for (lang, locales) in groupedByLang {
            let sortedGroup = locales.sorted {
                canonicalBCP47($0.identifier).lowercased() < canonicalBCP47($1.identifier).lowercased()
            }
            if let recentMatch = firstExactMatch(from: canonicalRecent, in: sortedGroup) {
                canonicalByLang[lang] = recentMatch
            } else if let preferredMatch = firstExactMatch(from: canonicalPreferred, in: sortedGroup) {
                canonicalByLang[lang] = preferredMatch
            } else if let regionalIDs = preferredRegionalDefaults[lang],
                      let regionalMatch = firstExactMatch(
                          from: regionalIDs.map { $0.lowercased() },
                          in: sortedGroup
                      ) {
                canonicalByLang[lang] = regionalMatch
            } else if let first = sortedGroup.first {
                canonicalByLang[lang] = first
            }
        }

        var ordered: [Locale] = []
        var seenLangs: Set<String> = []

        func appendLanguage(_ rawCode: String) {
            let normalized = ZDRVoiceLanguageScorer.normalizeLanguageCode(rawCode)
            guard !normalized.isEmpty,
                  !seenLangs.contains(normalized),
                  let locale = canonicalByLang[normalized] else {
                return
            }
            seenLangs.insert(normalized)
            ordered.append(locale)
        }

        if let hintedLanguageCode {
            appendLanguage(hintedLanguageCode)
        }
        for recentID in recentDetectedIdentifiers {
            appendLanguage(recentID)
        }
        for prefID in preferredLanguages {
            appendLanguage(prefID)
        }
        for globalCode in globalPriorityLanguageCodes {
            appendLanguage(globalCode)
        }
        for remainingLang in canonicalByLang.keys.sorted() {
            appendLanguage(remainingLang)
        }

        return ordered
    }

    private static func firstExactMatch(from orderedIdentifiers: [String], in locales: [Locale]) -> Locale? {
        for identifier in orderedIdentifiers where !identifier.isEmpty {
            if let match = locales.first(where: {
                canonicalBCP47($0.identifier).lowercased() == identifier
            }) {
                return match
            }
        }
        return nil
    }
}

// MARK: - Sequential Offline On-Device Candidate Prober

internal protocol VoiceLanguageCandidateProbing: Sendable {
    func probe(
        locale: Locale,
        buffers: [AVAudioPCMBuffer],
        timeoutNanoseconds: UInt64
    ) async -> ZDRVoiceRecognitionSnapshot?
}

/// Thread-safe single-resume tracker coordinating offline `SFSpeechRecognitionTask` results,
/// error fallback, cancellation, and timeout bounds cleanly.
internal final class VoiceProbeContinuationTracker: @unchecked Sendable {
    private let lock = NSLock()
    private let locale: Locale
    private let audioDurationSeconds: TimeInterval
    private var continuation: CheckedContinuation<ZDRVoiceRecognitionSnapshot?, Never>?
    private var latestTranscript: String = ""
    private var latestConfidence: Double?
    private var onCancelAction: (@Sendable () -> Void)?
    private var didFinish = false

    init(
        locale: Locale,
        audioDurationSeconds: TimeInterval,
        continuation: CheckedContinuation<ZDRVoiceRecognitionSnapshot?, Never>
    ) {
        self.locale = locale
        self.audioDurationSeconds = max(0.0, audioDurationSeconds)
        self.continuation = continuation
    }

    func attachCancelHandler(_ handler: @escaping @Sendable () -> Void) {
        let alreadyDone: Bool = lock.withLock {
            if didFinish { return true }
            onCancelAction = handler
            return false
        }
        if alreadyDone {
            handler()
        }
    }

    func recordUpdate(transcript: String?, averageConfidence: Double?, isFinal: Bool, hasError: Bool) {
        let shouldFinish = lock.withLock { () -> Bool in
            guard !didFinish else { return false }
            if let transcript {
                latestTranscript = transcript
            }
            if let averageConfidence {
                latestConfidence = averageConfidence
            }
            return isFinal || hasError
        }
        if shouldFinish {
            complete()
        }
    }

    func complete() {
        let (cont, cancelHandler, snapshot) = lock.withLock {
            () -> (
                CheckedContinuation<ZDRVoiceRecognitionSnapshot?, Never>?,
                (@Sendable () -> Void)?,
                ZDRVoiceRecognitionSnapshot?
            ) in
            guard !didFinish else { return (nil, nil, nil) }
            didFinish = true
            let c = continuation
            continuation = nil
            let cancel = onCancelAction
            onCancelAction = nil
            let trimmed = latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            let snap: ZDRVoiceRecognitionSnapshot? = trimmed.isEmpty
                ? nil
                : ZDRVoiceRecognitionSnapshot(
                    locale: locale,
                    transcript: trimmed,
                    averageSegmentConfidence: latestConfidence,
                    speechActiveSeconds: audioDurationSeconds
                )
            return (c, cancel, snap)
        }
        cancelHandler?()
        cont?.resume(returning: snapshot)
    }
}

internal protocol SpeechTaskCancelable: AnyObject {
    func cancel()
}

extension SFSpeechRecognitionTask: SpeechTaskCancelable {}

internal final class CancelableSpeechTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: (any SpeechTaskCancelable)?

    init(_ task: any SpeechTaskCancelable) {
        self.task = task
    }

    func cancel() {
        let active = lock.withLock { () -> (any SpeechTaskCancelable)? in
            let current = task
            task = nil
            return current
        }
        active?.cancel()
    }
}

/// Runs a single bounded on-device `SFSpeechRecognitionTask` over buffered PCM audio.
/// Strictly enforces `requiresOnDeviceRecognition = true` and cancels the task immediately on
/// completion, timeout, or cancellation so zero concurrent-task errors (code 209) occur.
internal struct AppleSpeechLanguageCandidateProber: VoiceLanguageCandidateProbing {
    internal typealias TaskStarter = @Sendable (
        _ locale: Locale,
        _ request: SFSpeechAudioBufferRecognitionRequest,
        _ onUpdate: @escaping @Sendable (
            _ transcript: String?,
            _ averageConfidence: Double?,
            _ isFinal: Bool,
            _ hasError: Bool
        ) -> Void
    ) -> (@Sendable () -> Void)?

    private let taskStarter: TaskStarter

    init(taskStarter: @escaping TaskStarter = AppleSpeechLanguageCandidateProber.liveTaskStarter) {
        self.taskStarter = taskStarter
    }

    internal typealias RecognizerTaskStarter = @Sendable (
        _ locale: Locale,
        _ request: SFSpeechAudioBufferRecognitionRequest,
        _ resultHandler: @escaping @Sendable (SFSpeechRecognitionResult?, Error?) -> Void
    ) -> (any SpeechTaskCancelable)?

    internal static func makeProbeResultHandler(
        _ onUpdate: @escaping @Sendable (
            _ transcript: String?,
            _ averageConfidence: Double?,
            _ isFinal: Bool,
            _ hasError: Bool
        ) -> Void
    ) -> @Sendable (SFSpeechRecognitionResult?, Error?) -> Void {
        { result, error in
            let avgConf = ZDRVoiceDictationHelpers.averageSegmentConfidence(
                from: result?.bestTranscription.segments
            )
            onUpdate(
                result?.bestTranscription.formattedString,
                avgConf,
                result?.isFinal ?? false,
                error != nil
            )
        }
    }

    internal static func makeLiveTaskStarter(
        recognizerTaskStarter: @escaping RecognizerTaskStarter = { locale, request, handler in
            guard let recognizer = SFSpeechRecognizer(locale: locale),
                  recognizer.isAvailable,
                  recognizer.supportsOnDeviceRecognition else {
                return nil
            }
            return recognizer.recognitionTask(with: request, resultHandler: handler)
        }
    ) -> TaskStarter {
        { locale, request, onUpdate in
            guard let task = recognizerTaskStarter(
                locale,
                request,
                makeProbeResultHandler(onUpdate)
            ) else {
                return nil
            }
            let box = CancelableSpeechTaskBox(task)
            return { box.cancel() }
        }
    }

    internal static let liveTaskStarter: TaskStarter = makeLiveTaskStarter()

    func probe(
        locale: Locale,
        buffers: [AVAudioPCMBuffer],
        timeoutNanoseconds: UInt64 = 650_000_000
    ) async -> ZDRVoiceRecognitionSnapshot? {
        guard !buffers.isEmpty else { return nil }

        let request = SFSpeechAudioBufferRecognitionRequest()
        ZDRVoiceDictationHelpers.configureOnDeviceRequest(request)
        guard request.requiresOnDeviceRecognition else { return nil }

        var totalDuration: TimeInterval = 0.0
        for buffer in buffers {
            request.append(buffer)
            if buffer.format.sampleRate > 0 {
                totalDuration += Double(buffer.frameLength) / buffer.format.sampleRate
            }
        }
        request.endAudio()

        let trackerBox = LockedOptionalBox<VoiceProbeContinuationTracker>()
        let starter = taskStarter
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let tracker = VoiceProbeContinuationTracker(
                    locale: locale,
                    audioDurationSeconds: totalDuration,
                    continuation: continuation
                )
                trackerBox.set(tracker)

                if Task.isCancelled {
                    tracker.complete()
                    return
                }

                guard let cancelTask = starter(locale, request, { transcript, avgConf, isFinal, hasError in
                    tracker.recordUpdate(
                        transcript: transcript,
                        averageConfidence: avgConf,
                        isFinal: isFinal,
                        hasError: hasError
                    )
                }) else {
                    tracker.complete()
                    return
                }

                let timeoutTask = Task.detached(priority: .utility) {
                    try? await Task.sleep(nanoseconds: max(1_000_000, timeoutNanoseconds))
                    tracker.complete()
                }

                tracker.attachCancelHandler {
                    timeoutTask.cancel()
                    cancelTask()
                }
            }
        } onCancel: {
            trackerBox.get()?.complete()
        }
    }
}

private final class LockedOptionalBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value?

    func set(_ value: Value?) {
        lock.withLock { storage = value }
    }

    func get() -> Value? {
        lock.withLock { storage }
    }
}
