import CoreGraphics
import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import ZDRDesignSystem

@Suite("Build 13 Cloud Sandbox Controls & Perf Overhaul", .serialized)
struct Build13DesignSystemPerfTests {
    #if canImport(UIKit)
    private func makePNGData(color: UIColor = .systemIndigo, size: CGSize) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let img = renderer.image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
        return img.pngData() ?? Data()
    }
    #endif

    // MARK: - 1. ZDRCloudSandboxState Full Backend Coverage

    @Test func cloudSandboxStateCoversAllThirteenBackendStatesAndAliases() {
        let cases: [(raw: String, expected: ZDRCloudSandboxState, label: String, transitioning: Bool, tone: ZDRStatusTone, action: String?)] = [
            ("creating", .creating, "Creating", true, .neutral, nil),
            ("provisioning", .creating, "Creating", true, .neutral, nil),
            ("starting", .starting, "Starting", true, .neutral, nil),
            ("running", .running, "Running", false, .positive, "Suspend"),
            ("suspending", .suspending, "Suspending", true, .neutral, nil),
            ("suspended", .suspended, "Suspended", false, .warning, "Resume"),
            ("resuming", .resuming, "Resuming", true, .neutral, nil),
            ("stopping", .stopping, "Stopping", true, .neutral, nil),
            ("stopped", .stopped, "Stopped", false, .neutral, "Start"),
            ("deleted", .stopped, "Stopped", false, .neutral, "Start"),
            ("snapshotting", .snapshotting, "Snapshotting", true, .neutral, nil),
            ("forking", .forking, "Forking", true, .neutral, nil),
            ("resizing", .resizing, "Resizing", true, .neutral, nil),
            ("deleting", .deleting, "Deleting", true, .neutral, nil),
            ("failed", .failed(nil), "Failed", false, .danger, "Start"),
            ("error", .failed(nil), "Failed", false, .danger, "Start"),
            ("  RUNNING \n", .running, "Running", false, .positive, "Suspend"),
            ("unknown-future-state", .stopped, "Stopped", false, .neutral, "Start")
        ]

        for entry in cases {
            let parsed = ZDRCloudSandboxState(rawState: entry.raw)
            #expect(parsed == entry.expected)
            #expect(parsed.statusLabel == entry.label)
            #expect(parsed.displayLabel == entry.label)
            #expect(parsed.isTransitioning == entry.transitioning)
            #expect(parsed.badgeTone == entry.tone)
            #expect(parsed.tone == entry.tone)
            #expect(parsed.lifecycleActionLabel == entry.action)
            _ = parsed.badgeTint
            #expect(!parsed.statusSymbol.isEmpty)
        }

        let failedWithMsg = ZDRCloudSandboxState(rawState: "failed", errorMessage: "Disk full")
        #expect(failedWithMsg == .failed("Disk full"))
        #expect(failedWithMsg.statusLabel == "Failed")
        #expect(failedWithMsg.lifecycleActionSymbol == "arrow.clockwise")
    }

    // MARK: - 2. ZDRDecodedImageCache Bucketed Sync/Async Downsampling & Burn Safety

    @Test func decodedImageCacheFastFingerprintAndBucketedDownsampling() async {
        // O(1) fast fingerprint determinism across empty, small (<=1 KiB), and large (>1 KiB) buffers
        let fpEmpty = ZDRDecodedImageCache.fastFingerprint(for: Data())
        #expect(fpEmpty == ZDRDecodedImageCache.fastFingerprint(for: Data()))

        let smallA = Data(repeating: 0x11, count: 512)
        var smallB = smallA
        smallB[250] = 0x22
        #expect(ZDRDecodedImageCache.fastFingerprint(for: smallA) == ZDRDecodedImageCache.fastFingerprint(for: smallA))
        #expect(ZDRDecodedImageCache.fastFingerprint(for: smallA) != ZDRDecodedImageCache.fastFingerprint(for: smallB))

        // Large buffer (> 1 KiB): changes in header, midpoint, tail, or byte count change fingerprint
        let largeBase = Data(repeating: 0x41, count: 4096)
        var diffHeader = largeBase
        diffHeader[12] = 0x99
        var diffMid = largeBase
        diffMid[2048] = 0x99
        var diffTail = largeBase
        diffTail[4080] = 0x99
        var diffLen = largeBase
        diffLen.append(0x41)

        let baseFP = ZDRDecodedImageCache.fastFingerprint(for: largeBase)
        #expect(baseFP != ZDRDecodedImageCache.fastFingerprint(for: diffHeader))
        #expect(baseFP != ZDRDecodedImageCache.fastFingerprint(for: diffMid))
        #expect(baseFP != ZDRDecodedImageCache.fastFingerprint(for: diffTail))
        #expect(baseFP != ZDRDecodedImageCache.fastFingerprint(for: diffLen))

        #if canImport(UIKit)
        let cache = ZDRDecodedImageCache(countLimit: 16, totalCostLimitBytes: 16 * 1024 * 1024)
        let largePNG = makePNGData(color: .systemIndigo, size: CGSize(width: 1200, height: 900))
        let altPNG = makePNGData(color: .systemOrange, size: CGSize(width: 800, height: 800))

        // Empty & invalid data return nil cleanly
        #expect(cache.image(forKey: "img-empty", data: Data(), bucket: .thumb144) == nil)
        #expect(cache.image(forKey: "img-bad", data: Data([0x01, 0x02, 0x03]), bucket: .thumb144) == nil)
        #expect(await cache.loadImageAsync(forKey: "img-empty", data: Data(), bucket: .card768) == nil)
        #expect(await cache.loadImageAsync(forKey: "img-bad", data: Data([0x01, 0x02, 0x03]), bucket: .card768) == nil)
        #expect(cache.cachedImage(forKey: "", bucket: .thumb144) == nil)
        #expect(!cache.containsDecodedImage(forKey: "", bucket: .thumb144))

        // Sync bucketed downsampling: thumb144 <= 144px, card768 <= 768px, full == 1200px
        let thumb = cache.image(forKey: "photo-1", data: largePNG, bucket: .thumb144)
        let card = cache.image(forKey: "photo-1", data: largePNG, bucket: .card768)
        let full = cache.image(forKey: "photo-1", data: largePNG, bucket: .full)

        #expect(thumb != nil)
        #expect(card != nil)
        #expect(full != nil)
        if let thumbCG = thumb?.cgImage {
            #expect(max(thumbCG.width, thumbCG.height) <= 144)
        }
        if let cardCG = card?.cgImage {
            #expect(max(cardCG.width, cardCG.height) <= 768)
            #expect(max(cardCG.width, cardCG.height) > 144)
        }
        if let fullCG = full?.cgImage {
            #expect(fullCG.width == 1200 && fullCG.height == 900)
        }

        // O(1) cache hits return exact same UIImage reference
        #expect(cache.image(forKey: "photo-1", data: largePNG, bucket: .thumb144) === thumb)
        #expect(cache.cachedImage(forKey: "photo-1", bucket: .thumb144) === thumb)
        #expect(cache.containsDecodedImage(forKey: "photo-1", bucket: .thumb144))

        // Regenerating image under the same ID with new bytes replaces stale cached image
        let replaced = cache.image(forKey: "photo-1", data: altPNG, bucket: .thumb144)
        #expect(replaced != nil)
        #expect(replaced !== thumb)

        // Async off-MainActor decode + prepareForDisplay + immediate cache hit
        let asyncImg1 = await cache.loadImageAsync(forKey: "gen-async-1", data: largePNG, bucket: .card768)
        #expect(asyncImg1 != nil)
        if let asyncCG = asyncImg1?.cgImage {
            #expect(max(asyncCG.width, asyncCG.height) <= 768)
        }
        let asyncImg2 = await cache.loadImageAsync(forKey: "gen-async-1", data: largePNG, bucket: .card768)
        #expect(asyncImg2 === asyncImg1)

        // Anonymous Data lookup (legacy API) uses fast fingerprint + bucket check
        let anonFull = cache.image(for: altPNG)
        #expect(anonFull != nil)
        #expect(cache.image(for: altPNG) === anonFull)
        #expect(cache.containsDecodedImage(for: altPNG, bucket: .full))
        #expect(cache.containsDecodedImage(for: altPNG))

        // Burn immediately wipes all keys & buckets
        #expect(ZDRDecodedImageCache.estimatedBitmapCost(for: UIImage(), fallbackByteCount: 64) >= 64)
        cache.clearAll()
        #expect(cache.cachedImage(forKey: "photo-1", bucket: .thumb144) == nil)
        #expect(!cache.containsDecodedImage(forKey: "gen-async-1", bucket: .card768))
        #expect(!cache.containsDecodedImage(for: altPNG))
        #endif
    }

    // MARK: - 3. ZDRTextCacheKey, EditorialMarkdownView Equatable & Streaming Cache

    @Test @MainActor func textCacheKeyAndEditorialMarkdownEquatableBehavior() {
        let keyA1 = ZDRTextCacheKey(text: "Hello **world**", variant: 1, secondaryTag: "prose")
        let keyA2 = ZDRTextCacheKey(text: "Hello **world**", variant: 1, secondaryTag: "prose")
        let keyDiffVariant = ZDRTextCacheKey(text: "Hello **world**", variant: 2, secondaryTag: "prose")
        let keyDiffTag = ZDRTextCacheKey(text: "Hello **world**", variant: 1, secondaryTag: "heading1")
        let keyDiffText = ZDRTextCacheKey(text: "Hello **zdr**", variant: 1, secondaryTag: "prose")

        #expect(keyA1.isEqual(keyA1))
        #expect(keyA1.isEqual(keyA2))
        #expect(keyA1.hash == keyA2.hash)
        #expect(!keyA1.isEqual(keyDiffVariant))
        #expect(!keyA1.isEqual(keyDiffTag))
        #expect(!keyA1.isEqual(keyDiffText))
        #expect(!keyA1.isEqual("not-a-key"))
        #expect(!keyA1.isEqual(nil))

        let view1 = EditorialMarkdownView(markdown: "# Title", isStreaming: false, onCopyCode: { _ in })
        let view2 = EditorialMarkdownView(markdown: "# Title", isStreaming: false, onCopyCode: nil)
        let viewStreaming = EditorialMarkdownView(markdown: "# Title", isStreaming: true)
        let viewDifferent = EditorialMarkdownView(markdown: "# Other", isStreaming: false)

        #expect(view1 == view2)
        #expect(view1 != viewStreaming)
        #expect(view1 != viewDifferent)
    }

    @Test func streamingMarkdownSplitAndNonEvictingCacheParity() {
        // Empty & single paragraph
        #expect(EditorialMarkdownParser.splitForStreaming("") == StreamingMarkdownSplit(settledPrefix: "", activeTail: "", hasOpenCodeFence: false))
        let single = EditorialMarkdownParser.splitForStreaming("Hello world")
        #expect(single.settledPrefix.isEmpty)
        #expect(single.activeTail == "Hello world")
        #expect(!single.hasOpenCodeFence)

        // CRLF boundary
        let crlf = EditorialMarkdownParser.splitForStreaming("First para\r\n\r\nSecond para")
        #expect(crlf.settledPrefix == "First para\r\n\r\n")
        #expect(crlf.activeTail == "Second para")
        #expect(!crlf.hasOpenCodeFence)

        // Open code fence with internal blank lines does NOT split inside the fence
        let openFenceDoc = "Intro text.\n\n```swift\nlet a = 1\n\nlet b = 2"
        let openSplit = EditorialMarkdownParser.splitForStreaming(openFenceDoc)
        #expect(openSplit.settledPrefix == "Intro text.\n\n")
        #expect(openSplit.activeTail == "```swift\nlet a = 1\n\nlet b = 2")
        #expect(openSplit.hasOpenCodeFence)

        // Closed code fence sets hasOpenCodeFence == false immediately
        let closedFenceDoc = "Intro text.\n\n```swift\nlet a = 1\n\nlet b = 2\n```"
        let closedSplit = EditorialMarkdownParser.splitForStreaming(closedFenceDoc)
        #expect(closedSplit.settledPrefix == "Intro text.\n\n")
        #expect(!closedSplit.hasOpenCodeFence)

        // Multi-line display math with internal blank lines stays unified
        let openMathDoc = "Formula:\n\n$$\nE = mc^2\n\nF = ma\n$$\n\nAfter"
        let mathSplit = EditorialMarkdownParser.splitForStreaming(openMathDoc)
        #expect(mathSplit.settledPrefix == "Formula:\n\n$$\nE = mc^2\n\nF = ma\n$$\n\n")
        #expect(mathSplit.activeTail == "After")
        #expect(!mathSplit.hasOpenCodeFence)

        let bracketMathDoc = "Bracket:\n\n\\[\na + b\n\nc + d\n\\]\n\nDone"
        let bracketSplit = EditorialMarkdownParser.splitForStreaming(bracketMathDoc)
        #expect(bracketSplit.activeTail == "Done")
        #expect(!bracketSplit.hasOpenCodeFence)

        // Exact block-for-block parity across incremental streaming prefixes
        let fullDoc = """
        # Architecture Overview

        First settled paragraph with **bold** and `inline`.

        - Item one
        - Item two

        > Editorial blockquote note

        | Metric | Value |
        | --- | ---: |
        | Latency | 8ms |

        ```swift
        func greet(_ name: String) -> String {
            // Comment inside code

            return "Hello \\(name)"
        }
        ```

        Final summary line.
        """

        let cache = ZDRMarkdownCache(countLimit: 4, totalCostLimit: 256 * 1024)
        // Seed settled historical messages in shared cache
        let hist1 = "Historical message 1"
        let hist2 = "Historical message 2"
        let histInline = "Historical **inline** snippet"
        _ = cache.blocks(for: hist1)
        _ = cache.blocks(for: hist2)
        _ = cache.inlineAttributed(histInline, baseFontKey: "prose")
        #expect(cache.cachedBlocks(for: hist1) != nil)
        #expect(cache.cachedBlocks(for: hist2) != nil)
        #expect(cache.cachedInlineAttributed(histInline, baseFontKey: "prose") != nil)

        // Stream 30+ progressive snapshots through streamingBlocks + volatile inline
        #expect(cache.streamingBlocks(for: "").blocks.isEmpty)
        let chars = Array(fullDoc)
        let step = max(1, chars.count / 32)
        for endCount in stride(from: step, through: chars.count, by: step) {
            let prefix = String(chars[0..<endCount])
            let streamed = cache.streamingBlocks(for: prefix)
            let direct = EditorialMarkdownParser.parse(prefix)
            #expect(streamed.blocks == direct)
            // Repeat exact prefix hits volatile fast path
            #expect(cache.streamingBlocks(for: prefix).blocks == direct)
            // Streaming prefix MUST NOT pollute shared blockCache
            #expect(cache.cachedBlocks(for: prefix) == nil)
            // Transient streaming inline MUST NOT pollute shared inlineCache
            _ = cache.inlineAttributed(prefix, baseFontKey: "prose", cacheResult: false)
            _ = cache.inlineAttributed(prefix, baseFontKey: "prose", cacheResult: false)
            #expect(cache.cachedInlineAttributed(prefix, baseFontKey: "prose") == nil)
        }

        // Settled historical messages were NEVER evicted by streaming!
        #expect(cache.cachedBlocks(for: hist1) != nil)
        #expect(cache.cachedBlocks(for: hist2) != nil)
        #expect(cache.cachedInlineAttributed(histInline, baseFontKey: "prose") != nil)
        #expect(cache.hasVolatileStreamingState)

        // Oversized streaming fallback stays in volatile slot without polluting blockCache
        let oversized = String(repeating: "word ", count: 25_000)
        let bigStreamed = cache.streamingBlocks(for: oversized)
        #expect(!bigStreamed.blocks.isEmpty)
        #expect(!bigStreamed.hasOpenCodeFence)
        #expect(cache.cachedBlocks(for: oversized) == nil)

        // Burn wipes volatile streaming slots and all NSCaches cleanly
        cache.clearAll()
        #expect(!cache.hasVolatileStreamingState)
        #expect(cache.cachedBlocks(for: hist1) == nil)
        #expect(cache.cachedInlineAttributed(histInline, baseFontKey: "prose") == nil)
    }

    // MARK: - 4. Single-Pass Syntax Highlighter, Plain Lines, Diff Cache & Math Helpers

    @Test func syntaxHighlighterSinglePassParityAndDiffCaching() {
        let swiftSample = """
        @MainActor
        struct Service {
            // Leading comment
            let timeout = 0x2A
            let text = "hello"
            func run() { print(text) }
        }
        """
        let highlighted = CodeSyntaxHighlighter.highlight(code: swiftSample, language: "swift")
        #expect(String(highlighted.characters) == swiftSample)
        let coloredRuns = highlighted.runs.compactMap(\.foregroundColor)
        #expect(coloredRuns.contains(ZDRColor.codeAttribute))
        #expect(coloredRuns.contains(ZDRColor.codeKeyword))
        #expect(coloredRuns.contains(ZDRColor.codeType))
        #expect(coloredRuns.contains(ZDRColor.codeComment))
        #expect(coloredRuns.contains(ZDRColor.codeNumber))
        #expect(coloredRuns.contains(ZDRColor.codeString))
        #expect(coloredRuns.contains(ZDRColor.codeFunction))

        let plain = CodeSyntaxHighlighter.plainLines(code: swiftSample)
        #expect(plain.count == CodeBlockWell.countLines(in: swiftSample))
        #expect(plain.map { String($0.characters) }.joined(separator: "\n") == swiftSample)

        let html = "<!-- note --><section class=\"hero\" data-id='1'>Body</section>"
        let htmlHi = CodeSyntaxHighlighter.highlight(code: html, language: "html")
        #expect(String(htmlHi.characters) == html)
        #expect(htmlHi.runs.compactMap(\.foregroundColor).contains(ZDRColor.codeComment))
        #expect(htmlHi.runs.compactMap(\.foregroundColor).contains(ZDRColor.codeKeyword))
        #expect(htmlHi.runs.compactMap(\.foregroundColor).contains(ZDRColor.codeAttribute))
        #expect(htmlHi.runs.compactMap(\.foregroundColor).contains(ZDRColor.codeString))

        let css = "/* theme */ @layer base { .box { color: #141416; width: calc(100% - 8px); font: \"SF\"; } }"
        let cssHi = CodeSyntaxHighlighter.highlight(code: css, language: "css")
        #expect(String(cssHi.characters) == css)
        #expect(cssHi.runs.compactMap(\.foregroundColor).contains(ZDRColor.codeComment))
        #expect(cssHi.runs.compactMap(\.foregroundColor).contains(ZDRColor.codeAttribute))
        #expect(cssHi.runs.compactMap(\.foregroundColor).contains(ZDRColor.codeType))
        #expect(cssHi.runs.compactMap(\.foregroundColor).contains(ZDRColor.codeNumber))
        #expect(cssHi.runs.compactMap(\.foregroundColor).contains(ZDRColor.codeFunction))
        #expect(cssHi.runs.compactMap(\.foregroundColor).contains(ZDRColor.codeString))

        // Diff caching in ZDRMarkdownCache
        let cache = ZDRMarkdownCache(countLimit: 16)
        #expect(cache.parsedDiff(for: "").lines.isEmpty)
        #expect(cache.cachedParsedDiff(for: "") == nil)

        let sampleDiff = """
        --- a/App.swift
        +++ b/App.swift
        @@ -1,3 +1,4 @@
         let a = 1
        -let b = 2
        +let b = 3
        +let c = 4
        """
        #expect(cache.cachedParsedDiff(for: sampleDiff) == nil)
        let parsed1 = cache.parsedDiff(for: sampleDiff)
        let parsed2 = cache.parsedDiff(for: sampleDiff)
        #expect(parsed1 == parsed2)
        #expect(parsed1.addedCount == 2)
        #expect(parsed1.removedCount == 1)
        #expect(cache.cachedParsedDiff(for: sampleDiff) == parsed1)

        // Oversized diff bypasses cache without crashing
        let hugeDiff = String(repeating: "+line\n", count: 20_000)
        #expect(cache.parsedDiff(for: hugeDiff).addedCount == 20_000)
        #expect(cache.cachedParsedDiff(for: hugeDiff) == nil)

        cache.clearAll()
        #expect(cache.cachedParsedDiff(for: sampleDiff) == nil)
    }

    @Test @MainActor func latticeBucketingReasoningWordCountAndConditionalBlurMath() {
        // 3-bucket lattice grouping preserves all 225 dots and orders bucket opacities
        #expect(abs(ZDRImageLatticeMath.latticeFrameInterval - (1.0 / 60.0)) < 1e-9)

        let emptyBuckets = ZDRImageLatticeMath.bucketDots([])
        #expect(emptyBuckets.lowRects.isEmpty && emptyBuckets.midRects.isEmpty && emptyBuckets.highRects.isEmpty)

        let uniform = [
            ZDRImageLatticeDot(x: 10, y: 10, radius: 2, opacity: 0.25),
            ZDRImageLatticeDot(x: 20, y: 20, radius: 2, opacity: 0.25)
        ]
        let uniformBuckets = ZDRImageLatticeMath.bucketDots(uniform)
        #expect(uniformBuckets.midRects.count == 2)
        #expect(abs(uniformBuckets.midOpacity - 0.25) < 1e-9)

        let fullDots = ZDRImageLatticeMath.computeDots(
            size: CGSize(width: 300, height: 300),
            time: 1.25,
            isDark: true,
            reduceMotion: false
        )
        #expect(fullDots.count == 225)
        let buckets = ZDRImageLatticeMath.bucketDots(fullDots)
        #expect(buckets.lowRects.count + buckets.midRects.count + buckets.highRects.count == 225)
        #expect(!buckets.lowRects.isEmpty)
        #expect(!buckets.midRects.isEmpty)
        #expect(!buckets.highRects.isEmpty)
        #expect(buckets.lowOpacity < buckets.midOpacity)
        #expect(buckets.midOpacity < buckets.highOpacity)

        // Precomputed reasoning word count avoids splitting when provided
        let precomputed = ZDRReasoningDisclosure(
            durationSeconds: 4,
            reasoningText: "only two",
            reasoningWordCount: 42
        )
        #expect(precomputed.wordCount == 42)
        let negativeClamped = ZDRReasoningDisclosure(
            reasoningText: "ignored",
            reasoningWordCount: -5
        )
        #expect(negativeClamped.wordCount == 0)
        let fallbackSplit = ZDRReasoningDisclosure(reasoningText: "one two three")
        #expect(fallbackSplit.wordCount == 3)

        // Conditional blur threshold
        #expect(!ZDRLaunchRevealMath.shouldApplyBlur(radius: 0))
        #expect(!ZDRLaunchRevealMath.shouldApplyBlur(radius: 0.01))
        #expect(ZDRLaunchRevealMath.shouldApplyBlur(radius: 0.02))
        #expect(ZDRLaunchRevealMath.shouldApplyBlur(radius: 22.0))
    }

    // MARK: - 5. Live UIWindow Rendering Across Themes, AX2 & Background scenePhase

    #if canImport(UIKit)
    @Test @MainActor func renderBuild13UpgradedSurfacesAcrossActiveAndBackgroundPhases() async {
        let bounds = CGRect(x: 0, y: 0, width: 393, height: 852)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
            window.frame = bounds
        } else {
            let windowClass: UIView.Type = UIWindow.self
            guard let fallback = windowClass.init(frame: bounds) as? UIWindow else {
                Issue.record("Unable to create UIWindow for Build 13 rendering")
                return
            }
            window = fallback
        }
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        ZDRDecodedImageCache.shared.clearAll()
        ZDRMarkdownCache.shared.clearAll()

        let samplePNG = makePNGData(color: .systemMint, size: CGSize(width: 256, height: 256))
        let shortCode = "let a = 1\nlet b = 2"
        let longCode = (1...45).map { "let value\($0) = \($0) * 2 // line \($0)" }.joined(separator: "\n")
        let streamingOpenFence = "Checking implementation:\n\n```swift\nlet live = 42\nfunc run() {"
        let sampleDiff = """
        --- a/Perf.swift
        +++ b/Perf.swift
        @@ -1,2 +1,4 @@
         let fast = true
        -let slow = true
        +let cached = true
        +let lazyStack = true
        """

        let allSandboxStates: [ZDRCloudSandboxState] = [
            .creating, .starting, .running, .suspending, .suspended, .resuming,
            .stopping, .stopped, .snapshotting, .forking, .resizing, .deleting, .failed("Timeout")
        ]

        let showcase = ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Full Cloud Sandbox control bar variants (Manage chip, Suspend+Stop menu, Resume, Start, ProgressView, 2-row agent controls)
                ZDRAgentControlBar(
                    context: .cloudSandbox(name: "dev-box-eu", state: .running),
                    executionMode: .build,
                    permissionMode: .workspaceWrite,
                    changedFilesCount: 3,
                    onSelectExecutionMode: { _ in },
                    onSelectPermissionMode: { _ in },
                    onTapChanges: {},
                    onPrimaryAction: {},
                    onSecondaryStopAction: {},
                    onManageSandbox: {}
                )
                ZDRAgentControlBar(
                    context: .cloudSandbox(name: "", state: .suspended),
                    executionMode: .plan,
                    permissionMode: .readOnly,
                    onSelectExecutionMode: { _ in },
                    onSelectPermissionMode: { _ in },
                    onPrimaryAction: {},
                    onManageSandbox: {}
                )
                ZDRAgentControlBar(
                    context: .cloudSandbox(name: "box-1", state: .stopped),
                    onPrimaryAction: {},
                    onManageSandbox: {}
                )
                ZDRAgentControlBar(
                    context: .cloudSandbox(name: "box-1", state: .resuming),
                    onPrimaryAction: {},
                    onManageSandbox: {}
                )

                // Stable-ID bucketed images (.thumb144 & .card768) + conditional blur
                ZDRUserMessageBubble(
                    text: "Inspect screenshot",
                    photoDataList: [samplePNG],
                    photoIDs: ["user-photo-1"],
                    isHighlighted: false
                )
                ZDRGeneratedImageCard(
                    imageID: "gen-card-1",
                    prompt: "Architectural monochrome study",
                    styleLabel: "Illustration",
                    pngData: samplePNG,
                    isGenerating: false,
                    createdAt: Date().addingTimeInterval(-30)
                )
                ZDRGeneratedImageCard(
                    imageID: "gen-card-fresh",
                    prompt: "Freshly finished reveal",
                    styleLabel: "Illustration",
                    pngData: samplePNG,
                    isGenerating: false,
                    createdAt: Date()
                )
                ZDRImageGeneratingCanvas(
                    createdAt: Date().addingTimeInterval(-3),
                    prompt: "Generating monochrome lattice",
                    styleLabel: "Minimal",
                    isGenerating: true
                )

                // Streaming markdown with open code fence + settled markdown + short (<4) & large (>40) code blocks
                EditorialMarkdownView(markdown: streamingOpenFence, isStreaming: true)
                    .equatable()
                EditorialMarkdownView(markdown: "# Settled\n\nBody with `inline` code.", isStreaming: false)
                    .equatable()
                CodeBlockWell(language: "swift", code: shortCode, deferSyntaxHighlighting: false)
                CodeBlockWell(language: "swift", code: shortCode, deferSyntaxHighlighting: true)
                CodeBlockWell(language: "swift", code: longCode, deferSyntaxHighlighting: false)
                CodeBlockWell(language: "swift", code: longCode, deferSyntaxHighlighting: true)

                // Cached LazyVStack diff + precomputed word count reasoning box
                UnifiedDiffWell(filePath: "Perf.swift", unifiedDiff: sampleDiff, maxHeight: 180)
                UnifiedDiffWell(filePath: "Perf.swift", unifiedDiff: sampleDiff, maxHeight: nil)
                ZDRReasoningDisclosure(
                    durationSeconds: 3,
                    reasoningText: "Analyzing cache locality and frame budgets.",
                    reasoningWordCount: 6,
                    isStreaming: true
                )
                ZDRReasoningDisclosure(
                    durationSeconds: 3,
                    reasoningText: "Analyzing cache locality and frame budgets.",
                    reasoningWordCount: 6,
                    isStreaming: false,
                    initiallyExpanded: true
                )

                // scenePhase-aware animated components & Layer-1 HoldToConfirm + scaling micro badges
                ZDRMicroBadge("Healthy", systemImage: "heart.text.square", tone: .positive)
                HoldToConfirmCapsule(
                    title: "Hold to allow",
                    holdDurationMs: 900,
                    isDestructive: false,
                    systemImage: "checkmark",
                    useLayer1OpaqueSurface: true
                ) {}
                HoldToConfirmCapsule(
                    title: "Hold to delete",
                    holdDurationMs: 1400,
                    isDestructive: true,
                    systemImage: "trash",
                    useLayer1OpaqueSurface: true
                ) {}
                ZDRThinkingPulseMark(size: 14, isActive: true)
                ZDRThinkingShimmerText("Thinking", isActive: true)
                ZDRVoiceWaveformView(audioLevel: 0.65, isListening: true, onStop: {})
                ZDROnboardingHeroView(step: 1, isActive: true, compact: true)
                StreamingTextRevealView(text: "Live streaming text", isStreaming: true)
                Text("Revealed").zdrLaunchReveal(appeared: true, blurRadius: 0)
                Text("Hidden").zdrLaunchReveal(appeared: false, blurRadius: 6)
            }
            .padding()
        }

        let configs: [(ColorScheme, ColorSchemeContrast, DynamicTypeSize, ScenePhase)] = [
            (.dark, .standard, .large, .active),
            (.light, .standard, .large, .active),
            (.dark, .increased, .accessibility2, .active),
            (.dark, .standard, .large, .background)
        ]

        for (scheme, contrast, dt, phase) in configs {
            let wrapped = showcase
                .environment(\.colorScheme, scheme)
                .environment(\.dynamicTypeSize, dt)
                .environment(\.scenePhase, phase)
                .environment(\.zdrHapticsEnabled, false)
            let host = UIHostingController(rootView: wrapped)
            host.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
            if contrast == .increased {
                host.traitOverrides.accessibilityContrast = .high
            }
            window.rootViewController = host
            host.loadViewIfNeeded()
            host.view.frame = bounds
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(25))
            #expect(host.view.bounds.width > 0)
        }

        // Render every single one of the 13 Cloud Sandbox states in a compact pass
        let allStatesView = ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(allSandboxStates.enumerated()), id: \.offset) { _, st in
                    ZDRAgentControlBar(
                        context: .cloudSandbox(name: "box-1", state: st),
                        onPrimaryAction: {},
                        onManageSandbox: {}
                    )
                }
            }
            .padding()
        }
        .environment(\.colorScheme, .dark)
        .environment(\.zdrHapticsEnabled, false)
        let statesHost = UIHostingController(rootView: allStatesView)
        window.rootViewController = statesHost
        statesHost.loadViewIfNeeded()
        statesHost.view.frame = bounds
        statesHost.view.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(25))

        // Verify FullScreenCodeViewerSheet LazyVStack (unwrapped)
        let fullSheet = FullScreenCodeViewerSheet(language: "swift", code: longCode, initialWrapped: false)
            .environment(\.colorScheme, .dark)
            .environment(\.zdrHapticsEnabled, false)
        let sheetHost = UIHostingController(rootView: fullSheet)
        window.rootViewController = sheetHost
        sheetHost.loadViewIfNeeded()
        sheetHost.view.frame = bounds
        sheetHost.view.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(25))

        // Verify caches were populated by views
        #expect(ZDRDecodedImageCache.shared.containsDecodedImage(forKey: "user-photo-1", bucket: .thumb144))
        #expect(ZDRDecodedImageCache.shared.containsDecodedImage(forKey: "gen-card-1", bucket: .card768))
        #expect(ZDRMarkdownCache.shared.cachedParsedDiff(for: sampleDiff) != nil)
        // Open streaming code fence did NOT pollute shared blockCache
        #expect(ZDRMarkdownCache.shared.cachedBlocks(for: streamingOpenFence) == nil)

        // Clean Burn verification
        ZDRDecodedImageCache.shared.clearAll()
        ZDRMarkdownCache.shared.clearAll()
        #expect(!ZDRDecodedImageCache.shared.containsDecodedImage(forKey: "user-photo-1", bucket: .thumb144))
        #expect(!ZDRDecodedImageCache.shared.containsDecodedImage(forKey: "gen-card-1", bucket: .card768))
        #expect(ZDRMarkdownCache.shared.cachedParsedDiff(for: sampleDiff) == nil)
        #expect(!ZDRMarkdownCache.shared.hasVolatileStreamingState)
    }
    #endif

    // MARK: - 6. Build 13 Anti-Slop & Liquid Glass Layer Static Audit

    @Test func build13ModifiedDesignSystemFilesObeyStrictAntiSlopAndLayerRules() throws {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let dsRoot = packageRoot.appendingPathComponent("Sources/ZDRDesignSystem")

        let allModifiedFiles = [
            "ZDRAgentControlBar.swift",
            "ZDRDecodedImageCache.swift",
            "ZDREditorialMarkdown.swift",
            "ZDRComponents.swift",
            "ZDROnboardingComponents.swift",
            "ZDRImageCreationView.swift",
            "ZDRStreamingText.swift"
        ]

        let noGlassFiles: Set<String> = [
            "ZDRAgentControlBar.swift",
            "ZDREditorialMarkdown.swift",
            "ZDRComponents.swift"
        ]

        let globalForbidden = [
            "LinearGradient",
            "AngularGradient",
            "MeshGradient",
            "\u{2014}",
            "\u{2192}"
        ]

        for name in allModifiedFiles {
            let url = dsRoot.appendingPathComponent(name)
            let source = try String(contentsOf: url, encoding: .utf8)
            for token in globalForbidden {
                #expect(!source.contains(token), "Forbidden token '\(token)' found in \(name)")
            }
            if noGlassFiles.contains(name) {
                #expect(!source.contains(".glassEffect"), "Forbidden .glassEffect in Layer-1 file \(name)")
                #expect(!source.contains(".zdrGlassChrome"), "Forbidden .zdrGlassChrome in Layer-1 file \(name)")
            }
            for scalar in source.unicodeScalars {
                let isEmoji = scalar.properties.isEmojiPresentation || (0x1F300...0x1FAFF).contains(scalar.value)
                #expect(!isEmoji, "Forbidden emoji U+\(String(scalar.value, radix: 16)) found in \(name)")
            }
        }
    }
}
