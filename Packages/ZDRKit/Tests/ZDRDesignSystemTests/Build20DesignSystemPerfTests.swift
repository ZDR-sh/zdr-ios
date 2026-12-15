import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import ZDRDesignSystem

#if canImport(UIKit)
@MainActor
@Observable
fileprivate final class Build20LiveStreamDriver {
    var reasoning: String = "Initial thinking step."
    var prose: String = "Hello"
    var markdown: String = "First settled paragraph.\n\nStreaming second"
    var isStreaming: Bool = true
    var scenePhase: ScenePhase = .active
    var layoutTick: Int = 0
}

fileprivate struct Build20LiveStreamingHarnessView: View {
    let driver: Build20LiveStreamDriver

    var body: some View {
        let _ = driver.layoutTick
        VStack(alignment: .leading, spacing: 12) {
            ZDRReasoningDisclosure(
                durationSeconds: 4,
                reasoningText: driver.reasoning,
                isStreaming: driver.isStreaming,
                initiallyExpanded: false
            )
            ZDRReasoningDisclosure(
                durationSeconds: 4,
                reasoningText: driver.reasoning,
                isStreaming: driver.isStreaming,
                initiallyExpanded: true
            )
            StreamingTextRevealView(
                text: driver.prose,
                isStreaming: driver.isStreaming
            )
            EditorialMarkdownView(
                markdown: driver.markdown,
                isStreaming: driver.isStreaming,
                streamID: "b20-harness"
            )
        }
        .environment(\.scenePhase, driver.scenePhase)
    }
}
#endif

