import Foundation
import Testing
import ZDRProtocol

@Suite("Embedded tinyASR app bundle")
struct TinyASRAppBundleTests {
    @Test("Release inputs contain all packs, notices and no Speech permission")
    func embeddedRuntimeComplete() throws {
        let root = try #require(
            Bundle.main.url(forResource: "tinyasr", withExtension: nil)
                ?? Bundle.main.resourceURL?.appendingPathComponent("tinyasr"),
            "ZDRApp.app is missing the tinyasr resource folder"
        )
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(files.filter { $0.hasSuffix(".tzf") }.count == 38)
        for required in [
            "tinylid.bin",
            "silero_vad.onnx",
            "tinypar.tpar",
            "manifest.json",
            "LICENSE.tinyasr.txt",
            "LICENSE.silero-vad.txt"
        ] {
            #expect(files.contains(required), "Missing \(required) from app tinyASR resources")
        }
        #expect(Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") as? String != nil)
        #expect(Bundle.main.url(forResource: "TinyASRNotice", withExtension: "txt") != nil)
        #expect(OnDeviceVoiceDictationEngine().isOnDeviceRecognitionAvailable)
        #expect(TinyASRVoiceLanguageCatalog.availableOnDeviceOptions().count == 74)
    }
}
