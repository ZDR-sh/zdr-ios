import AVFoundation
import Foundation
import Testing
@testable import ZDRProtocol

@Suite("TinyASR embedded dictation")
struct TinyASRVoiceDictationTests {
    @Test("Catalog exposes all 38 packs and maps every automatic language")
    func catalogCoverage() {
        #expect(TinyASRModelCatalog.packs.count == 38)
        #expect(TinyASRModelCatalog.automaticLanguageCodes.count == 74)
        let packIDs = Set(TinyASRModelCatalog.packs.map(\.id))
        #expect(packIDs.count == 38)
        for code in TinyASRModelCatalog.automaticLanguageCodes {
            let pack = TinyASRModelCatalog.defaultPackForLanguage[code]
            #expect(pack != nil, "No pack for \(code)")
            if let pack {
                #expect(packIDs.contains(pack), "Missing pack \(pack) for \(code)")
            }
            #expect(TinyASRModelCatalog.localeIdentifiers[code] != nil, "No locale for \(code)")
        }
    }

    @Test("Unit-test fixture stages the English pack and all runtime assets")
    func bundledResourcesComplete() throws {
        let store = try testStore()
        #expect(store.hasRuntimeAssets)
        #expect(store.availablePackIDs == ["en-es-it-pt"])
        #expect(TinyASRVoiceLanguageCatalog.availableOnDeviceOptions(store: store).count == 4)
        #expect(TinyASRVoiceLanguageCatalog.availableOnDeviceOptions().count == 74)
    }

    @Test("Locale mapping covers automatic, regional and variant languages")
    func localeMapping() {
        #expect(TinyASRVoiceLanguageCatalog.tinylidCode(for: Locale(identifier: "en-US")) == "en")
        #expect(TinyASRVoiceLanguageCatalog.tinylidCode(for: Locale(identifier: "it_IT")) == "it")
        #expect(TinyASRVoiceLanguageCatalog.tinylidCode(for: Locale(identifier: "pt-BR")) == "pt")
        #expect(TinyASRVoiceLanguageCatalog.tinylidCode(for: Locale(identifier: "nb-NO")) == "no")
        #expect(TinyASRVoiceLanguageCatalog.tinylidCode(for: Locale(identifier: "ckb-IQ")) == "ku-Sorani")
        #expect(TinyASRVoiceLanguageCatalog.tinylidCode(for: Locale(identifier: "ku-TR")) == "ku-Kurmanji")
        #expect(TinyASRVoiceLanguageCatalog.tinylidCode(for: Locale(identifier: "zh-TW")) == "zh")
        #expect(TinyASRVoiceLanguageCatalog.tinylidCode(for: Locale(identifier: "ca-ES")) == nil)
    }

    @Test("Transcript formatter honours join flags and punctuation")
    func transcriptFormatting() {
        let words: [TinyASRWordDTO] = [
            .init(text: "Hello", join: false),
            .init(text: ",", join: true),
            .init(text: "world", join: false),
            .init(text: "!", join: true)
        ]
        #expect(TinyASRTranscriptFormatter.text(from: words) == "Hello, world!")
        let chinese: [TinyASRWordDTO] = [
            .init(text: "你", join: false),
            .init(text: "好", join: true),
            .init(text: "。", join: true)
        ]
        #expect(TinyASRTranscriptFormatter.text(from: chinese) == "你好。")
    }

    @Test("Fixture transcribes offline and language detection selects English")
    func streamTranscription() throws {
        let store = try testStore()
        let fixtureURL = try #require(
            Bundle.module.url(forResource: "en_dictation", withExtension: "f32", subdirectory: "audio"),
            "Missing en_dictation.f32 test fixture"
        )
        let data = try Data(contentsOf: fixtureURL)
        #expect(data.count % MemoryLayout<Float>.stride == 0)
        let samples: [Float] = data.withUnsafeBytes { raw in
            let floats = raw.bindMemory(to: Float.self)
            return Array(floats)
        }
        #expect(samples.count > 90_000)

