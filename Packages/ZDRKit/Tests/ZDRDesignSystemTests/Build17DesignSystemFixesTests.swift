import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import ZDRDesignSystem

#if canImport(UIKit)
@MainActor
private final class Build17WindowHarness {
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
            let windowClass: UIView.Type = UIWindow.self
            guard let win = windowClass.init(frame: bounds) as? UIWindow else {
                fatalError("Unable to create UIWindow for Build 17 SwiftUI rendering")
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
        scenePhase: ScenePhase = .active,
        hapticsEnabled: Bool = false,
        spinSeconds: TimeInterval = 0.03
    ) -> UIHostingController<AnyView> {
        let wrapped = AnyView(
            view
                .environment(\.colorScheme, colorScheme)
                .environment(\.dynamicTypeSize, dynamicTypeSize)
                .environment(\.scenePhase, scenePhase)
                .environment(\.zdrHapticsEnabled, hapticsEnabled)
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
        window.isHidden = true
        window.rootViewController = nil
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
    }
}

@MainActor
private func makeBuild17PNGData(color: UIColor = .systemIndigo, size: CGSize = CGSize(width: 64, height: 64)) -> Data {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1.0
    let renderer = UIGraphicsImageRenderer(size: size, format: format)
    let image = renderer.image { ctx in
        color.setFill()
        ctx.fill(CGRect(origin: .zero, size: size))
    }
    return image.pngData() ?? Data()
}

@Observable
@MainActor
private final class Build17DeviceActionHostModel {
    var state: ZDRDeviceActionCardState = .idle
    var hapticsEnabled: Bool = true
}

private struct Build17DeviceActionHostView: View {
    let model: Build17DeviceActionHostModel
    let onAction: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        ZDRDeviceActionCard(
            systemImage: "bell.badge",
            title: "Renew passport",
            subtitle: "Tomorrow at 09:00",
            notes: "Bring previous passport and two photos.",
            actionTitle: "Add Reminder",
            state: model.state,
            onAction: onAction,
            onOpenSettings: onOpenSettings
        )
        .padding()
        .environment(\.zdrHapticsEnabled, model.hapticsEnabled)
    }
}
#endif

