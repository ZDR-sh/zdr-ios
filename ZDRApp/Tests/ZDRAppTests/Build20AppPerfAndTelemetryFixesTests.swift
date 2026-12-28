import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol
@testable import ZDRApp

@Suite("Build 20 App Performance, HTML Streaming Tokenizer & PNG Fast Copy")
@MainActor
struct Build20AppPerfAndTelemetryFixesTests {

    @Test func streamingHTMLTokenizerEntityDecodingAndEarlyTruncation() throws {
        // 1. Rich HTML with comments, script/style/head, block tags, list items, named/decimal/hex entities, and invalid entities
        let html = """
        <!DOCTYPE html>
        <head><title>Ignored Head</title></head>
        <!-- hidden comment -->
        <style>body { color: red; }</style>
        <script>alert('x');</script>
        <noscript>no js</noscript>
        <p>Hello&nbsp;&amp;&nbsp;&lt;world&gt; &quot;quoted&quot; &apos;ok&apos; &#39;s&#39; &#x1F600; &#65; &#x42; &unknown; &bad entity; &#; &#x; &#0; &amp</p>
        <ul><li>First item</li><li>Second item</li></ul>
        <div>Line one<br/>Line two\r\nLine three\t  spaced</div>
        <script/>
        """
        let plain = ZDRDeviceAttachmentExtractor.stripHTMLToPlainText(html)
        #expect(!plain.contains("Ignored Head"))
        #expect(!plain.contains("hidden comment"))
        #expect(!plain.contains("color: red"))
        #expect(!plain.contains("alert"))
        #expect(plain.contains("Hello & <world> \"quoted\" 'ok' 's'"))
        #expect(plain.contains("A B"))
        #expect(plain.contains("- First item"))
        #expect(plain.contains("- Second item"))
        #expect(plain.contains("Line one\nLine two\nLine three spaced"))

        // 2. Unclosed comment, spaced closing tag, comment between words, numeric newline/tab/CR entities
        let unclosed = "<p>Before</p><!-- unclosed comment forever"
        #expect(ZDRDeviceAttachmentExtractor.stripHTMLToPlainText(unclosed) == "Before")
        let spaced = "Alpha<!-- mid -->Beta<script>var x=1;</script >Gamma&#10;Delta&#9;Eps&#13;Zeta"
        let spacedPlain = ZDRDeviceAttachmentExtractor.stripHTMLToPlainText(spaced)
        #expect(spacedPlain.contains("Alpha Beta Gamma"))
        #expect(spacedPlain.contains("Delta Eps"))
        let truncatedSkip = "<script>abc</sc"
        #expect(ZDRDeviceAttachmentExtractor.stripHTMLToPlainText(truncatedSkip).isEmpty)

        // 3. Empty HTML & list item at very start
        #expect(ZDRDeviceAttachmentExtractor.stripHTMLToPlainText("") == "")
        #expect(ZDRDeviceAttachmentExtractor.stripHTMLToPlainText("<li>Start</li>") == "- Start")

        // 4. Early output budget stops scanning large HTML cleanly in O(budget)
        let hugeHTML = String(repeating: "<p>Chunk &#39;alpha&#39; &amp; &#x2019;beta&#x2019; paragraph text.</p>\n", count: 4_000)
        let res = ZDRDeviceAttachmentExtractor.extractHTML(data: Data(hugeHTML.utf8), maxTextBytes: 512)
        if case let .text(content, wasTruncated, _, _) = res {
            #expect(wasTruncated)
            #expect(content.utf8.count <= 600)
            #expect(content.contains("Chunk 'alpha' &"))
        } else {
            Issue.record("Expected truncated text result for large HTML")
        }
    }

    @Test func pngDirectPasteboardCopyFastPathAndNonPNGFallback() {
        let validPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00])
        let nonPNG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        #expect(ImageLightboxView.isPNGData(validPNG))
        #expect(!ImageLightboxView.isPNGData(nonPNG))
        #expect(!ImageLightboxView.isPNGData(Data([0x89, 0x50])))

        // Direct PNG fast path copies without UIImage decode/re-encode
        #expect(ImageLightboxView.copyPNGToPasteboard(uiImage: nil, fallbackData: validPNG))
        // Non-PNG fallback still copies fallbackData when uiImage is nil
        #expect(ImageLightboxView.copyPNGToPasteboard(uiImage: nil, fallbackData: nonPNG))
        // Empty returns false
        #expect(!ImageLightboxView.copyPNGToPasteboard(uiImage: nil, fallbackData: Data()))
    }

    @Test func sessionControllerUnitHostAndWrappedBiometricCancelGuard() {
        #expect(ZDRAppSessionController.isUnitTestingHost(
            environment: ["XCTestConfigurationFilePath": "/tmp/test.xctestconfiguration"],
            arguments: []
        ))
        #expect(!ZDRAppSessionController.isUnitTestingHost(
            environment: ["XCTestConfigurationFilePath": "/tmp/test.xctestconfiguration"],
            arguments: ["--qa-scene", "canvas-empty"]
        ))
        #expect(!ZDRAppSessionController.isUnitTestingHost(environment: [:], arguments: []))

        struct CancelledErr: LocalizedError {
            var errorDescription: String? { "Authentication was cancelled." }
        }
        #expect(ZDRAppSessionController.isUserCancelledBiometricError(CancelledErr()))
    }
}
