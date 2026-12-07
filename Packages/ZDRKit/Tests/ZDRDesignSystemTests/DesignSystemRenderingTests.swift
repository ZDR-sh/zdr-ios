import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import ZDRDesignSystem

#if canImport(UIKit)

@MainActor
private final class WindowRenderHarness {
    private let window: UIWindow
    private let size: CGSize

    init(size: CGSize = CGSize(width: 393, height: 852)) {
        self.size = size
        let bounds = CGRect(origin: .zero, size: size)
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            let win = UIWindow(windowScene: scene)
            win.frame = bounds
            win.makeKeyAndVisible()
            self.window = win
        } else {
            // Package xctest runs without a UIWindowScene; construct via UIView.Type to avoid iOS 26 init(frame:) deprecation noise.
            let windowClass: UIView.Type = UIWindow.self
            guard let win = windowClass.init(frame: bounds) as? UIWindow else {
                fatalError("Unable to create UIWindow for SwiftUI host rendering")
            }
            win.makeKeyAndVisible()
            self.window = win
        }
    }

    func mount<V: View>(
        _ view: V,
        colorScheme: ColorScheme = .dark,
        contrast: ColorSchemeContrast = .standard,
        dynamicTypeSize: DynamicTypeSize = .large,
        spinSeconds: TimeInterval = 0.04
    ) -> UIHostingController<AnyView> {
        let wrapped = AnyView(
            view
                .environment(\.colorScheme, colorScheme)
                .environment(\.dynamicTypeSize, dynamicTypeSize)
                .environment(\.zdrHapticsEnabled, false)
        )
        let controller = UIHostingController(rootView: wrapped)
        controller.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        if contrast == .increased {
            controller.traitOverrides.accessibilityContrast = .high
        }
        window.rootViewController = controller
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(origin: .zero, size: size)
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: spinSeconds))
        return controller
    }

    func unmount() {
        window.rootViewController = nil
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
    }
}

@MainActor
private func makeTestPNGData() -> Data {
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24))
    let image = renderer.image { ctx in
        UIColor(red: 0.03, green: 0.03, blue: 0.04, alpha: 1.0).setFill()
        ctx.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
    }
    return image.pngData() ?? Data()
}

@Observable
@MainActor
private final class StreamingHostModel {
    var text: String
    var isStreaming: Bool

    init(text: String, isStreaming: Bool) {
        self.text = text
        self.isStreaming = isStreaming
    }
}

private struct StreamingHostView: View {
    let model: StreamingHostModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StreamingTextRevealView(text: model.text, isStreaming: model.isStreaming)
                .zdrMessageEntrance(isUserMessage: false, shouldAnimateEntrance: true)
            StreamingTextRevealView(
                attributedText: AttributedString(model.text),
                isStreaming: model.isStreaming
            )
            .zdrMessageEntrance(isUserMessage: true, shouldAnimateEntrance: true)
        }
        .padding()
    }
}

@Observable
@MainActor
private final class VoiceAndImageHostModel {
    var isListening: Bool = true
    var audioLevel: Double = 0.6
    var isGenerating: Bool = true
    var pngData: Data? = nil
    var resetTrigger: Int = 0
    var reasoningStreaming: Bool = true
    var reasoningText: String = "Initial reasoning step."
}

private struct DynamicComponentsHostView: View {
    let model: VoiceAndImageHostModel

    var body: some View {
        VStack(spacing: 12) {
            ZDRVoiceWaveformView(
                audioLevel: model.audioLevel,
                isListening: model.isListening,
                onStop: {}
            )
            ZDRReasoningDisclosure(
                durationSeconds: 3,
                reasoningText: model.reasoningText,
                isStreaming: model.reasoningStreaming,
                onCopy: { _ in }
            )
            ZDRGeneratedImageCard(
                prompt: "Quiet monochrome room",
                styleLabel: "Editorial",
                pngData: model.pngData,
                isGenerating: model.isGenerating,
                createdAt: Date().addingTimeInterval(-1),
                onTapImage: {},
                onSave: {},
                onRegenerate: {}
            )
            HoldToConfirmCapsule(
                title: "Hold to allow",
                holdDurationMs: 900,
                isDestructive: true,
                systemImage: "exclamationmark.shield",
                resetTrigger: model.resetTrigger,
                onComplete: {}
            )
        }
        .padding()
    }
}