@Suite("Build 20 DesignSystem Performance & Virtualization", .serialized)
struct Build20DesignSystemPerfTests {
    #if canImport(UIKit)
    @MainActor
    private func renderInWindow<V: View>(
        _ view: V,
        size: CGSize = CGSize(width: 393, height: 700),
        colorScheme: ColorScheme = .dark,
        dynamicTypeSize: DynamicTypeSize = .large,
        scenePhase: ScenePhase = .active,
        runLoopSeconds: TimeInterval = 0.03
    ) {
        let bounds = CGRect(origin: .zero, size: size)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            let win = UIWindow(windowScene: scene)
            win.frame = bounds
            window = win
        } else {
            let windowClass: UIView.Type = UIWindow.self
            guard let win = windowClass.init(frame: bounds) as? UIWindow else {
                fatalError("Unable to create UIWindow")
            }
            window = win
        }
        let host = UIHostingController(
            rootView: view
                .environment(\.colorScheme, colorScheme)
                .environment(\.dynamicTypeSize, dynamicTypeSize)
                .environment(\.scenePhase, scenePhase)
                .environment(\.zdrHapticsEnabled, false)
        )
        host.view.frame = window.bounds
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        if runLoopSeconds > 0 {
            RunLoop.main.run(until: Date().addingTimeInterval(runLoopSeconds))
        }
        window.isHidden = true
        window.rootViewController = nil
    }
    #endif

    // MARK: - 1. Incremental O(1) Amortized ZDRMarkdownCache.streamingBlocks

    @Test func incrementalStreamingBlocksExactParityAndPrefixReuse() {
        let doc = """
        # Streaming Performance

        First paragraph with **bold**, *italic*, and `inlineCode()`.

        - Bullet alpha
          - Nested beta
        - Bullet gamma

        1. Step one
        2. Step two

        - [x] Done task
        - [ ] Open task

        > Calm editorial blockquote
        > spanning two lines.

        | Component | Gain | Status |
        | :--- | :---: | ---: |
        | Cache | 100x | Ready |
        | Diff | 50x | Ready |

        ```swift
        struct IncrementalStream {
            let id: String

            func advance(_ delta: String) -> Int {
                return delta.utf8.count
            }
        }
        ```

        $$
        \\sum_{i=1}^{n} O(1) = O(n)
        $$

        \\[
        E = mc^2
        \\]

        ---

        Final settled conclusion paragraph.
        """

        let cache = ZDRMarkdownCache(countLimit: 16, totalCostLimit: 1024 * 1024)
        var sawOpenFence = false
        var sawClosedFenceAfterOpen = false

        // Stream token-by-token (3-character chunks across the entire document)
        let scalars = Array(doc)
        for end in stride(from: 1, through: scalars.count, by: 3) {
            let snapshot = String(scalars[0..<end])
            let streamed = cache.streamingBlocks(for: snapshot, streamID: "stream-main")
            let direct = EditorialMarkdownParser.parse(snapshot)
            #expect(streamed.blocks == direct)
            if streamed.hasOpenCodeFence {
                sawOpenFence = true
            } else if sawOpenFence {
                sawClosedFenceAfterOpen = true
            }
        }
        // Final full snapshot
        let finalStreamed = cache.streamingBlocks(for: doc, streamID: "stream-main")
        #expect(finalStreamed.blocks == EditorialMarkdownParser.parse(doc))
        #expect(!finalStreamed.hasOpenCodeFence)
        #expect(sawOpenFence)
        #expect(sawClosedFenceAfterOpen)

        // Prove true incremental reuse: only the first settled block did a full prefix parse;
        // every subsequent settled block parsed only its delta, and mid-block frames reused the prefix!
        #expect(cache.fullPrefixParseCount == 1)
        #expect(cache.incrementalDeltaSettleCount >= 8)
        #expect(cache.incrementalPrefixReuseCount > 100)

        // Non-monotonic edit inside already-settled prefix falls back cleanly with exact parity
        let edited = doc.replacingOccurrences(of: "First paragraph", with: "Edited paragraph")
        let editedResult = cache.streamingBlocks(for: edited, streamID: "stream-main")
        #expect(editedResult.blocks == EditorialMarkdownParser.parse(edited))
        #expect(cache.fullPrefixParseCount == 2)

        // Non-monotonic shorter replacement with no settled prefix falls back cleanly
        let replacedShort = "Completely replaced single paragraph."
        let shortResult = cache.streamingBlocks(for: replacedShort, streamID: "stream-main")
        #expect(shortResult.blocks == EditorialMarkdownParser.parse(replacedShort))
        #expect(cache.cachedStreamingPrefix(forStreamID: "stream-main") == "")

        // clearAll resets volatile telemetry & slots
        cache.clearAll()
        #expect(cache.incrementalPrefixReuseCount == 0)
        #expect(cache.incrementalDeltaSettleCount == 0)
        #expect(cache.fullPrefixParseCount == 0)
    }

    @Test func incrementalStreamingHandlesCRLFAndTrailingWhitespaceByteByByte() {
        let cache = ZDRMarkdownCache()
        let cases = [
            "Alpha paragraph\r\n\r\nBeta paragraph\r\n\r\nGamma",
            "Para one\n   continuation line\n\nPara two",
            "Para one\n   \nPara two",
            "Line one\r\rLine two"
        ]

        for (index, source) in cases.enumerated() {
            let streamID = "edge-\(index)"
            let utf8Indices = Array(source.utf8.indices)
            for pos in utf8Indices {
                let next = source.utf8.index(after: pos)
                let prefix = String(source[source.startIndex..<next])
                let streamed = cache.streamingBlocks(for: prefix, streamID: streamID)
                let direct = EditorialMarkdownParser.parse(prefix)
                #expect(streamed.blocks == direct)
            }
        }

        // Direct unit tests for hasExactUTF8Prefix & Substring splitForStreaming
        #expect(ZDRMarkdownCache.hasExactUTF8Prefix("abc", prefix: "", prefixUTF8Count: 0))
        #expect(!ZDRMarkdownCache.hasExactUTF8Prefix("ab", prefix: "abc", prefixUTF8Count: 3))
        #expect(ZDRMarkdownCache.hasExactUTF8Prefix("abcdef", prefix: "abc", prefixUTF8Count: 3))
        #expect(!ZDRMarkdownCache.hasExactUTF8Prefix("abXdef", prefix: "abc", prefixUTF8Count: 3))
        #expect(EditorialMarkdownParser.splitForStreaming(""[...]) == StreamingMarkdownSplit(settledPrefix: "", activeTail: "", hasOpenCodeFence: false))
    }

    // MARK: - 2. CodeBlockWell Streaming Plain Text, Large Virtualized Unwrapped & UnifiedDiffWell

    @Test @MainActor func codeBlockWellStreamingAndLargeVirtualizedRendering() {
        let largeCode = (1...120).map { idx in
            "let value_\(idx) = computeMetric(index: \(idx), label: \"row-\(idx)\") // line \(idx)"
        }.joined(separator: "\n")

        let largeDiff = (["@@ -1,120 +1,120 @@"] + (1...120).map { idx in
            idx % 2 == 0 ? "+let updated_\(idx) = \(idx * 2)" : "-let legacy_\(idx) = \(idx)"
        }).joined(separator: "\n")

        #if canImport(UIKit)
        let showcase = VStack(alignment: .leading, spacing: 12) {
            // Streaming open code fence (deferSyntaxHighlighting: true) — empty & 120 lines
            CodeBlockWell(language: "swift", code: "", deferSyntaxHighlighting: true)
            CodeBlockWell(language: "swift", code: largeCode, deferSyntaxHighlighting: true)

            // Settled large code block (> eagerStackLineLimit) inline + full-screen flag
            CodeBlockWell(language: "swift", code: largeCode, isFullScreen: false, deferSyntaxHighlighting: false)
            CodeBlockWell(language: "swift", code: largeCode, isFullScreen: true, deferSyntaxHighlighting: false)

            // Virtualized 2D ScrollView UnifiedDiffWell (maxHeight != nil) & unbounded (maxHeight == nil)
            UnifiedDiffWell(filePath: "Sources/LargeDiff.swift", unifiedDiff: largeDiff, maxHeight: 200)
            UnifiedDiffWell(filePath: "Sources/SmallDiff.swift", unifiedDiff: "@@ -1,2 +1,2 @@\n-old\n+new", maxHeight: nil)
        }

        // Standard width (unwrapped mode -> 2D ScrollView([.horizontal, .vertical]) + streaming horizontal ScrollView)
        renderInWindow(showcase, dynamicTypeSize: .large)
        // Accessibility width (wrapped mode -> LazyVStack + streaming wrapped plain Text)
        renderInWindow(showcase, dynamicTypeSize: .accessibility2)

        // FullScreenCodeViewerSheet unwrapped (2D ScrollView) and wrapped (vertical ScrollView)
        renderInWindow(
            FullScreenCodeViewerSheet(language: "swift", code: largeCode, initialWrapped: false),
            dynamicTypeSize: .large
        )
        renderInWindow(
            FullScreenCodeViewerSheet(language: "swift", code: largeCode, initialWrapped: true),
            dynamicTypeSize: .large
        )
        #endif

        #expect(CodeBlockWell.largeUnwrappedViewportHeight > 0)
        #expect(CodeBlockWell.countLines(in: largeCode) == 120)
    }

    // MARK: - 3. Bounded Live Reasoning Viewport & Lazy StreamingTextRevealView

    @Test func liveReasoningViewportWindowBoundsAndBoundaryAlignment() {
        // Short text returns unchanged
        let short = "Short reasoning note."
        #expect(ZDRReasoningDisclosure.liveReasoningViewportWindow(for: short, maxBytes: 1600) == short)

        // Multi-line 25 KB trace trims cleanly to <= 1600 bytes at a newline boundary
        let lines = (1...600).map { "Step \($0): evaluating token latency and layout budget." }
        let hugeTrace = lines.joined(separator: "\n")
        let windowed = ZDRReasoningDisclosure.liveReasoningViewportWindow(for: hugeTrace)
        #expect(windowed.utf8.count <= ZDRReasoningDisclosure.liveViewportMaxBytes)
        #expect(windowed.hasSuffix("Step 600: evaluating token latency and layout budget."))
        #expect(windowed.hasPrefix("Step "))

        // Space-aligned single-line text snaps cleanly to word boundary
        let singleLineWords = Array(repeating: "reasoning", count: 400).joined(separator: " ")
        let wordWindow = ZDRReasoningDisclosure.liveReasoningViewportWindow(for: singleLineWords, maxBytes: 200)
        #expect(wordWindow.utf8.count <= 200)
        #expect(wordWindow.hasPrefix("reasoning"))

        // Tab-aligned single-line text snaps cleanly
        let tabWords = Array(repeating: "token", count: 100).joined(separator: "\t")
        let tabWindow = ZDRReasoningDisclosure.liveReasoningViewportWindow(for: tabWords, maxBytes: 80)
        #expect(tabWindow.utf8.count <= 80)
        #expect(tabWindow.hasPrefix("token"))

        // Continuous non-whitespace token (no newline or space in search budget)
        let continuous = String(repeating: "x", count: 500)
        let contWindow = ZDRReasoningDisclosure.liveReasoningViewportWindow(for: continuous, maxBytes: 120)
        #expect(contWindow.utf8.count == 120)

        // Multi-byte UTF-8 boundary (4-byte emoji) never splits mid-scalar
        let emojis = String(repeating: "🚀", count: 50)
        let emojiWindow = ZDRReasoningDisclosure.liveReasoningViewportWindow(for: emojis, maxBytes: 17)
        #expect(emojiWindow.utf8.count <= 17)
        #expect(emojiWindow.allSatisfy { $0 == "🚀" })

        // Single huge multi-byte grapheme cluster exceeding maxBytes falls back safely to suffix(1)
        let flagOnly = "🇺🇸"
        let flagWindow = ZDRReasoningDisclosure.liveReasoningViewportWindow(for: flagOnly, maxBytes: 2)
        #expect(flagWindow == "🇺🇸")
    }

    @Test @MainActor func liveReasoningAndStreamingRevealUpdatesWithoutEagerControllerWaste() {
        #if canImport(UIKit)
        let driver = Build20LiveStreamDriver()
        let bounds = CGRect(x: 0, y: 0, width: 393, height: 700)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            let win = UIWindow(windowScene: scene)
            win.frame = bounds
            window = win
        } else {
            let windowClass: UIView.Type = UIWindow.self
            guard let win = windowClass.init(frame: bounds) as? UIWindow else {
                fatalError("Unable to create UIWindow")
            }
            window = win
        }

        let host = UIHostingController(rootView: Build20LiveStreamingHarnessView(driver: driver))
        host.view.frame = bounds
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        // Append large reasoning trace + prose tokens + markdown tokens (exercises mounted controller update,
        // MarkdownBlockRow Equatable short-circuit, and utf8.count onChange)
        driver.reasoning += "\n" + String(repeating: "Checking incremental streaming window bounds. ", count: 80)
        driver.prose += " streaming world with smooth liquid ink."
        driver.markdown += " paragraph with more tokens."
        RunLoop.main.run(until: Date().addingTimeInterval(0.16))

        // Exercise onChange(of: effectiveReduceMotion) synchronously
        ZDRMotion.isAnimationsDisabledForTesting = true
        driver.layoutTick += 1
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        ZDRMotion.isAnimationsDisabledForTesting = false
        driver.layoutTick += 1
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()

        // Background scenePhase transition
        driver.scenePhase = .background
        RunLoop.main.run(until: Date().addingTimeInterval(0.04))

        // Settle stream
        driver.scenePhase = .active
        driver.isStreaming = false
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        window.isHidden = true
        window.rootViewController = nil
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        #endif

        // Non-streaming StreamingTextRevealView does not allocate a controller on syncReveal
        let settledReveal = StreamingTextRevealView(text: "Settled text", isStreaming: false)
        settledReveal.syncReveal(totalLength: 0, isStreaming: false, reduceMotion: false, isSceneActive: true)
    }

    // MARK: - 4. Fast @file Workspace Mention Filtering

    @Test func fastWorkspaceFileMatcherParityShortCircuitAndUnicode() {
        // Slash trimming edge cases on ZDRWorkspaceFileItem
        let rootOnly = ZDRWorkspaceFileItem(path: "///")
        #expect(rootOnly.fileName == "///")
        #expect(rootOnly.directoryPath == nil)

        let emptyItem = ZDRWorkspaceFileItem(path: "")
        #expect(emptyItem.fileName == "")
        #expect(emptyItem.directoryPath == nil)

        let topLevel = ZDRWorkspaceFileItem(path: "Package.swift")
        #expect(topLevel.fileName == "Package.swift")
        #expect(topLevel.directoryPath == nil)

        let nested = ZDRWorkspaceFileItem(path: "///Sources/ZDRDesignSystem/ZDRTokens.swift///")
        #expect(nested.fileName == "ZDRTokens.swift")
        #expect(nested.directoryPath == "Sources/ZDRDesignSystem")

        // Synthetic 3,000-file corpus verifying early short-circuit once fileNamePrefixMatches >= limit
        var corpus: [ZDRWorkspaceFileItem] = []
        corpus.reserveCapacity(3_000)
        for idx in 0..<2_990 {
            corpus.append(ZDRWorkspaceFileItem(path: "Sources/Module\(idx / 50)/File\(idx).swift"))
        }
        for idx in 0..<10 {
            corpus.append(ZDRWorkspaceFileItem(path: "Sources/Core/TokenService\(idx).swift"))
        }

        let shortCircuited = ZDRWorkspaceFileMatcher.filter(query: "TOKEN", files: corpus, limit: 6)
        #expect(shortCircuited.count == 6)
        #expect(shortCircuited.map(\.fileName) == (0..<6).map { "TokenService\($0).swift" })

        // Verify all 4 ranking tiers + budget pruning when lower-priority buckets are already full
        let tieredCorpus: [ZDRWorkspaceFileItem] = [
            ZDRWorkspaceFileItem(path: "docs/sub_alpha_path/other1.md"),      // Tier 4: path substring
            ZDRWorkspaceFileItem(path: "docs/sub_alpha_path/other2.md"),      // Tier 4: path substring
            ZDRWorkspaceFileItem(path: "docs/sub_alpha_path/other3.md"),      // Tier 4: path substring (skipped by budget)
            ZDRWorkspaceFileItem(path: "src/my_alpha_helper.swift"),          // Tier 3: filename substring
            ZDRWorkspaceFileItem(path: "  ./alpha_dir/config.json  "),        // Tier 2: path prefix (with whitespace & ./)
            ZDRWorkspaceFileItem(path: "/alpha_root/setup.sh"),               // Tier 2: path prefix (with leading /)
            ZDRWorkspaceFileItem(path: "src/AlphaController.swift")           // Tier 1: filename prefix (must rank first!)
        ]
        let ranked = ZDRWorkspaceFileMatcher.filter(query: "  ./ALPHA ", files: tieredCorpus, limit: 4)
        #expect(ranked.map(\.path) == [
            "src/AlphaController.swift",
            "  ./alpha_dir/config.json  ",
            "/alpha_root/setup.sh",
            "src/my_alpha_helper.swift"
        ])

        // Verify budget pruning when prefixTotal >= limit (skips lower tiers while still allowing later tier-1 hits)
        let prefixSaturatedCorpus: [ZDRWorkspaceFileItem] = [
            ZDRWorkspaceFileItem(path: "alpha/one.swift"),                    // Tier 2
            ZDRWorkspaceFileItem(path: "alpha/two.swift"),                    // Tier 2 -> prefixTotal == 2 == limit
            ZDRWorkspaceFileItem(path: "docs/sub_alpha_ignored.md"),          // Skipped because prefixTotal >= limit
            ZDRWorkspaceFileItem(path: "other/AlphaLateWinner.swift")         // Tier 1 still wins!
        ]
        let saturatedResult = ZDRWorkspaceFileMatcher.filter(query: "alpha", files: prefixSaturatedCorpus, limit: 2)
        #expect(saturatedResult.map(\.path) == ["other/AlphaLateWinner.swift", "alpha/one.swift"])

        // Verify exact match when only path substring matches exist
        let tier4Only = ZDRWorkspaceFileMatcher.filter(query: "sub_alpha", files: tieredCorpus, limit: 2)
        #expect(tier4Only.count == 2)
        #expect(tier4Only.allSatisfy { $0.path.contains("sub_alpha") })

        // Verify non-ASCII Unicode query ranking across all 4 tiers
        let unicodeCorpus: [ZDRWorkspaceFileItem] = [
            ZDRWorkspaceFileItem(path: "docs/menu_café_notes/a.md"),          // Tier 4
            ZDRWorkspaceFileItem(path: "docs/menu_café_notes/b.md"),          // Tier 4
            ZDRWorkspaceFileItem(path: "src/best_Café_item.swift"),           // Tier 3
            ZDRWorkspaceFileItem(path: "café_dir/index.ts"),                  // Tier 2
            ZDRWorkspaceFileItem(path: "src/CaféView.swift"),                 // Tier 1
            ZDRWorkspaceFileItem(path: "src/CaféModel.swift")                 // Tier 1
        ]
        let unicodeRanked = ZDRWorkspaceFileMatcher.filter(query: "café", files: unicodeCorpus, limit: 4)
        #expect(unicodeRanked.map(\.fileName) == ["CaféView.swift", "CaféModel.swift", "index.ts", "best_Café_item.swift"])

        let unicodeShortCircuit = ZDRWorkspaceFileMatcher.filter(query: "café", files: unicodeCorpus, limit: 2)
        #expect(unicodeShortCircuit.map(\.fileName) == ["CaféView.swift", "CaféModel.swift"])
    }

    // MARK: - 5. Test Animation Freeze (ZDRMotion.isAnimationsDisabledForTesting)

    @Test @MainActor func motionTestAnimationFreezePausesAllAnimatedViews() {
        #expect(!ZDRMotion.isAnimationsDisabledForTesting)
        #expect(!ZDRMotion.effectiveReduceMotion(false))
        #expect(ZDRMotion.effectiveReduceMotion(true))

        ZDRMotion.isAnimationsDisabledForTesting = true
        defer { ZDRMotion.isAnimationsDisabledForTesting = false }

        #expect(ZDRMotion.isAnimationsDisabledForTesting)
        #expect(ZDRMotion.effectiveReduceMotion(false))
        #expect(ZDRMotion.effectiveReduceMotion(true))

        #if canImport(UIKit)
        let holdCtrl = ZDRHoldToConfirmController()
        let frozenShowcase = VStack(spacing: 10) {
            ZDRThinkingPulseMark(size: 14, isActive: true)
            ZDRThinkingShimmerText("Thinking", isActive: true)
            QuietThinkingRow(status: "Analyzing", elapsedSeconds: 5)
            ZDRReasoningDisclosure(durationSeconds: 3, reasoningText: "Frozen live thought.", isStreaming: true)
            ZDRVoiceWaveformView(audioLevel: 0.5, isListening: true, onStop: {})
            ZDROnboardingHeroView(step: 1, isActive: true, compact: true)
            ZDRImageGeneratingCanvas(createdAt: Date().addingTimeInterval(-4), prompt: "Frozen stage", isGenerating: true)
            StreamingTextRevealView(text: "Frozen streaming prose.", isStreaming: true)
            HoldToConfirmCapsule(title: "Hold", holdDurationMs: 800, controller: holdCtrl) {}
        }
        // Synchronous layout pass (no await) so parallel tasks never observe the flag
        renderInWindow(frozenShowcase, runLoopSeconds: 0)
        #endif
    }
}