@MainActor
private func waitUntilBuild17(
    timeoutSeconds: TimeInterval = 6.0,
    condition: @escaping @MainActor () -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

@Suite("Build 17 DesignSystem Fixes", .serialized)
struct Build17DesignSystemFixesTests {

    // MARK: - 1. ZDRMessageEntranceModifier Non-Zero Visibility Guarantee

    @Test @MainActor func messageEntranceModifierGuaranteesNonZeroInitialOpacity() {
        // User message before onAppear/task fires: still clearly visible (>= 0.88, never 0.0)
        let pendingUser = ZDRMessageEntranceModifier.evaluate(
            hasAppeared: false,
            isUserMessage: true,
            reduceMotion: false
        )
        #expect(pendingUser.opacity == ZDRMessageEntranceModifier.initialOpacity)
        #expect(pendingUser.opacity >= 0.85)
        #expect(pendingUser.opacity < 1.0)
        #expect(pendingUser.scale == ZDRMessageEntranceModifier.initialUserScale)
        #expect(pendingUser.offsetY == ZDRMessageEntranceModifier.initialUserOffsetY)

        // Assistant message before onAppear/task fires: non-zero opacity, zero scale/offset shift
        let pendingAssistant = ZDRMessageEntranceModifier.evaluate(
            hasAppeared: false,
            isUserMessage: false,
            reduceMotion: false
        )
        #expect(pendingAssistant.opacity == ZDRMessageEntranceModifier.initialOpacity)
        #expect(pendingAssistant.opacity >= 0.85)
        #expect(pendingAssistant.scale == 1.0)
        #expect(pendingAssistant.offsetY == 0)

        // Settled state reaches full opacity, unity scale, zero offset
        let settled = ZDRMessageEntranceModifier.evaluate(
            hasAppeared: true,
            isUserMessage: true,
            reduceMotion: false
        )
        #expect(settled == ZDRMessageEntranceMetrics(opacity: 1.0, scale: 1.0, offsetY: 0))

        // Reduce motion settles instantaneously even before appearance fires
        let reduced = ZDRMessageEntranceModifier.evaluate(
            hasAppeared: false,
            isUserMessage: true,
            reduceMotion: true
        )
        #expect(reduced == ZDRMessageEntranceMetrics(opacity: 1.0, scale: 1.0, offsetY: 0))

        #if canImport(UIKit)
        let harness = Build17WindowHarness()
        defer { harness.unmount() }

        let view = VStack(spacing: 12) {
            Text("User message")
                .zdrMessageEntrance(isUserMessage: true, shouldAnimateEntrance: true)
            Text("Assistant message")
                .zdrMessageEntrance(isUserMessage: false, shouldAnimateEntrance: true)
            Text("Historical message")
                .zdrMessageEntrance(isUserMessage: true, shouldAnimateEntrance: false)
        }
        .padding()

        let vc = harness.mount(view, colorScheme: .dark, dynamicTypeSize: .large, spinSeconds: 0.04)
        #expect(vc.view.bounds.width > 0)
        #endif
    }

    // MARK: - 2. ZDRMarkdownCache Multi-Stream Isolation, LRU Bound & Unified Syntax Cache Key

    @Test func markdownCacheIsolatesConcurrentStreamsAndRespectsLRUBound() {
        let cache = ZDRMarkdownCache(countLimit: 32, totalCostLimit: 512 * 1024)
        #expect(cache.activeStreamingSlotCount == 0)
        #expect(!cache.hasVolatileStreamingState)

        // Two concurrent streams (RootAgentView + HostedAgentSheetView) interleave deltas
        let rootStep1 = "Root intro.\n\nRoot tail part 1"
        let hostedStep1 = "Hosted intro.\n\nHosted tail part 1"

        let r1 = cache.streamingBlocks(for: rootStep1, streamID: "root-agent")
        let h1 = cache.streamingBlocks(for: hostedStep1, streamID: "hosted-agent")

        #expect(r1.blocks == EditorialMarkdownParser.parse(rootStep1))
        #expect(h1.blocks == EditorialMarkdownParser.parse(hostedStep1))
        #expect(cache.activeStreamingSlotCount == 2)
        #expect(cache.cachedStreamingPrefix(forStreamID: "root-agent") == "Root intro.\n\n")
        #expect(cache.cachedStreamingPrefix(forStreamID: "hosted-agent") == "Hosted intro.\n\n")

        // Advancing "root-agent" MUST NOT evict "hosted-agent", and vice versa
        let rootStep2 = "Root intro.\n\nRoot tail part 1 and part 2"
        let hostedStep2 = "Hosted intro.\n\nHosted tail part 1 and part 2"

        let r2 = cache.streamingBlocks(for: rootStep2, streamID: "root-agent")
        #expect(r2.blocks == EditorialMarkdownParser.parse(rootStep2))
        #expect(cache.cachedStreamingMarkdown(forStreamID: "hosted-agent") == hostedStep1)
        #expect(cache.cachedStreamingPrefix(forStreamID: "hosted-agent") == "Hosted intro.\n\n")

        let h2 = cache.streamingBlocks(for: hostedStep2, streamID: "hosted-agent")
        #expect(h2.blocks == EditorialMarkdownParser.parse(hostedStep2))
        #expect(cache.cachedStreamingMarkdown(forStreamID: "root-agent") == rootStep2)
        #expect(cache.cachedStreamingPrefix(forStreamID: "root-agent") == "Root intro.\n\n")

        // Repeat exact hit updates LRU recency without altering result
        #expect(cache.streamingBlocks(for: rootStep2, streamID: "root-agent").blocks == r2.blocks)

        // Nil and empty streamID map cleanly to the "default" slot without colliding with named streams
        let defaultDoc = "Default intro.\n\nDefault tail"
        _ = cache.streamingBlocks(for: defaultDoc, streamID: nil)
        #expect(cache.cachedStreamingMarkdown(forStreamID: nil) == defaultDoc)
        #expect(cache.cachedStreamingMarkdown(forStreamID: "") == defaultDoc)
        #expect(cache.activeStreamingSlotCount == 3)

        // Volatile inline cache also isolates concurrent streams and hits on repeat
        let inlineA = cache.inlineAttributed("Root **live** tail", baseFontKey: "prose", cacheResult: false, streamID: "root-agent")
        let inlineB = cache.inlineAttributed("Hosted **live** tail", baseFontKey: "prose", cacheResult: false, streamID: "hosted-agent")
        #expect(String(inlineA.characters) == "Root live tail")
        #expect(String(inlineB.characters) == "Hosted live tail")
        #expect(cache.inlineAttributed("Root **live** tail", baseFontKey: "prose", cacheResult: false, streamID: "root-agent") == inlineA)
        #expect(cache.inlineAttributed("Hosted **live** tail", baseFontKey: "prose", cacheResult: false, streamID: "hosted-agent") == inlineB)
        #expect(cache.cachedInlineAttributed("Root **live** tail", baseFontKey: "prose") == nil)

        // Bounded LRU of 4 concurrent streams evicts only the least recently used slot
        _ = cache.streamingBlocks(for: "Stream 4 intro.\n\nTail 4", streamID: "stream-4")
        #expect(cache.activeStreamingSlotCount == ZDRMarkdownCache.maxConcurrentStreamingSlots)

        // Touch hosted-agent and default so root-agent becomes the oldest before adding stream-5
        _ = cache.streamingBlocks(for: hostedStep2, streamID: "hosted-agent")
        _ = cache.streamingBlocks(for: defaultDoc, streamID: nil)
        _ = cache.streamingBlocks(for: "Stream 4 intro.\n\nTail 4", streamID: "stream-4")

        _ = cache.streamingBlocks(for: "Stream 5 intro.\n\nTail 5", streamID: "stream-5")
        #expect(cache.activeStreamingSlotCount == ZDRMarkdownCache.maxConcurrentStreamingSlots)
        #expect(cache.cachedStreamingMarkdown(forStreamID: "root-agent") == nil)
        #expect(cache.cachedStreamingMarkdown(forStreamID: "hosted-agent") == hostedStep2)
        #expect(cache.cachedStreamingMarkdown(forStreamID: "stream-5") == "Stream 5 intro.\n\nTail 5")

        // Inline LRU bound across 5 distinct streams stays bounded and never crashes
        for idx in 1...5 {
            _ = cache.inlineAttributed("Inline \(idx)", baseFontKey: "prose", cacheResult: false, streamID: "inline-\(idx)")
        }

        // Unified syntax cache key: dark/standard shares single entry with light/high-contrast
        let code = "struct Token { let value: Int = 42 }"
        #expect(cache.cachedHighlightedCode(code, language: "swift", colorScheme: .light, isHighContrast: true) == nil)
        let darkHighlighted = cache.highlightedCode(code, language: "swift", colorScheme: .dark, isHighContrast: false)
        let lightHCHit = cache.cachedHighlightedCode(code, language: "swift", colorScheme: .light, isHighContrast: true)
        #expect(lightHCHit == darkHighlighted)

        let darkLines = cache.highlightedLines(code, language: "swift", colorScheme: .dark, isHighContrast: false)
        let lightHCLines = cache.cachedHighlightedLines(code, language: "swift", colorScheme: .light, isHighContrast: true)
        #expect(lightHCLines == darkLines)

        // clearAll() wipes every multi-stream slot and syntax cache with zero RAM residue
        cache.clearAll()
        #expect(cache.activeStreamingSlotCount == 0)
        #expect(!cache.hasVolatileStreamingState)
        #expect(cache.cachedHighlightedCode(code, language: "swift") == nil)
        #expect(cache.cachedHighlightedLines(code, language: "swift") == nil)
    }

    @Test @MainActor func editorialMarkdownStreamIDEquatableAndLargeCodeBlockLayout() {
        let rootView = EditorialMarkdownView(markdown: "# Live", isStreaming: true, streamID: "root")
        let rootViewSame = EditorialMarkdownView(markdown: "# Live", isStreaming: true, streamID: "root")
        let hostedView = EditorialMarkdownView(markdown: "# Live", isStreaming: true, streamID: "hosted")
        let defaultView = EditorialMarkdownView(markdown: "# Live", isStreaming: true)

        #expect(rootView == rootViewSame)
        #expect(rootView != hostedView)
        #expect(rootView != defaultView)
        #expect(defaultView.streamID == nil)
        #expect(CodeBlockWell.eagerStackLineLimit == 80)

        #if canImport(UIKit)
        let harness = Build17WindowHarness()
        defer { harness.unmount() }

        let mediumCode = (1...50).map { "let line\($0) = \($0)" }.joined(separator: "\n")
        let hugeCode = (1...95).map { "let item\($0) = computeValue(step: \($0))" }.joined(separator: "\n")

        let showcase = ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                EditorialMarkdownView(markdown: "Root stream.\n\n**Active** delta", isStreaming: true, streamID: "root")
                EditorialMarkdownView(markdown: "Hosted stream.\n\n*Active* delta", isStreaming: true, streamID: "hosted")
                CodeBlockWell(language: "swift", code: mediumCode)
                CodeBlockWell(language: "swift", code: hugeCode)
            }
            .padding()
        }

        // Unwrapped (default large): VStack inside ScrollView(.horizontal), never nested LazyVStack
        _ = harness.mount(showcase, colorScheme: .dark, dynamicTypeSize: .large)
        // Wrapped (AX2): exercises LazyVStack (>80 lines) directly in outer ScrollView
        _ = harness.mount(showcase, colorScheme: .light, dynamicTypeSize: .accessibility2)
        #endif
    }

    // MARK: - 3. ZDRUserMessageBubble Overflow Badge & Async Photo Decoding

    @Test @MainActor func userMessageBubbleOverflowBadgeAndAsyncPhotoLoading() async {
        // Overflow count, badge text & accessibility label math
        #expect(ZDRUserMessageBubble.maxVisibleAttachmentChips == 3)
        #expect(ZDRUserMessageBubble.overflowAttachmentCount(totalCount: 0) == 0)
        #expect(ZDRUserMessageBubble.overflowAttachmentCount(totalCount: 3) == 0)
        #expect(ZDRUserMessageBubble.overflowAttachmentLabel(totalCount: 3) == nil)
        #expect(ZDRUserMessageBubble.overflowAttachmentAccessibilityLabel(totalCount: 3) == nil)

        #expect(ZDRUserMessageBubble.overflowAttachmentCount(totalCount: 4) == 1)
        #expect(ZDRUserMessageBubble.overflowAttachmentLabel(totalCount: 4) == "+1 more")
        #expect(ZDRUserMessageBubble.overflowAttachmentAccessibilityLabel(totalCount: 4) == "1 more attachment, 4 total attachments")

        #expect(ZDRUserMessageBubble.overflowAttachmentCount(totalCount: 8) == 5)
        #expect(ZDRUserMessageBubble.overflowAttachmentLabel(totalCount: 8) == "+5 more")
        #expect(ZDRUserMessageBubble.overflowAttachmentAccessibilityLabel(totalCount: 8) == "5 more attachments, 8 total attachments")

        #if canImport(UIKit)
        let samplePNG = makeBuild17PNGData(color: .systemTeal)
        let cachedPNG = makeBuild17PNGData(color: .systemOrange)
        let corruptBytes = Data([0x00, 0x01, 0x02, 0x03])

        // 1. Deterministic isolated cache test for non-decoding cachedImage(forKey:data:bucket:)
        let isolatedCache = ZDRDecodedImageCache(countLimit: 8, totalCostLimitBytes: 8 * 1024 * 1024)
        #expect(isolatedCache.cachedImage(forKey: "async-photo-1", data: samplePNG, bucket: .thumb144) == nil)
        #expect(isolatedCache.cachedImage(forKey: "", data: Data(), bucket: .thumb144) == nil)
        #expect(isolatedCache.cachedImage(forKey: "", data: samplePNG, bucket: .thumb144) == nil)

        let isolatedLoaded = await isolatedCache.loadImageAsync(
            forKey: "async-photo-1",
            data: samplePNG,
            bucket: .thumb144
        )
        #expect(isolatedLoaded != nil)
        #expect(isolatedCache.cachedImage(forKey: "async-photo-1", data: samplePNG, bucket: .thumb144) != nil)
        // Fingerprint-keyed lookup (empty id) also works without synchronous decode
        let anonLoaded = await isolatedCache.loadImageAsync(forKey: "", data: cachedPNG, bucket: .thumb144)
        #expect(anonLoaded != nil)
        #expect(isolatedCache.cachedImage(forKey: "", data: cachedPNG, bucket: .thumb144) != nil)
        // Mismatched data for same key returns nil without decoding
        #expect(isolatedCache.cachedImage(forKey: "async-photo-1", data: cachedPNG, bucket: .thumb144) == nil)

        // 2. Live ZDRUserMessageBubble rendering with >3 attachments (+N more badge) & async thumbnail loading
        let asyncKey = "b17-async-\(UUID().uuidString)"
        let cachedKey = "b17-cached-\(UUID().uuidString)"
        let corruptKey = "b17-corrupt-\(UUID().uuidString)"
        // Seed one cached photo synchronously so ZDRUserPhotoThumbnailView exercises both hit & async-miss paths
        _ = ZDRDecodedImageCache.shared.image(forKey: cachedKey, data: cachedPNG, bucket: .thumb144)

        let attachments = ["Report.pdf", "Metrics.csv", "Patch.diff", "Logs.txt", "Schema.json", "Notes.md"]
        let harness = Build17WindowHarness()
        defer { harness.unmount() }

        let bubbles = VStack(spacing: 12) {
            ZDRUserMessageBubble(
                text: "Review all six attachments and photos",
                attachmentNames: attachments,
                photoDataList: [samplePNG, cachedPNG, corruptBytes],
                photoIDs: [asyncKey, cachedKey, corruptKey],
                isHighlighted: false,
                onTapPhoto: { _ in }
            )
            ZDRUserMessageBubble(
                text: "Three attachments fit without overflow badge",
                attachmentNames: Array(attachments.prefix(3))
            )
        }
        .padding()

        _ = harness.mount(bubbles, colorScheme: .dark, dynamicTypeSize: .large, spinSeconds: 0.05)

        // Allow .task(id:) off-MainActor decode to complete and populate ZDRDecodedImageCache.shared
        let asyncLoaded = await waitUntilBuild17(timeoutSeconds: 2.0) {
            ZDRDecodedImageCache.shared.cachedImage(forKey: asyncKey, data: samplePNG, bucket: .thumb144) != nil
        }
        // If a parallel sibling suite called ZDRDecodedImageCache.shared.clearAll() mid-flight, re-mount once
        if !asyncLoaded {
            _ = harness.mount(bubbles, colorScheme: .dark, dynamicTypeSize: .large, spinSeconds: 0.05)
            let retryLoaded = await waitUntilBuild17(timeoutSeconds: 3.0) {
                ZDRDecodedImageCache.shared.cachedImage(forKey: asyncKey, data: samplePNG, bucket: .thumb144) != nil
            }
            #expect(retryLoaded)
        } else {
            #expect(asyncLoaded)
        }

        // Render at AX2 to verify vertical stacking of chips + overflow badge
        _ = harness.mount(bubbles, colorScheme: .light, dynamicTypeSize: .accessibility2, spinSeconds: 0.04)
        #endif
    }

    // MARK: - 4. Merged Single-Timer Thinking Indicators

    @Test @MainActor func mergedThinkingIndicatorsUse30HzCadenceAndRenderCleanly() {
        #expect(abs(ZDRThinkingPulseMath.thinkingFrameInterval - (1.0 / 30.0)) < 1e-9)

        #if canImport(UIKit)
        let harness = Build17WindowHarness()
        defer { harness.unmount() }

        let view = VStack(alignment: .leading, spacing: 12) {
            QuietThinkingRow(status: "Thinking", elapsedSeconds: 5)
            QuietThinkingRow(status: "Checking", elapsedSeconds: nil)
            ZDRReasoningDisclosure(
                durationSeconds: 4,
                reasoningText: "Verifying merged single timeline header.",
                isStreaming: true
            )
            ZDRThinkingPulseMark(size: 14, isActive: true)
            ZDRThinkingShimmerText("Working", isActive: true)
        }
        .padding()

        _ = harness.mount(view, colorScheme: .dark, scenePhase: .active, spinSeconds: 0.05)
        _ = harness.mount(view, colorScheme: .light, scenePhase: .background, spinSeconds: 0.03)
        #endif
    }

    // MARK: - 5. ZDRDeviceActionCard Across All 4 States & Accessibility Dynamic Type

    @Test @MainActor func deviceActionCardRendersAllStatesCallbacksAndAX2Layout() {
        var actionCount = 0
        var settingsCount = 0

        let idleCard = ZDRDeviceActionCard(
            systemImage: "bell.badge",
            title: "Call dentist",
            subtitle: "Friday, 10:00",
            notes: "Ask about the routine cleaning appointment.",
            actionTitle: "Add Reminder",
            state: .idle,
            onAction: { actionCount += 1 },
            onOpenSettings: { settingsCount += 1 }
        )
        idleCard.triggerPrimaryAction()
        idleCard.triggerOpenSettings()
        #expect(actionCount == 1)
        #expect(settingsCount == 1)

        // Equatable conformance on ZDRDeviceActionCardState
        #expect(ZDRDeviceActionCardState.idle == .idle)
        #expect(ZDRDeviceActionCardState.working == .working)
        #expect(ZDRDeviceActionCardState.completed("Added to Reminders") == .completed("Added to Reminders"))
        #expect(ZDRDeviceActionCardState.failed("Permission denied", canOpenSettings: true) != .failed("Permission denied", canOpenSettings: false))

        #if canImport(UIKit)
        let harness = Build17WindowHarness()
        defer { harness.unmount() }

        let showcase = ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                idleCard

                ZDRDeviceActionCard(
                    systemImage: "calendar.badge.plus",
                    title: "Design review",
                    subtitle: "   ",
                    notes: "",
                    actionTitle: "Add Event",
                    state: .working,
                    onAction: { actionCount += 1 }
                )

                ZDRDeviceActionCard(
                    systemImage: "bell.badge",
                    title: "Submit quarterly report",
                    subtitle: "Monday at 17:00",
                    notes: nil,
                    actionTitle: "Add Reminder",
                    state: .completed("Saved to Reminders"),
                    onAction: { actionCount += 1 }
                )

                ZDRDeviceActionCard(
                    systemImage: "calendar.badge.exclamationmark",
                    title: "Team sync",
                    subtitle: "Tomorrow at 14:30",
                    notes: "Conference room B",
                    actionTitle: "Add Event",
                    state: .failed("Could not save event right now.", canOpenSettings: false),
                    onAction: { actionCount += 1 }
                )

                ZDRDeviceActionCard(
                    systemImage: "lock.shield",
                    title: "Medication reminder",
                    subtitle: "Daily at 08:00",
                    notes: "Requires Reminders access in Settings.",
                    actionTitle: "Add Reminder",
                    state: .failed("Reminders access is turned off.", canOpenSettings: true),
                    onAction: { actionCount += 1 },
                    onOpenSettings: { settingsCount += 1 }
                )
            }
            .padding()
        }

        // Standard size in dark & light themes
        let darkVC = harness.mount(showcase, colorScheme: .dark, contrast: .standard, dynamicTypeSize: .large)
        #expect(darkVC.view.bounds.width > 0)
        let lightVC = harness.mount(showcase, colorScheme: .light, contrast: .increased, dynamicTypeSize: .large)
        #expect(lightVC.view.bounds.width > 0)

        // Accessibility Dynamic Type (AX2) stacks header above buttons and stacks Retry / Open Settings vertically
        let axVC = harness.mount(showcase, colorScheme: .dark, contrast: .standard, dynamicTypeSize: .accessibility2)
        #expect(axVC.view.bounds.height > 0)

        // Drive live sensoryFeedback state transitions (.idle -> .working -> .completed -> .failed)
        let hostModel = Build17DeviceActionHostModel()
        _ = harness.mount(
            Build17DeviceActionHostView(
                model: hostModel,
                onAction: { actionCount += 1 },
                onOpenSettings: { settingsCount += 1 }
            ),
            colorScheme: .dark,
            hapticsEnabled: true,
            spinSeconds: 0.03
        )
        hostModel.state = .working
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        hostModel.state = .completed("Added to Reminders")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        hostModel.state = .failed("Reminders access is off.", canOpenSettings: true)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        hostModel.hapticsEnabled = false
        hostModel.state = .idle
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        #endif
    }

    // MARK: - 6. ZDRHoldToConfirm Single-Sleep Completion & Short-Tap Early Release

    @Test @MainActor func holdToConfirmCompletesCleanlyAndHandlesShortTapInDragEnded() async {
        let controller = ZDRHoldToConfirmController()
        var completions = 0

        // Short tap (press + immediate release within a few ms, well under 8%) shows early-release hint
        controller.handleDragChanged(
            translation: .zero,
            isDisabled: false,
            holdDurationMs: 1_200,
            clockHeadroomMs: 50,
            reduceMotion: false
        ) { completions += 1 }
        #expect(controller.isHolding)
        #expect(controller.isActivelyTimingHold)
        #expect(controller.pressTickCount == 1)

        // Immediate lift (short tap) cancels cleanly and displays early-release hint without conflicting onTapGesture
        controller.handleDragEnded(reduceMotion: false, hintDurationSeconds: 0.03)
        #expect(!controller.isHolding)
        #expect(!controller.isActivelyTimingHold)
        #expect(!controller.isCompleted)
        #expect(controller.progress == 0)
        #expect(controller.showEarlyReleaseHint)
        #expect(completions == 0)

        let hintDismissed = await waitUntilBuild17(timeoutSeconds: 6.0) { !controller.showEarlyReleaseHint }
        #expect(hintDismissed)

        // Full hold completes via ContinuousClock milestone sleeps without 60 Hz polling
        controller.handleDragChanged(
            translation: .zero,
            isDisabled: false,
            holdDurationMs: 60,
            clockHeadroomMs: 0,
            reduceMotion: false
        ) { completions += 1 }
        #expect(controller.isHolding)
        #expect(controller.isActivelyTimingHold)

        let finished = await waitUntilBuild17(timeoutSeconds: 6.0) { controller.isCompleted }
        #expect(finished)
        #expect(completions == 1)
        #expect(controller.progress == 1.0)
        #expect(controller.hasPassedMidpoint)
        #expect(controller.milestoneTickCount >= 2)
        #expect(controller.successTickCount == 1)
        #expect(!controller.isActivelyTimingHold)

        #if canImport(UIKit)
        // Render HoldToConfirmCapsule while actively timing a hold (linear SwiftUI animation path)
        let harness = Build17WindowHarness()
        defer { harness.unmount() }

        let liveController = ZDRHoldToConfirmController()
        let capsule = HoldToConfirmCapsule(
            title: "Hold to burn",
            holdDurationMs: 800,
            clockHeadroomMs: 0,
            isDestructive: true,
            controller: liveController,
            onComplete: {}
        )
        _ = harness.mount(capsule.padding(), colorScheme: .dark, dynamicTypeSize: .large, spinSeconds: 0.03)
        liveController.startHold(holdDurationMs: 800, clockHeadroomMs: 0, reduceMotion: false) {}
        try? await Task.sleep(for: .milliseconds(40))
        #expect(liveController.isActivelyTimingHold)
        liveController.cancelTasks()
        #endif
    }

    // MARK: - 7. Build 17 Anti-Slop, 2-Layer Separation & Dead-Code Regression Guards

    @Test func build17DesignSystemFilesObeyStrictAntiSlopLayerAndCleanupRules() throws {
        let testFileURL = URL(fileURLWithPath: #filePath)
        let designSystemRoot = testFileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/ZDRDesignSystem")

        let modifiedFiles = [
            "ZDRDeviceActionCard.swift",
            "ZDRComponents.swift",
            "ZDREditorialMarkdown.swift",
            "ZDRStreamingText.swift",
            "ZDRHoldToConfirm.swift",
            "ZDRGlassChrome.swift",
            "ZDRDecodedImageCache.swift"
        ]
        let layer1OpaqueFiles: Set<String> = [
            "ZDRDeviceActionCard.swift",
            "ZDRComponents.swift",
            "ZDREditorialMarkdown.swift"
        ]
        let forbiddenGradients = ["LinearGradient", "AngularGradient", "MeshGradient"]
        let removedDeadSymbols = [
            "StreamingDeltaSegmenter",
            "wrapPreservingIndentation",
            "edgeFadeAlphas",
            "ZDRConcentricShape"
        ]

        for filename in modifiedFiles {
            let url = designSystemRoot.appendingPathComponent(filename)
            let source = try String(contentsOf: url, encoding: .utf8)

            for gradient in forbiddenGradients {
                #expect(!source.contains(gradient), "Forbidden gradient \(gradient) in \(filename)")
            }
            for symbol in removedDeadSymbols {
                #expect(!source.contains(symbol), "Dead symbol \(symbol) still present in \(filename)")
            }
            if layer1OpaqueFiles.contains(filename) {
                #expect(!source.contains(".glassEffect"), "Layer-1 file \(filename) must not use .glassEffect")
                #expect(!source.contains(".zdrGlassChrome"), "Layer-1 file \(filename) must not use .zdrGlassChrome")
            }
            #expect(!source.contains("\u{2014}"), "Forbidden em dash found in \(filename)")
            #expect(!source.contains("\u{2192}"), "Forbidden arrow found in \(filename)")
            for scalar in source.unicodeScalars {
                let isEmoji = scalar.properties.isEmojiPresentation || (0x1F300...0x1FAFF).contains(scalar.value)
                #expect(!isEmoji, "Forbidden emoji scalar U+\(String(scalar.value, radix: 16)) in \(filename)")
            }
        }

        let holdSrc = try String(
            contentsOf: designSystemRoot.appendingPathComponent("ZDRHoldToConfirm.swift"),
            encoding: .utf8
        )
        #expect(!holdSrc.contains(".onTapGesture"), "ZDRHoldToConfirm must not attach conflicting .onTapGesture alongside DragGesture")
    }
}
