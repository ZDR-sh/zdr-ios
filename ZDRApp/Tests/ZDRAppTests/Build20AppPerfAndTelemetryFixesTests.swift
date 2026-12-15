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

private struct B20PerfMockHostedTransport: HostedAgentTransport {
    func fetchHome() async throws -> HostedAgentHome {
        HostedAgentHome(
            agent: nil,
            product: HostedAgentProduct(feeEUR: "0.00", period: "month", model: "deepseek-v4"),
            kinds: [],
            defaultKind: "hermes"
        )
    }
    func createAgent(name: String, purpose: String) async throws -> HostedAgentHome { try await fetchHome() }
    func bindConversation(agentID: String) async throws -> HostedAgentConversation {
        HostedAgentConversation(conversationID: "c-1")
    }
    func fetchRuns(agentID: String) async throws -> HostedAgentRunList { HostedAgentRunList(runs: []) }
    func fetchTransitions(agentID: String) async throws -> [HostedAgentTransition] { [] }
    func fetchMessages(conversationID: String, after sequence: Int?) async throws -> HostedAgentMessagePage {
        HostedAgentMessagePage(messages: [], hasMore: false)
    }
    func decideApproval(agentID: String, approvalID: String, decision: HostedAgentApprovalDecision) async throws -> HostedAgentApproval {
        throw HostedAgentError(kind: .notFound)
    }
    func setPaused(agentID: String, paused: Bool) async throws -> HostedAgentState { .ready }
    func rebuild(agentID: String, note: String) async throws -> HostedAgentHome { try await fetchHome() }
    func deleteAgent(agentID: String) async throws {}
    func turn(agentID: String, conversationID: String, model: String, turnID: String, text: String) async -> HostedAgentTurnStream {
        HostedAgentTurnStream(
            events: AsyncThrowingStream { continuation in
                continuation.yield(.reasoning("Inspecting workspace files."))
                continuation.yield(.tool(HostedAgentToolEvent(kind: .toolCall, rawType: "tool_call", tool: "read_file")))
                continuation.yield(.text("Streaming **markdown** reply."))
                Task {
                    try? await Task.sleep(for: .milliseconds(250))
                    continuation.finish()
                }
            },
            cancellation: {}
        )
    }
}

@Suite("Build 20 App Performance, HTML Streaming Tokenizer, PNG Fast Copy & Telemetry Fixes")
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

    @Test func hostedAgentManualAPIKeySignedOutGuidanceAndIsolatedLeaves() async throws {
        let store = HostedAgentStore(transport: B20PerfMockHostedTransport())
        store.applyQAPreviewState(agent: nil, connection: .signedOut)

        #if canImport(UIKit)
        let windowScene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        func mount<V: View>(_ view: V) async {
            let window = UIWindow(windowScene: windowScene)
            let host = UIHostingController(rootView: view)
            window.rootViewController = host
            window.isHidden = false
            host.view.frame = window.bounds
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(30))
            window.isHidden = true
            window.rootViewController = nil
        }

        // 1. Signed in with manual API key -> shows Device Login guidance
        await mount(
            HostedAgentSheetView(
                store: store,
                onRequestSignIn: {},
                isSignedInWithAccountKey: true
            )
        )

        // 2. Active agent streaming with live reasoning, tool event & live draft -> exercises HostedAgentLiveStreamLeaf
        let activeAgent = HostedAgent(
            id: "ag-b20",
            name: "Atlas",
            state: .ready,
            kind: "hermes",
            conversationID: "c-b20",
            health: .healthy
        )
        store.applyQAPreviewState(
            agent: activeAgent,
            conversationID: "c-b20",
            connection: .ready
        )
        store.draft = "Check status"
        let sendTask = Task { await store.send() }
        for _ in 0..<40 {
            if store.isStreaming && !store.liveDraft.isEmpty { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        await mount(HostedAgentView(store: store, onRequestSignIn: {}, isSignedInWithAccountKey: true))
        await sendTask.value
        #endif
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