@Suite("ZDRDesignSystem Live SwiftUI Rendering", .serialized)
@MainActor
struct DesignSystemRenderingTests {
    @Test func renderEditorialMarkdownKitchenSinkAcrossThemesAndAX2() {
        let harness = WindowRenderHarness()
        defer { harness.unmount() }

        let richMarkdown = """
        # Architecture Overview
        ### Streaming Details

        A paragraph with **strong**, *italic*, ***combined***, ~~removed~~, `inlineCode()`, $E = mc^2$, and [docs](https://zdr.sh).

        ---

        $$
        \\sum_{i=1}^{n} i = \\frac{n(n+1)}{2}
        $$

        - Top level item
          - Nested level one
            - Nested level two

        1. First step
          1. Sub step
        2. Second step

        - [x] Verified privacy
          - [ ] Optional follow up

        > Quiet editorial quote with $a^2 + b^2 = c^2$.

        | Layer | Cadence | Target |
        | :--- | :---: | ---: |
        | Stream | 120 Hz | iPhone |
        | Cache | O(1) | Local |

        ```swift
        let short = true
        ```

        ```rust
        #[derive(Debug)]
        pub fn run<'a>(input: &'a str) -> usize {
            let count = input.len();
            println!("{}", count);
            count
        }
        ```
        """

        let view = ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                EditorialMarkdownView(
                    markdown: richMarkdown,
                    isStreaming: false,
                    onCopyCode: { _ in },
                    onOpenSafeURL: { _ in }
                )
                EditorialMarkdownView(
                    markdown: "Streaming $x_1 + x_2$ live...",
                    isStreaming: true
                )
                CodeBlockWell(language: "swift", code: "let a = 1\n\nlet b = 2\nlet c = 3\nlet d = 4", isFullScreen: true)
                FullScreenCodeViewerSheet(language: "python", code: "def f():\n    return 1\n", initialWrapped: false)
                FullScreenCodeViewerSheet(language: "json", code: "{\"k\": 1}", initialWrapped: true)
                MathFormulaCard(tex: "\\int_0^1 x^2 dx = \\frac{1}{3}")
            }
            .padding()
        }

        for scheme in [ColorScheme.dark, ColorScheme.light] {
            let vc = harness.mount(view, colorScheme: scheme, contrast: .standard, dynamicTypeSize: .large)
            #expect(vc.view.bounds.width > 0)
        }

        let hcAX = harness.mount(
            view,
            colorScheme: .dark,
            contrast: .increased,
            dynamicTypeSize: .accessibility2
        )
        #expect(hcAX.view.bounds.height > 0)
    }

    @Test func renderStreamingTextRevealDynamicUpdatesAndCleanup() {
        let harness = WindowRenderHarness()
        defer { harness.unmount() }

        let model = StreamingHostModel(text: "Hello", isStreaming: true)
        let vc = harness.mount(StreamingHostView(model: model), spinSeconds: 0.05)
        #expect(vc.view.bounds.width > 0)

        // Rapid delta inside coalesce window
        model.text = "Hello world"
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))

        // Let first chunk settle, then append new phrase so BOTH settled and revealing runs draw
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.22))
        model.text = "Hello world from ZDR.sh!"
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))

        // Finish stream and allow cleanup timer to prune all active chunks
        model.isStreaming = false
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.24))

        // Mount settled idle text plus explicit renderer frontier, fast-path, and shimmer states
        let rendererShowcase = VStack(alignment: .leading, spacing: 8) {
            StreamingTextRevealView(text: "Already settled text.", isStreaming: false)
            Text("First line of settled glyphs followed by an active feather edge and trailing unrevealed glyphs across multiple words.")
                .textRenderer(
                    ZDRFluidRevealRenderer(
                        revealedGlyphCursor: 46.5,
                        settledGlyphCount: 28,
                        tailBoundary: 40,
                        tailHead: 44.0,
                        expectedGlyphCount: 130,
                        featherWidth: 9.0,
                        isFullyRevealed: false
                    )
                )
            Text("Fully revealed fast path text.")
                .textRenderer(
                    ZDRFluidRevealRenderer(
                        revealedGlyphCursor: 30.0,
                        settledGlyphCount: 30,
                        isFullyRevealed: true
                    )
                )
            HStack(spacing: 8) {
                ZDRThinkingPulseMark(size: 14, isActive: true)
                ZDRThinkingPulseMark(size: 14, isActive: false)
                ZDRThinkingShimmerText("Thinking", isActive: true)
                ZDRThinkingShimmerText("Thinking", isActive: false)
            }
            Text("Reduced motion shimmer")
                .textRenderer(ZDRThinkingShimmerRenderer(time: 0.4, reduceMotion: true))
            Text("Active shimmer wave")
                .textRenderer(ZDRThinkingShimmerRenderer(time: 0.4, reduceMotion: false))
            Text("Staged launch hidden")
                .zdrLaunchReveal(appeared: false, delay: 0.05, offsetY: 8, blurRadius: 3, scale: 0.97)
            Text("Staged launch settled")
                .zdrLaunchReveal(appeared: true, delay: 0.10, offsetY: 8, blurRadius: 3, scale: 0.97)
            Button("Starter card action") {}
                .buttonStyle(ZDRPressScaleButtonStyle())
        }
        .padding()

        let idleVC = harness.mount(rendererShowcase, spinSeconds: 0.06)
        #expect(idleVC.view.bounds.width > 0)

        // Multi-block streaming markdown exercises trailing-block-only streaming & Equatable settled block skip
        let mdModel = StreamingHostModel(
            text: "# Plan\n\nFirst settled paragraph.\n\n- Settled bullet\n- Streaming bullet",
            isStreaming: true
        )
        let mdHost = ScrollView {
            EditorialMarkdownView(markdown: mdModel.text, isStreaming: mdModel.isStreaming)
                .padding()
        }
        _ = harness.mount(mdHost, spinSeconds: 0.05)
        mdModel.text = "# Plan\n\nFirst settled paragraph.\n\n- Settled bullet\n- Streaming bullet with more words\n\n> Trailing quote"
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        mdModel.isStreaming = false
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
    }

    @Test func renderAllCoreComponentsAcrossTonesModesAndAX2() {
        let harness = WindowRenderHarness()
        defer { harness.unmount() }

        let samplePNG = makeTestPNGData()
        let longDiff = (1...14).map { idx in
            idx % 2 == 0 ? "+let line\(idx) = \(idx)" : "-let old\(idx) = \(idx)"
        }.joined(separator: "\n")
        let diffWithHeader = "@@ -1,4 +1,4 @@\n" + longDiff

        let showcase = ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                QuietThinkingRow(status: "Thinking", elapsedSeconds: 3)
                QuietThinkingRow(status: "Checking", elapsedSeconds: nil)

                HStack {
                    StatusPillBadge(systemImage: "checkmark", label: "Ready", tone: .positive)
                    StatusPillBadge(systemImage: "exclamationmark.triangle", label: "Warn", tone: .warning)
                    StatusPillBadge(systemImage: "xmark.octagon", label: "Error", tone: .danger)
                    StatusPillBadge(systemImage: "circle", label: "Idle", tone: .neutral)
                }

                ZDRSectionNotice(
                    systemImage: "exclamationmark.triangle",
                    message: "Action requires review.",
                    tone: .warning,
                    actionTitle: "Retry",
                    onAction: {},
                    secondaryActionTitle: "Dismiss",
                    onSecondaryAction: {}
                )
                ZDRSectionNotice(
                    systemImage: "xmark.circle",
                    message: "Connection lost.",
                    tone: .danger
                )

                UnifiedDiffWell(
                    filePath: "Sources/App.swift",
                    unifiedDiff: diffWithHeader,
                    maxHeight: 200,
                    embedded: false,
                    onCopy: { _ in },
                    onExpand: {}
                )
                UnifiedDiffWell(
                    filePath: "Inline.swift",
                    unifiedDiff: "+let ok = true",
                    maxHeight: nil,
                    embedded: true
                )

                CollapsibleToolRow(
                    systemImage: "terminal",
                    title: "Running checks",
                    status: .running
                )
                CollapsibleToolRow(
                    systemImage: "doc.text",
                    title: "Edit File.swift",
                    status: .diff(added: 4, removed: 2),
                    output: "Build succeeded",
                    diffFilePath: "File.swift",
                    unifiedDiff: diffWithHeader,
                    initiallyExpanded: true,
                    onCopy: { _ in },
                    onExpandDiff: {}
                )
                CollapsibleToolRow(
                    systemImage: "checkmark.circle",
                    title: "Test suite",
                    status: .completed(summary: "12 passed"),
                    output: "All green"
                )
                CollapsibleToolRow(
                    systemImage: "xmark.circle",
                    title: "Lint",
                    status: .failed(summary: nil)
                )

                VerificationCodeDisplay(code: "482910")
                VerificationCodeDisplay(code: "ABC")

                ZDRReasoningDisclosure(durationSeconds: 4, reasoningText: "Checking constraints step by step.", isStreaming: true)
                ZDRReasoningDisclosure(durationSeconds: nil, reasoningText: "One", isStreaming: false)
                ZDRReasoningDisclosure(durationSeconds: 7, reasoningText: "Finished planning the architecture.", isStreaming: false, initiallyExpanded: true, onCopy: { _ in })

                ZDRUserMessageBubble(
                    text: "Review the diff",
                    attachmentNames: ["Patch.diff", "Notes.md"],
                    photoDataList: [samplePNG],
                    onTapPhoto: { _ in }
                )

                HStack {
                    ZDRMonogramAvatar(text: "Alessandro", size: 48)
                    ZDRMonogramAvatar(text: "   ", size: 36)
                    ZDRMonogramAvatar(text: nil, size: 36)
                }

                HStack {
                    ZDRSettingIcon(systemImage: "lock", tone: .neutral, elevatedOnSurface: true)
                    ZDRSettingIcon(systemImage: "lock", tone: .neutral, elevatedOnSurface: false)
                    ZDRSettingIcon(systemImage: "checkmark", tone: .positive)
                    ZDRSettingIcon(systemImage: "exclamationmark", tone: .warning)
                    ZDRSettingIcon(systemImage: "trash", tone: .danger)
                }

                HStack {
                    ZDRMicroBadge("1M", systemImage: "sparkles", tone: .neutral)
                    ZDRMicroBadge("Private", tone: .positive)
                }

                ZDRGroupedSection("Privacy", footer: "Stored locally on this iPhone.") {
                    Text("Row")
                        .padding()
                }
                ZDRGroupedSection {
                    Text("Untitled")
                        .padding()
                }

                ZDRVoiceWaveformView(audioLevel: 0.5, isListening: true, onStop: {})
                ZDRVoiceWaveformView(audioLevel: 0.0, isListening: false, onStop: {})
            }
            .padding()
        }

        let darkVC = harness.mount(showcase, colorScheme: .dark, contrast: .standard, dynamicTypeSize: .large)
        #expect(darkVC.view.bounds.width > 0)

        let lightAX = harness.mount(
            showcase,
            colorScheme: .light,
            contrast: .increased,
            dynamicTypeSize: .accessibility2
        )
        #expect(lightAX.view.bounds.height > 0)
    }

    @Test func renderGlassChromeWordmarkHoldToConfirmAndImageStates() {
        let harness = WindowRenderHarness()
        defer { harness.unmount() }

        let samplePNG = makeTestPNGData()

        let holdingController = ZDRHoldToConfirmController()
        holdingController.isHolding = true
        holdingController.progress = 0.65
        holdingController.showEarlyReleaseHint = true

        let completedController = ZDRHoldToConfirmController()
        completedController.isCompleted = true
        completedController.progress = 1.0

        let chromeShowcase = ScrollView {
            VStack(spacing: 16) {
                ZDRWordmark(size: .large, forceDarkPalette: false)
                ZDRWordmark(size: .regular, forceDarkPalette: false)
                ZDRWordmark(size: .compact, forceDarkPalette: true)
                ZDRPrivacyVeil()
                    .frame(height: 120)

                Text("Floating Pill")
                    .padding()
                    .zdrGlassChrome(in: Capsule(), tint: ZDRColor.positiveTint, interactive: true, borderColor: ZDRColor.hairlineStrong)
                    .zdrGlassTransition(.identity, reduceMotion: false)
                    .zdrGlassTransition(.identity, reduceMotion: true)

                Button("Primary") {}
                    .zdrPrimaryGlassButton()
                Button("Secondary") {}
                    .zdrSecondaryGlassButton()

                HoldToConfirmCapsule(title: "Allow now", holdDurationMs: 0, isDestructive: false, onComplete: {})
                HoldToConfirmCapsule(title: "Disabled", holdDurationMs: 1400, isDestructive: true, isDisabled: true, onComplete: {})
                HoldToConfirmCapsule(title: "Holding", holdDurationMs: 900, isDestructive: true, controller: holdingController, onComplete: {})
                HoldToConfirmCapsule(title: "Done", holdDurationMs: 900, isDestructive: false, controller: completedController, onComplete: {})

                ZDRImageGeneratingCanvas(createdAt: Date().addingTimeInterval(-5), prompt: "Minimal studio", styleLabel: "Sketch")
                ZDRImageGeneratingCanvas(createdAt: Date(), prompt: "", styleLabel: nil)

                // Historical completed image (>4s ago)
                ZDRGeneratedImageCard(
                    prompt: "Obsidian monolith",
                    styleLabel: "Illustration",
                    pngData: samplePNG,
                    isGenerating: false,
                    createdAt: Date().addingTimeInterval(-30),
                    onTapImage: {},
                    onSave: {},
                    onRegenerate: {}
                )

                // Freshly finished image (<4s ago triggers iris reveal)
                ZDRGeneratedImageCard(
                    prompt: "",
                    styleLabel: "Animation",
                    pngData: samplePNG,
                    isGenerating: false,
                    createdAt: Date(),
                    onTapImage: nil,
                    onSave: nil,
                    onRegenerate: nil
                )

                // Error image card
                ZDRGeneratedImageCard(
                    prompt: "Failed prompt",
                    styleLabel: "Sketch",
                    pngData: nil,
                    isGenerating: false,
                    errorMessage: "Could not create picture on this device.",
                    onRegenerate: {}
                )

                // Invalid PNG data with no error message
                ZDRGeneratedImageCard(
                    prompt: "Corrupt",
                    styleLabel: "Sketch",
                    pngData: Data([0x00, 0x01]),
                    isGenerating: false
                )
            }
            .padding()
        }
        .zdrSoftScrollEdge()

        _ = harness.mount(chromeShowcase, colorScheme: .dark, contrast: .standard)
        _ = harness.mount(chromeShowcase, colorScheme: .light, contrast: .increased)

        // Test live state transitions for voice waveform, reasoning, image generation -> reveal -> regenerate, and hold reset
        let model = VoiceAndImageHostModel()
        _ = harness.mount(DynamicComponentsHostView(model: model), spinSeconds: 0.05)

        model.reasoningText = "Initial reasoning step. Added verification pass."
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
        // Trigger second reasoning delta past the 120ms auto-scroll throttle window
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.14))
        model.reasoningText = "Initial reasoning step. Added verification pass. Confirming layout stability across three lines."
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
        model.reasoningStreaming = false
        model.audioLevel = 0.9
        model.isListening = false
        model.pngData = samplePNG
        model.isGenerating = false
        model.resetTrigger += 1
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        model.isGenerating = true
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
    }
}
#endif