        let detector = try TinyASRSpokenLanguageDetector(store: store)
        #expect(detector.detect(samples: samples) == "en")

        let packID = try #require(TinyASRModelCatalog.defaultPackForLanguage["en"])
        let recognizer = try TinyASRStreamingRecognizer(store: store, packID: packID, language: "en")
        var transcript = ""
        var offset = 0
        while offset < samples.count {
            let end = min(offset + 3_200, samples.count)
            if let update = try recognizer.push(Array(samples[offset..<end])) {
                transcript = update
            }
            offset = end
        }
        if let final = try recognizer.finish() {
            transcript = final
        }
        let lowered = transcript.lowercased()
        #expect(lowered.contains("hello"))
        #expect(lowered.contains("embedded"))
        #expect(lowered.contains("settings"))
        #expect(!transcript.isEmpty)
    }

    @Test("Streaming resampler converts 48k/44.1k/32k mono and stereo to 16k without drift")
    func audioResampling() throws {
        let cases: [(sampleRate: Double, channels: AVAudioChannelCount)] = [
            (48_000, 1),
            (48_000, 2),
            (44_100, 1),
            (44_100, 2),
            (32_000, 2)
        ]
        for item in cases {
            let format = try #require(
                AVAudioFormat(
                    commonFormat: .pcmFormatFloat32,
                    sampleRate: item.sampleRate,
                    channels: item.channels,
                    interleaved: false
                )
            )
            let resampler = TinyASRAudioResampler()
            let totalFrames = Int(item.sampleRate)
            var offset = 0
            var produced = 0
            var firstNonEmptyChunk = true
            while offset < totalFrames {
                let frames = min(1_024, totalFrames - offset)
                let buffer = try #require(
                    AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))
                )
                buffer.frameLength = AVAudioFrameCount(frames)
                let channels = try #require(buffer.floatChannelData)
                for channel in 0..<Int(item.channels) {
                    for frame in 0..<frames {
                        let absolute = offset + frame
                        channels[channel][frame] = Float(
                            sin(2.0 * Double.pi * 440.0 * Double(absolute) / item.sampleRate) * 0.25
                        )
                    }
                }
                offset += frames
                let chunk = try resampler.convert(buffer)
                if !chunk.isEmpty {
                    firstNonEmptyChunk = false
                    #expect(chunk.contains { abs($0) > 0.005 })
                }
                produced += chunk.count
            }
            let tail = try resampler.flush()
            produced += tail.count
            if !tail.isEmpty {
                #expect(tail.contains { abs($0) > 0.0001 })
            }
            // AVAudioConverter emits a fixed 11–16 frame filter tail at flush;
            // it must not grow per buffer (the old per-buffer reset produced
            // >160 frames of drift in one second).
            #expect(
                produced >= 16_000 && produced <= 16_020,
                "\(Int(item.sampleRate)) Hz / \(item.channels) ch produced \(produced) frames"
            )
            #expect(!firstNonEmptyChunk, "No audio was produced for \(item.sampleRate) Hz / \(item.channels) ch")
        }
    }

    @Test("Resampler reset cleanly starts a new capture at another format")
    func audioResamplerReset() throws {
        let resampler = TinyASRAudioResampler()
        let firstFormat = try #require(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)
        )
        let secondFormat = try #require(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 2, interleaved: false)
        )
        func buffer(_ format: AVAudioFormat, frames: Int) throws -> AVAudioPCMBuffer {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            buffer.frameLength = AVAudioFrameCount(frames)
            let channels = try #require(buffer.floatChannelData)
            for channel in 0..<Int(format.channelCount) {
                for frame in 0..<frames {
                    channels[channel][frame] = Float(sin(2.0 * Double.pi * 440.0 * Double(frame) / 48_000.0) * 0.2)
                }
            }
            return buffer
        }
        #expect(try resampler.convert(try buffer(firstFormat, frames: 1_024)).count == 341)
        resampler.reset()
        let second = try resampler.convert(try buffer(secondFormat, frames: 1_024))
        #expect(!second.isEmpty)
        _ = try resampler.flush()
        // After reset a fresh capture at the original format must work again.
        resampler.reset()
        #expect(try resampler.convert(try buffer(firstFormat, frames: 1_024)).count == 341)
    }

    @Test("Bulk PCM zeroization clears full and partial float ranges")
    func audioBulkZeroization() {
        var samples: [Float] = (0..<64).map { Float($0 + 1) }
        TinyASRAudioSampleHygiene.zeroize(&samples, range: 8..<24)
        #expect(samples[0..<8].allSatisfy { $0.bitPattern != 0 })
        #expect(samples[8..<24].allSatisfy { $0.bitPattern == 0 })
        #expect(samples[24..<64].allSatisfy { $0.bitPattern != 0 })

        TinyASRAudioSampleHygiene.zeroize(&samples, range: -8..<80)
        #expect(samples.allSatisfy { $0.bitPattern == 0 })

        samples = (0..<32).map { Float($0 + 1) }
        TinyASRAudioSampleHygiene.zeroize(&samples)
        #expect(samples.allSatisfy { $0.bitPattern == 0 })
        TinyASRAudioSampleHygiene.zeroize(&samples)
    }

    @Test("Automatic detection remains scheduled after the 30-second audio trim")
    func automaticDetectionContinuesAfterTrim() {
        var schedule = TinyASRDetectionSchedule()
        #expect(!schedule.shouldAttemptDetection(sampleCount: 31_999))
        #expect(schedule.shouldAttemptDetection(sampleCount: 32_000))
        schedule.recordAttempt(sampleCount: 32_000)
        #expect(!schedule.shouldAttemptDetection(sampleCount: 43_999))
        #expect(schedule.shouldAttemptDetection(sampleCount: 44_000))

        schedule.reset()
        var retainedSampleCount = 0
        var totalSamplesFed = 0
        var droppedSamples = 0
        var attemptsAfterTrim = 0
        let chunkSize = 341 // 48 kHz / 1024-frame buffer resampled to 16 kHz.
        while totalSamplesFed < 60 * 16_000 {
            totalSamplesFed += chunkSize
            retainedSampleCount += chunkSize
            let drop = schedule.trimIfNeeded(sampleCount: retainedSampleCount)
            if drop > 0 {
                retainedSampleCount -= drop
                droppedSamples += drop
            }
            if schedule.shouldAttemptDetection(sampleCount: retainedSampleCount) {
                schedule.recordAttempt(sampleCount: retainedSampleCount)
                if droppedSamples > 0 {
                    attemptsAfterTrim += 1
                }
            }
        }
        #expect(droppedSamples > 0)
        #expect(retainedSampleCount <= TinyASRDetectionSchedule.maximumRetainedSamples)
        #expect(attemptsAfterTrim > 0, "Detection stopped being scheduled once the ring hit its cap")
    }

    @Test("TinyASR backend needs no Apple Speech authorization")
    func noSpeechPermission() async throws {
        let store = try testStore()
        let backend = TinyASRVoiceDictationBackend(resourceRootURL: store.rootURL)
        #expect(await backend.requestSpeechAuthorization())
        #expect(backend.isOnDeviceAvailable(locale: Locale(identifier: "en-US")))
    }

    private func testStore() throws -> TinyASRResourceStore {
        let root = try #require(
            Bundle.module.url(forResource: "tinyasr", withExtension: nil)
                ?? Bundle.module.resourceURL?.appendingPathComponent("tinyasr"),
            "Missing tinyASR unit-test fixture resource directory"
        )
        return TinyASRResourceStore(rootURL: root)
    }
}
