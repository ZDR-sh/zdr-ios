import CoreGraphics
import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import ZDRDesignSystem

@Suite("ZDRDesignSystem Pure Logic & Math", .serialized)
struct DesignSystemLogicTests {
    @MainActor
    private func waitUntil(
        timeoutSeconds: TimeInterval = 1.5,
        pollMilliseconds: Int = 10,
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(pollMilliseconds))
        }
        return condition()
    }

    // MARK: - Module & Tokens

    @Test @MainActor func moduleVersionAndTokensResolveAcrossAllTraitCombinations() {
        #expect(ZDRDesignSystemModule.version == "0.1.0")
        #expect(ZDRSpacing.xxs == 4)
        #expect(ZDRSpacing.xs == 8)
        #expect(ZDRSpacing.sm == 12)
        #expect(ZDRSpacing.md == 16)
        #expect(ZDRSpacing.lg == 20)
        #expect(ZDRSpacing.xl == 24)
        #expect(ZDRSpacing.xxl == 32)
        #expect(ZDRSpacing.screenMargin == 16)
        #expect(ZDRSpacing.turnGap == 24)
        #expect(ZDRSpacing.proseMaxWidth == 640)
        #expect(ZDRSpacing.minTouchTarget == 44)

        #expect(ZDRRadius.chip == 10)
        #expect(ZDRRadius.tool == 14)
        #expect(ZDRRadius.card == 16)
        #expect(ZDRRadius.bubble == 18)
        #expect(ZDRRadius.sheetCard == 20)
        #expect(ZDRRadius.composer == 24)

        _ = ZDRMotion.snappy
        _ = ZDRMotion.smooth
        _ = ZDRMotion.morph
        _ = ZDRMotion.breathe
        _ = ZDRMotion.snappy(reduceMotion: true)
        _ = ZDRMotion.snappy(reduceMotion: false)
        _ = ZDRMotion.smooth(reduceMotion: true)
        _ = ZDRMotion.smooth(reduceMotion: false)
        _ = ZDRMotion.morph(reduceMotion: true)
        _ = ZDRMotion.morph(reduceMotion: false)

        _ = ZDRTypography.wordmarkLarge
        _ = ZDRTypography.wordmark
        _ = ZDRTypography.wordmarkCompact
        _ = ZDRTypography.sheetTitle
        _ = ZDRTypography.assistantHeading1
        _ = ZDRTypography.assistantHeading2
        _ = ZDRTypography.prose
        _ = ZDRTypography.userMessage
        _ = ZDRTypography.control
        _ = ZDRTypography.listTitle
        _ = ZDRTypography.metadata
        _ = ZDRTypography.micro
        _ = ZDRTypography.inlineCode
        _ = ZDRTypography.codeBlock
        _ = ZDRTypography.verificationCode

        var env = EnvironmentValues()
        #expect(env.zdrHapticsEnabled == true)
        env.zdrHapticsEnabled = false
        #expect(env.zdrHapticsEnabled == false)

        let allColors: [Color] = [
            ZDRColor.canvas,
            ZDRColor.rail,
            ZDRColor.surface,
            ZDRColor.surfaceElevated,
            ZDRColor.codeWell,
            ZDRColor.inkPrimary,
            ZDRColor.inkSecondary,
            ZDRColor.inkTertiary,
            ZDRColor.hairline,
            ZDRColor.hairlineStrong,
            ZDRColor.primaryActionFill,
            ZDRColor.primaryActionInk,
            ZDRColor.brandAccent,
            ZDRColor.brandAccentText,
            ZDRColor.positive,
            ZDRColor.positiveTint,
            ZDRColor.warning,
            ZDRColor.warningTint,
            ZDRColor.danger,
            ZDRColor.dangerText,
            ZDRColor.dangerTint,
            ZDRColor.codeKeyword,
            ZDRColor.codeString,
            ZDRColor.codeNumber,
            ZDRColor.codeType,
            ZDRColor.codeAttribute,
            ZDRColor.codeFunction,
            ZDRColor.codeComment,
            ZDRColor.privacyObsidian
        ]

        #if canImport(UIKit)
        let traits: [UITraitCollection] = [
            UITraitCollection { mutable in
                mutable.userInterfaceStyle = .light
                mutable.accessibilityContrast = .normal
            },
            UITraitCollection { mutable in
                mutable.userInterfaceStyle = .light
                mutable.accessibilityContrast = .high
            },
            UITraitCollection { mutable in
                mutable.userInterfaceStyle = .dark
                mutable.accessibilityContrast = .normal
            },
            UITraitCollection { mutable in
                mutable.userInterfaceStyle = .dark
                mutable.accessibilityContrast = .high
            }
        ]
        for color in allColors {
            let uiColor = UIColor(color)
            for trait in traits {
                var r: CGFloat = 0
                var g: CGFloat = 0
                var b: CGFloat = 0
                var a: CGFloat = 0
                let resolved = uiColor.resolvedColor(with: trait)
                let ok = resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
                #expect(ok)
                #expect(a > 0)
            }
        }
        #endif
    }

    // MARK: - 120 Hz ProMotion Streaming Timeline & Segmenter

    @Test func streamingRevealTimelineEvaluatesCubicEaseOutAndCleanupDelay() {
        #expect(abs(StreamingRevealTimeline.proMotionFrameInterval - (1.0 / 120.0)) < 1e-6)
        #expect(StreamingRevealTimeline.defaultRevealDuration == 0.16)
        #expect(StreamingRevealTimeline.defaultRiseOffset == 2.5)

        let before = StreamingRevealTimeline.evaluate(now: 9.0, appearedAt: 10.0)
        #expect(before.progress == 0.0)
        #expect(before.opacity == 0.0)
        #expect(before.verticalOffset == 2.5)
        #expect(!before.isSettled)

        let mid = StreamingRevealTimeline.evaluate(now: 10.08, appearedAt: 10.0, duration: 0.16, riseOffset: 2.5)
        #expect(abs(mid.progress - 0.5) < 1e-6)
        // 1 - (0.5)^3 = 0.875
        #expect(abs(mid.opacity - 0.875) < 1e-6)
        #expect(abs(mid.verticalOffset - (0.125 * 2.5)) < 1e-5)
        #expect(!mid.isSettled)

        let settled = StreamingRevealTimeline.evaluate(now: 10.20, appearedAt: 10.0, duration: 0.16, riseOffset: 2.5)
        #expect(settled.progress == 1.0)
        #expect(settled.opacity == 1.0)
        #expect(settled.verticalOffset == 0.0)
        #expect(settled.isSettled)

        // Zero duration safely clamps to 16ms
        let clamped = StreamingRevealTimeline.evaluate(now: 10.008, appearedAt: 10.0, duration: 0.0, riseOffset: 4.0)
        #expect(abs(clamped.progress - 0.5) < 1e-6)

        #expect(StreamingRevealTimeline.nextCleanupDelay(chunks: [], now: 10.0) == nil)
        let chunks = [
            StreamingRevealChunk(startOffset: 0, endOffset: 5, appearedAt: 10.0),
            StreamingRevealChunk(startOffset: 5, endOffset: 10, appearedAt: 10.05)
        ]
        let delay = StreamingRevealTimeline.nextCleanupDelay(chunks: chunks, now: 10.06, duration: 0.16)
        #expect(delay != nil)
        #expect(abs((delay ?? 0) - 0.17) < 1e-6)

        let expiredDelay = StreamingRevealTimeline.nextCleanupDelay(chunks: chunks, now: 20.0, duration: 0.16)
        #expect(expiredDelay == 0.016)
    }

    @Test func streamingDeltaSegmenterCoversFullLifecycle() {
        // 1. Short initial streaming block animates immediately
        var seg = StreamingDeltaSegmenter(initialLength: 12, isStreaming: true, now: 100.0)
        #expect(seg.settledLength == 0)
        #expect(seg.committedLength == 12)
        #expect(seg.hasActiveReveal)
        #expect(seg.shouldAnimate(totalLength: 12, isStreaming: true, reduceMotion: false))
        #expect(!seg.shouldAnimate(totalLength: 12, isStreaming: true, reduceMotion: true))

        // 2. Rapid arrival within 8.3ms schedules coalescing
        let d1 = seg.ingest(newLength: 18, isStreaming: true, reduceMotion: false, now: 100.003)
        if case let .scheduleCoalesce(delay) = d1 {
            #expect(delay >= 0.004)
        } else {
            Issue.record("Expected scheduleCoalesce decision, got \(d1)")
        }
        // Segments show active revealing chunk plus pending tail
        let segsWithTail = seg.segments(totalLength: 18)
        #expect(segsWithTail == [
            .revealing(0..<12, appearedAt: 100.0),
            .pendingTail(12..<18)
        ])

        // 3. Arrival after coalesce interval commits new chunk
        let d2 = seg.ingest(newLength: 24, isStreaming: true, reduceMotion: false, now: 100.020)
        #expect(d2 == .committed)
        #expect(seg.activeChunks.count == 2)

        // 4. Shrinking length (e.g. closing **bold** delimiters) clamps cleanly without flicker
        let d3 = seg.ingest(newLength: 20, isStreaming: true, reduceMotion: false, now: 100.025)
        #expect(d3 == .noChange)
        #expect(seg.committedLength == 20)
        #expect(seg.activeChunks.last?.endOffset == 20)

        // Shrink past second chunk removes it entirely
        let d4 = seg.ingest(newLength: 10, isStreaming: true, reduceMotion: false, now: 100.026)
        #expect(d4 == .noChange)
        #expect(seg.activeChunks.count == 1)
        #expect(seg.activeChunks[0].endOffset == 10)

        // 5. Commit pending when tail exists, then prune expired
        seg.commitPending(totalLength: 15, reduceMotion: false, now: 100.200)
        // First chunk (at 100.0) expired after 0.16s -> settledLength becomes 10
        #expect(seg.settledLength == 10)
        #expect(seg.activeChunks == [StreamingRevealChunk(startOffset: 10, endOffset: 15, appearedAt: 100.200)])

        // Commit pending with no new tail only prunes
        seg.commitPending(totalLength: 15, reduceMotion: false, now: 100.400)
        #expect(seg.settledLength == 15)
        #expect(!seg.hasActiveReveal)

        // Commit pending under reduceMotion settles immediately
        _ = seg.ingest(newLength: 22, isStreaming: true, reduceMotion: false, now: 100.500)
        seg.commitPending(totalLength: 25, reduceMotion: true, now: 100.505)
        #expect(seg.settledLength == 25)
        #expect(seg.activeChunks.isEmpty)

        // Ingest when not streaming settles all
        let d5 = seg.ingest(newLength: 30, isStreaming: false, reduceMotion: false, now: 100.600)
        #expect(d5 == .settledAll)
        #expect(seg.settledLength == 30)

        // Long initial block mounts already settled (no history flash)
        let longSeg = StreamingDeltaSegmenter(initialLength: 120, isStreaming: true, now: 10.0)
        #expect(longSeg.settledLength == 120)
        #expect(longSeg.activeChunks.isEmpty)
        #expect(longSeg.segments(totalLength: 0).isEmpty)
        #expect(longSeg.segments(totalLength: 120) == [.settled(0..<120)])

        // Gap between settled and chunk still produces contiguous settled range
        var gapSeg = StreamingDeltaSegmenter(initialLength: 5, isStreaming: false, now: 0)
        gapSeg.commitRange(upTo: 5, at: 1.0) // no-op since already committed
        gapSeg.commitRange(upTo: 10, at: 1.0)
        let gapResult = gapSeg.segments(totalLength: 12)
        #expect(gapResult == [
            .settled(0..<5),
            .revealing(5..<10, appearedAt: 1.0),
            .pendingTail(10..<12)
        ])
    }

    @Test @MainActor func proMotionDisplayDriverStartsTicksAndStopsCleanly() {
        var receivedTimestamps: [TimeInterval] = []
        let driver = ZDRProMotionDisplayDriver { ts in
            receivedTimestamps.append(ts)
        }
        #expect(!driver.isActive)
        #expect(driver.frameCount == 0)

        // Ignored when inactive
        driver.recordFrame(timestamp: 1.0)
        #expect(driver.frameCount == 0)

        driver.setActive(true)
        #expect(driver.isActive)
        // Idempotent start
        driver.start()
        #expect(driver.isActive)

        driver.recordFrame(timestamp: 1.25)
        #expect(driver.frameCount >= 1)
        #expect(driver.lastFrameTimestamp >= 1.25)
        #expect(!receivedTimestamps.isEmpty)

        // Spin RunLoop briefly so CADisplayLink tick fires in Simulator
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

        driver.setActive(false)
        #expect(!driver.isActive)
        // Idempotent stop
        driver.stop()
        #expect(!driver.isActive)
    }

    // MARK: - Math / LaTeX Formatter & Compliance

    @Test func mathFormatterSplitsInlineMathAndSafelyIgnoresCurrency() {
        // Plain prose without $
        #expect(ZDRMathFormatter.splitInlineMath("Hello world") == [.prose("Hello world")])

        // Currency amounts MUST NOT be treated as math
        let currencyCases = [
            "Costs $100 today.",
            "Budget is $50 to $100 per month.",
            "Range $50-$100 or $1,200.50 total.",
            "Escaped \\$x\\$ stays prose.",
            "Inline code `$x + y$` stays verbatim.",
            "Unclosed $x + y and trailing $",
            "Space after open $ x$ or before close $x $.",
            "Display $$E = mc^2$$ ignored by inline splitter.",
            "Numbers $100$ are currency, not math.",
            "Budget $50 per month$ is currency.",
            "Cost $10 and \\n backslash text.",
            "Multi-line $a\nb$ ignored.",
            "Text `$unclosed backtick",
            "Mismatched ``$x$` backticks",
            "Double tick ``$a$`` stays code."
        ]
        for sample in currencyCases {
            let parts = ZDRMathFormatter.splitInlineMath(sample)
            let hasMath = parts.contains {
                if case .math = $0 { return true }
                return false
            }
            #expect(!hasMath, "Unexpectedly parsed currency/code as math in: \(sample)")
        }

        // Valid inline math expressions
        let inline = ZDRMathFormatter.splitInlineMath("Given $E = mc^2$ and $\\alpha + \\beta$, we get $x_i$.")
        #expect(inline == [
            .prose("Given "),
            .math("E = mc^2"),
            .prose(" and "),
            .math("\\alpha + \\beta"),
            .prose(", we get "),
            .math("x_i"),
            .prose(".")
        ])
    }

    @Test func mathFormatterConvertsGreekFractionsScriptsAndAvoidsEmojiScalars() {
        #expect(ZDRMathFormatter.format("   ") == "")
        #expect(ZDRMathFormatter.format("E = mc^2") == "E = mc\u{00B2}")
        #expect(ZDRMathFormatter.format("a^{n+1} + x_{i+1}") == "a\u{207F}\u{207A}\u{00B9} + x\u{1D62}\u{208A}\u{2081}")
        #expect(ZDRMathFormatter.format("\\frac{1}{2}") == "1/2")
        #expect(ZDRMathFormatter.format("\\dfrac{a + b}{c - d}") == "(a + b)/(c - d)")
        #expect(ZDRMathFormatter.format("\\sqrt{2} + \\sqrt{x^2 + y^2}") == "\u{221A}2 + \u{221A}(x\u{00B2} + y\u{00B2})")
        #expect(ZDRMathFormatter.format("\\alpha + \\beta + \\Delta + \\Sigma + \\pi + \\infty") == "\u{03B1} + \u{03B2} + \u{0394} + \u{03A3} + \u{03C0} + \u{221E}")
        #expect(ZDRMathFormatter.format("\\forall x \\in S, x \\leq y \\neq z \\approx 0") == "\u{2200} x \u{2208} S, x \u{2264} y \u{2260} z \u{2248} 0")
        #expect(ZDRMathFormatter.format("\\sum_{i=1}^{n} i \\cdot \\times \\pm \\int \\exists \\geq") == "\u{2211}\u{1D62}\u{208C}\u{2081}\u{207F} i \u{00B7} \u{00D7} \u{00B1} \u{222B} \u{2203} \u{2265}")

        // Arrows, \text, \left/\right, functions, spacing, escaped punctuation, fallbacks
        let arrowOut = ZDRMathFormatter.format("x \\to y \\leftarrow z \\Rightarrow w")
        #expect(arrowOut.contains(String(UnicodeScalar(0x2192)!)))
        #expect(arrowOut.contains(String(UnicodeScalar(0x2190)!)))
        #expect(arrowOut.contains(String(UnicodeScalar(0x21D2)!)))

        let complex = ZDRMathFormatter.format("\\left( \\sin(\\theta) \\quad \\text{where } \\log(x) \\, \\% \\\\ y^{Z} + y^{AB} + y_{Z} + y_{AB} + {a + b} } \\unknowncmd \\")
        #expect(complex.contains("sin(\u{03B8})"))
        #expect(complex.contains("where "))
        #expect(complex.contains("log(x)"))
        #expect(complex.contains("y^Z"))
        #expect(complex.contains("y^(AB)"))
        #expect(complex.contains("y_Z"))
        #expect(complex.contains("y_(AB)"))
        #expect(complex.contains("unknowncmd"))

        // Unclosed group and backslash token inside superscript
        let edge = ZDRMathFormatter.format("x^\\alpha + {unclosed \\{")
        #expect(!edge.isEmpty)

        // Verify zero emoji presentation scalars in formatted math output
        let allGreekAndOps = ZDRMathFormatter.format(
            "\\alpha \\beta \\gamma \\delta \\epsilon \\zeta \\eta \\theta \\iota \\kappa \\lambda \\mu \\nu \\xi \\pi \\rho \\sigma \\tau \\upsilon \\phi \\chi \\psi \\omega \\Gamma \\Delta \\Theta \\Lambda \\Xi \\Pi \\Sigma \\Phi \\Psi \\Omega \\infty \\times \\cdot \\pm \\mp \\div \\leq \\geq \\neq \\approx \\equiv \\sim \\propto \\in \\notin \\subset \\subseteq \\supset \\cup \\cap \\emptyset \\forall \\exists \\nabla \\partial \\sum \\prod \\int \\oint \\sqrt{x} \\degree \\ldots \\cdots"
        )
        for scalar in allGreekAndOps.unicodeScalars {
            #expect(!scalar.properties.isEmojiPresentation)
            #expect(!(0x1F300...0x1FAFF).contains(scalar.value))
        }
    }

    // MARK: - Editorial Markdown Parser & Cache

    @Test func markdownParserCoversAllBlockTypesNestedListsAndDisplayMath() {
        let doc = """
        # Main Title
        ### Subheading
        #NotAHeading

        Intro paragraph with **bold**, *italic*, ***both***, ~~strike~~, `code`, $E = mc^2$, [ZDR](https://zdr.sh) and [bad](javascript:alert(1)).

        ---

        $$
        \\sum_{i=1}^{n} i = \\frac{n(n+1)}{2}
        $$

        \\[ E = mc^2 \\]

        $$ a^2 + b^2 = c^2 $$

        \\[
        \\int_0^\\infty e^{-x} dx = 1
        \\]

        > First quote line
        > Second quote line

        - [x] Done task
          - [ ] Nested open task
        \t- [X] Tabbed done task

        - Top bullet
          * Second depth
            + Third depth
              • Fourth depth

        1. First step
          1. Sub step A
          2. Sub step B
        2. Second step
          1. Fresh sub step

        | Feature | Status | Score |
        | :--- | :---: | ---: |
        | Streaming | Ready | 120 |
        | Math | Ready |

        ```swift
        let x = 42
        ```

        ```
        unclosed streaming block
        """.replacingOccurrences(of: "\n", with: "\r\n")

        let blocks = EditorialMarkdownParser.parse(doc)
        #expect(blocks.count >= 13)

        #expect(blocks[0].kind == .heading(level: 1, text: "Main Title"))
        #expect(blocks[1].kind == .heading(level: 3, text: "Subheading"))
        #expect(blocks.contains { $0.kind == .horizontalRule })

        // Verify math blocks
        let mathBlocks = blocks.compactMap { block -> String? in
            if case let .mathBlock(tex) = block.kind { return tex }
            return nil
        }
        #expect(mathBlocks.count == 4)
        #expect(mathBlocks[1] == "E = mc^2")
        #expect(mathBlocks[2] == "a^2 + b^2 = c^2")

        // Verify nested checklist depths
        let checklist = blocks.compactMap { block -> [MarkdownChecklistItem]? in
            if case let .checklist(items) = block.kind { return items }
            return nil
        }.first
        #expect(checklist?.count == 3)
        #expect(checklist?[0] == MarkdownChecklistItem(depth: 0, isChecked: true, text: "Done task"))
        #expect(checklist?[1] == MarkdownChecklistItem(depth: 1, isChecked: false, text: "Nested open task"))
        #expect(checklist?[2] == MarkdownChecklistItem(depth: 1, isChecked: true, text: "Tabbed done task"))

        // Verify nested unordered list depths
        let unordered = blocks.compactMap { block -> [MarkdownListItem]? in
            if case let .unorderedList(items) = block.kind { return items }
            return nil
        }.first
        #expect(unordered?.map(\.depth) == [0, 1, 2, 3])

        // Verify ordered list per-depth ordinals
        let ordered = blocks.compactMap { block -> [MarkdownListItem]? in
            if case let .orderedList(items) = block.kind { return items }
            return nil
        }.first
        #expect(ordered?.map(\.ordinal) == [1, 1, 2, 2, 1])

        // Verify table alignments & out-of-bounds fallback
        let table = blocks.compactMap { block -> MarkdownTable? in
            if case let .table(t) = block.kind { return t }
            return nil
        }.first
        #expect(table?.alignments == [.leading, .center, .trailing])
        #expect(table?.alignment(at: 0) == .leading)
        #expect(table?.alignment(at: 1) == .center)
        #expect(table?.alignment(at: 2) == .trailing)
        #expect(table?.alignment(at: 99) == .leading)

        // Streaming unclosed display math and inline close delimiter edge case
        let unclosedMath = EditorialMarkdownParser.parse("$$\nx + y\n")
        #expect(unclosedMath.first?.kind == .mathBlock("x + y"))
        let inlineTailMath = EditorialMarkdownParser.parse("$$ a\nb $$")
        #expect(inlineTailMath.first?.kind == .mathBlock("a\nb"))

        // Invalid table separator falls back to paragraph
        let notTable = EditorialMarkdownParser.parse("| a | b |\n| invalid | x |")
        if case .paragraph = notTable.first?.kind { } else {
            Issue.record("Expected paragraph for invalid table separator")
        }
    }

    @Test func markdownCacheMemoizesBlocksAndHighlightedCodeBySchemeAndContrast() {
        let cache = ZDRMarkdownCache(countLimit: 32)
        let md = "# Cached Heading\n\nBody $x^2$"

        #expect(cache.cachedBlocks(for: md) == nil)
        let first = cache.blocks(for: md)
        let cached = cache.cachedBlocks(for: md)
        #expect(cached == first)
        #expect(cache.blocks(for: md) == first)

        let code = "let x = 1\nreturn x"
        #expect(cache.cachedHighlightedCode(code, language: "swift", colorScheme: .dark, isHighContrast: false) == nil)
        let darkHi = cache.highlightedCode(code, language: "swift", colorScheme: .dark, isHighContrast: false)
        #expect(cache.cachedHighlightedCode(code, language: "swift", colorScheme: .dark, isHighContrast: false) == darkHi)
        #expect(cache.cachedHighlightedCode(code, language: "swift", colorScheme: .light, isHighContrast: true) == nil)

        let lightLines = cache.highlightedLines(code, language: "swift", colorScheme: .light, isHighContrast: true)
        #expect(lightLines.count == 2)
        #expect(cache.highlightedLines(code, language: "swift", colorScheme: .light, isHighContrast: true) == lightLines)

        cache.clearAll()
        #expect(cache.cachedBlocks(for: md) == nil)
        #expect(cache.cachedHighlightedCode(code, language: "swift", colorScheme: .dark, isHighContrast: false) == nil)
        #expect(cache.cachedInlineAttributed("Hello **world**", baseFontKey: "prose") == nil)
    }

    @Test func trailingBlockStreamingAndInlineCacheMemoization() {
        let blocks = EditorialMarkdownParser.parse("# Heading\n\nFirst paragraph.\n\n- Item one\n- Item two")
        #expect(blocks.count == 3)
        #expect(EditorialMarkdownView.streamingBlockID(for: blocks, isStreaming: true) == blocks.last?.id)
        #expect(EditorialMarkdownView.streamingBlockID(for: blocks, isStreaming: false) == nil)
        #expect(EditorialMarkdownView.streamingBlockID(for: [], isStreaming: true) == nil)

        #expect(!EditorialMarkdownView.isStreamingListItem(isStreamingBlock: false, itemIndex: 1, totalItems: 2))
        #expect(!EditorialMarkdownView.isStreamingListItem(isStreamingBlock: true, itemIndex: 0, totalItems: 2))
        #expect(EditorialMarkdownView.isStreamingListItem(isStreamingBlock: true, itemIndex: 1, totalItems: 2))
        #expect(!EditorialMarkdownView.isStreamingListItem(isStreamingBlock: true, itemIndex: 0, totalItems: 0))

        let cache = ZDRMarkdownCache(countLimit: 32)
        #expect(cache.cachedInlineAttributed("", baseFontKey: "prose") == nil)
        #expect(cache.inlineAttributed("", baseFontKey: "prose").characters.isEmpty)

        let sample = "Stream **bold** and `code` with $x^2$"
        #expect(cache.cachedInlineAttributed(sample, baseFontKey: "prose") == nil)
        let proseAttr = cache.inlineAttributed(sample, baseFontKey: "prose", baseFont: ZDRTypography.prose)
        #expect(cache.cachedInlineAttributed(sample, baseFontKey: "prose") == proseAttr)
        #expect(cache.inlineAttributed(sample, baseFontKey: "prose", baseFont: ZDRTypography.prose) == proseAttr)
        #expect(cache.cachedInlineAttributed(sample, baseFontKey: "heading1") == nil)

        let headingAttr = cache.inlineAttributed(sample, baseFontKey: "heading1", baseFont: ZDRTypography.assistantHeading1)
        #expect(cache.cachedInlineAttributed(sample, baseFontKey: "heading1") == headingAttr)

        cache.clearAll()
        #expect(cache.cachedInlineAttributed(sample, baseFontKey: "prose") == nil)
    }

    @Test func streamingGlyphCursorAndFeatherOpacityCoverFullLiquidInkLifecycle() {
        // 1. Pure feather opacity math
        #expect(StreamingRevealTimeline.featherOpacity(glyphIndex: 0, settledCount: 3, cursor: 0.0) == 1.0)
        #expect(StreamingRevealTimeline.featherOpacity(glyphIndex: 10, settledCount: 0, cursor: 10.0) == 0.0)
        #expect(StreamingRevealTimeline.featherOpacity(glyphIndex: 0, settledCount: 0, cursor: 9.0, featherWidth: 9.0) == 1.0)
        let midOpacity = StreamingRevealTimeline.featherOpacity(glyphIndex: 5, settledCount: 0, cursor: 9.5, featherWidth: 9.0)
        // distance = 4.5 -> t = 0.5 -> 1 - 0.5^3 = 0.875
        #expect(abs(midOpacity - 0.875) < 1e-6)
        let tailOpacity = StreamingRevealTimeline.featherOpacity(
            glyphIndex: 8,
            settledCount: 0,
            cursor: 10.0,
            tailBoundary: 10,
            tailHead: 14.5,
            featherWidth: 9.0
        )
        #expect(tailOpacity > StreamingRevealTimeline.featherOpacity(glyphIndex: 8, settledCount: 0, cursor: 10.0, featherWidth: 9.0))

        // 2. Short initial streaming block glides smoothly with strictly monotonic per-glyph opacity
        var pacer = StreamingGlyphCursor(initialCount: 12, isStreaming: true, reduceMotion: false)
        #expect(!pacer.isCaughtUp)
        #expect(pacer.settledGlyphCount == 0)
        #expect(pacer.revealedGlyphCursor == 0.0)

        var previousOpacities = Array(repeating: 0.0, count: 12)
        var frames = 0
        while pacer.step(dt: StreamingRevealTimeline.proMotionFrameInterval) && frames < 120 {
            frames += 1
            for i in 0..<12 {
                let opacity = StreamingRevealTimeline.featherOpacity(
                    glyphIndex: i,
                    settledCount: pacer.settledGlyphCount,
                    cursor: pacer.revealedGlyphCursor,
                    tailBoundary: pacer.tailBoundary,
                    tailHead: pacer.tailHead,
                    featherWidth: pacer.featherWidth
                )
                #expect(opacity + 1e-9 >= previousOpacities[i])
                previousOpacities[i] = opacity
            }
        }
        #expect(pacer.isCaughtUp)
        #expect(pacer.settledGlyphCount == 12)
        #expect(frames > 5 && frames < 80)
        let extraStep = pacer.step(dt: StreamingRevealTimeline.proMotionFrameInterval)
        #expect(!extraStep)

        // 3. New burst arrives after catch-up: new glyphs start at 0.0 (zero pop), settled glyphs stay 1.0
        pacer.updateTarget(48, isStreaming: true, reduceMotion: false)
        #expect(!pacer.isCaughtUp)
        #expect(StreamingRevealTimeline.featherOpacity(
            glyphIndex: 11,
            settledCount: pacer.settledGlyphCount,
            cursor: pacer.revealedGlyphCursor,
            tailBoundary: pacer.tailBoundary,
            tailHead: pacer.tailHead,
            featherWidth: pacer.featherWidth
        ) == 1.0)
        #expect(StreamingRevealTimeline.featherOpacity(
            glyphIndex: 12,
            settledCount: pacer.settledGlyphCount,
            cursor: pacer.revealedGlyphCursor,
            tailBoundary: pacer.tailBoundary,
            tailHead: pacer.tailHead,
            featherWidth: pacer.featherWidth
        ) == 0.0)

        // Advance midway into tail settle, then inject a tiny trickle (+3 chars)
        var burstFrames = 0
        while pacer.revealedGlyphCursor < 48.0 && burstFrames < 100 {
            _ = pacer.step(dt: StreamingRevealTimeline.proMotionFrameInterval)
            burstFrames += 1
        }
        _ = pacer.step(dt: StreamingRevealTimeline.proMotionFrameInterval)
        #expect(pacer.tailBoundary == 48)
        pacer.updateTarget(51, isStreaming: true, reduceMotion: false)
        // New glyph 48 starts invisible (0.0) even while earlier tail finishes
        #expect(StreamingRevealTimeline.featherOpacity(
            glyphIndex: 48,
            settledCount: pacer.settledGlyphCount,
            cursor: pacer.revealedGlyphCursor,
            tailBoundary: pacer.tailBoundary,
            tailHead: pacer.tailHead,
            featherWidth: pacer.featherWidth
        ) == 0.0)

        var tailFrames = 0
        while pacer.step(dt: StreamingRevealTimeline.proMotionFrameInterval) && tailFrames < 120 {
            tailFrames += 1
        }
        #expect(pacer.isCaughtUp)
        #expect(pacer.settledGlyphCount == 51)

        // 4. Shrinking target (closing Markdown bold delimiters) clamps cleanly without re-hiding
        pacer.updateTarget(47, isStreaming: true, reduceMotion: false)
        #expect(pacer.targetGlyphCount == 47)
        #expect(pacer.settledGlyphCount == 47)
        #expect(pacer.isCaughtUp)

        // Same-length update is a no-op
        pacer.updateTarget(47, isStreaming: true, reduceMotion: false)
        #expect(pacer.isCaughtUp)

        // 5. Mid-flight shrink clamps tailBoundary cleanly
        pacer.updateTarget(70, isStreaming: true, reduceMotion: false)
        _ = pacer.step(dt: 0.02)
        pacer.updateTarget(55, isStreaming: true, reduceMotion: false)
        #expect(pacer.targetGlyphCount == 55)
        // Reduce motion or !isStreaming snaps instantly
        pacer.updateTarget(80, isStreaming: false, reduceMotion: false)
        #expect(pacer.isCaughtUp)
        #expect(pacer.settledGlyphCount == 80)

        // 6. Long initial block and reduceMotion mount already settled
        let longPacer = StreamingGlyphCursor(initialCount: 120, isStreaming: true, reduceMotion: false)
        #expect(longPacer.isCaughtUp)
        let reducedPacer = StreamingGlyphCursor(initialCount: 10, isStreaming: true, reduceMotion: true)
        #expect(reducedPacer.isCaughtUp)

        // 7. Renderer & attribute value semantics
        let attr = ZDRStreamingRevealAttribute(appearedAt: 42.0)
        #expect(attr.appearedAt == 42.0)
        let r1 = ZDRFluidRevealRenderer(revealedGlyphCursor: 12.5, settledGlyphCount: 3, expectedGlyphCount: 20)
        let r2 = ZDRFluidRevealRenderer(revealedGlyphCursor: 12.5, settledGlyphCount: 3, expectedGlyphCount: 20)
        #expect(r1 == r2)
    }

    @Test func thinkingPulseMarkShimmerAndReasoningViewportMath() {
        // 3x3 micro-lattice active wave vs static reduceMotion/inactive constellation
        let activeA = ZDRThinkingPulseMath.computeDots(
            size: CGSize(width: 14, height: 14),
            time: 0.0,
            isActive: true,
            reduceMotion: false
        )
        let activeB = ZDRThinkingPulseMath.computeDots(
            size: CGSize(width: 14, height: 14),
            time: 0.6,
            isActive: true,
            reduceMotion: false
        )
        #expect(activeA.count == 9)
        #expect(activeA != activeB)
        #expect(activeA.allSatisfy { $0.radius > 0 && $0.opacity >= 0.20 && $0.opacity <= 1.0 && $0.boundingRect.width > 0 })

        let staticReduced = ZDRThinkingPulseMath.computeDots(
            size: CGSize(width: 14, height: 14),
            time: 1.5,
            isActive: true,
            reduceMotion: true
        )
        let staticPaused = ZDRThinkingPulseMath.computeDots(
            size: CGSize(width: 14, height: 14),
            time: 0.0,
            isActive: false,
            reduceMotion: false
        )
        #expect(staticReduced == staticPaused)
        // Center dot (index 4) is brightest in static constellation
        #expect(staticReduced[4].opacity > staticReduced[1].opacity)
        #expect(staticReduced[1].opacity > staticReduced[0].opacity)

        // Luminance sweep math
        #expect(ZDRThinkingShimmerMath.glyphOpacity(index: 0, totalCount: 8, time: 0.5, reduceMotion: true) == 0.88)
        #expect(ZDRThinkingShimmerMath.glyphOpacity(index: 0, totalCount: 0, time: 0.5, reduceMotion: false) == 0.88)

        let sweepSamples = (0..<20).map { step in
            ZDRThinkingShimmerMath.glyphOpacity(
                index: 4,
                totalCount: 8,
                time: Double(step) * 0.1,
                reduceMotion: false
            )
        }
        #expect((sweepSamples.min() ?? 0) >= ZDRThinkingShimmerMath.baseOpacity - 1e-6)
        #expect((sweepSamples.max() ?? 0) > 0.92)
        #expect(ZDRThinkingShimmerMath.glyphOpacity(index: 0, totalCount: 8, time: -0.4, reduceMotion: false) >= 0.52)

        // Reasoning viewport throttle & edge-fade steps
        #expect(!ZDRReasoningViewportMath.shouldAutoScroll(now: 10.05, lastScrollAt: 10.0))
        #expect(ZDRReasoningViewportMath.shouldAutoScroll(now: 10.14, lastScrollAt: 10.0))
        let alphas = ZDRReasoningViewportMath.edgeFadeAlphas(steps: 12)
        #expect(alphas.count == 12)
        #expect(abs((alphas.first ?? 0) - 0.96) < 1e-6)
        #expect(abs(alphas.last ?? 1) < 1e-6)
        for idx in 1..<alphas.count {
            #expect(alphas[idx] < alphas[idx - 1])
        }
        #expect(ZDRReasoningViewportMath.edgeFadeAlphas(steps: 1).count == 2)
    }

    @Test func launchRevealAndPressScaleButtonStyleRespectReduceMotion() {
        // Pre-appearance hidden state
        let hidden = ZDRLaunchRevealMath.evaluate(
            appeared: false,
            offsetY: 12,
            blurRadius: 4,
            scale: 0.96,
            reduceMotion: false
        )
        #expect(hidden == ZDRLaunchRevealMetrics(opacity: 0.0, scale: 0.96, offsetY: 12, blurRadius: 4))

        // Settled state
        let shown = ZDRLaunchRevealMath.evaluate(
            appeared: true,
            offsetY: 12,
            blurRadius: 4,
            scale: 0.96,
            reduceMotion: false
        )
        #expect(shown == ZDRLaunchRevealMetrics(opacity: 1.0, scale: 1.0, offsetY: 0, blurRadius: 0))

        // Reduce motion is an instant no-op even when appeared == false
        let reduced = ZDRLaunchRevealMath.evaluate(
            appeared: false,
            offsetY: 12,
            blurRadius: 4,
            scale: 0.96,
            reduceMotion: true
        )
        #expect(reduced == ZDRLaunchRevealMetrics(opacity: 1.0, scale: 1.0, offsetY: 0, blurRadius: 0))

        // Clamping guards on invalid inputs
        let clamped = ZDRLaunchRevealMath.evaluate(
            appeared: false,
            offsetY: 8,
            blurRadius: -3,
            scale: 0.1,
            reduceMotion: false
        )
        #expect(clamped.blurRadius == 0)
        #expect(clamped.scale == 0.5)

        // Press scale button style math
        #expect(ZDRPressScaleButtonStyle.effectiveScale(isPressed: false, reduceMotion: false) == 1.0)
        #expect(ZDRPressScaleButtonStyle.effectiveScale(isPressed: true, pressedScale: 0.97, reduceMotion: false) == 0.97)
        #expect(ZDRPressScaleButtonStyle.effectiveScale(isPressed: true, pressedScale: 0.97, reduceMotion: true) == 1.0)
        #expect(ZDRPressScaleButtonStyle.effectiveScale(isPressed: true, pressedScale: 0.2, reduceMotion: false) == 0.80)

        #expect(ZDRPressScaleButtonStyle.effectiveOpacity(isPressed: false, reduceMotion: false) == 1.0)
        #expect(ZDRPressScaleButtonStyle.effectiveOpacity(isPressed: true, pressedOpacity: 0.92, reduceMotion: false) == 0.92)
        #expect(ZDRPressScaleButtonStyle.effectiveOpacity(isPressed: true, pressedOpacity: 0.70, reduceMotion: true) == 0.85)
    }

    // MARK: - Syntax Highlighting (All 12 Language Families & Metadata)

    @Test func languageMetadataResolvesAllSupportedIdentifiers() {
        let cases: [(String?, String)] = [
            ("swift", "Swift"), ("rs", "Rust"), ("rust", "Rust"),
            ("py", "Python"), ("python", "Python"),
            ("ts", "TypeScript"), ("tsx", "TypeScript"),
            ("js", "JavaScript"), ("jsx", "JavaScript"),
            ("json", "JSON"), ("jsonc", "JSON"),
            ("yaml", "YAML"), ("yml", "YAML"),
            ("toml", "TOML"), ("xml", "XML"), ("plist", "XML"),
            ("sh", "Shell"), ("bash", "Bash"), ("zsh", "Zsh"),
            ("go", "Go"), ("golang", "Go"),
            ("c", "C"), ("h", "C"), ("cpp", "C++"), ("c++", "C++"),
            ("objc", "Objective-C"), ("kt", "Kotlin"), ("java", "Java"),
            ("rb", "Ruby"), ("sql", "SQL"),
            ("html", "HTML"), ("htm", "HTML"), ("css", "CSS"), ("scss", "CSS"),
            ("md", "Markdown"), ("diff", "Diff"),
            ("dockerfile", "Dockerfile"), ("makefile", "Makefile"),
            ("txt", "Plain Text"), ("", "Code"), (nil, "Code"),
            ("zig", "Zig")
        ]
        for (input, expected) in cases {
            let meta = CodeLanguageMetadata.resolve(input)
            #expect(meta.displayName == expected)
            #expect(!meta.symbolName.isEmpty)
        }
    }

    @Test func syntaxHighlighterCoversEveryLanguageFamilyAndEdgeCases() {
        let samples: [(String?, String)] = [
            ("swift", """
            // Line comment
            /* Block comment */
            @MainActor
            struct AppView {
                let hex = 0xFF_01
                let bin = 0b1010
                let pi = 3.14
                let raw = \"\"\"
                multi
                \"\"\"
                let esc = "hello \\"world\\""
                func render(url: URL) { print(url) }
            }
            """),
            ("rust", """
            #![allow(unused)]
            #[derive(Debug)]
            pub fn borrow<'a>(s: &'a str) -> char {
                println!("{}", s);
                'x'
            }
            """),
            ("python", """
            # Hash comment
            @dataclass
            def compute(x):
                '''doc'''
                return None if x else True
            """),
            ("ts", """
            export interface Item { readonly id: string; }
            const tpl = `line1\nline2`;
            """),
            ("go", """
            package main
            func main() { defer close(ch); go run() }
            """),
            ("bash", """
            # Script
            export PATH="$HOME/bin:${USER}"
            echo $HOME ${USER}
            if true; then echo "ok"; fi
            """),
            ("jsonc", """
            // JSON with comments
            { "name": "ZDR", "count": 42, "active": true }
            """),
            ("sql", """
            -- Query
            /* multi */
            SELECT id, count(*) FROM events WHERE active = true ORDER BY id DESC;
            """),
            ("yaml", """
            # Config
            app-name: "ZDR"
            enabled: true
            replicas: 3
            """),
            ("cpp", """
              #  include <vector>
              #define LIMIT 120
            constexpr int* ptr = nullptr;
            const char* bad = "unterminated
            int ok = 1;
            """),
            ("html", """
            <!-- hero -->
            <div class="card" id='main'>Hello</div>
            <!-- unclosed
            """),
            ("css", """
            /* Theme */
            @media (prefers-color-scheme: dark) {
                .card { background-color: #08080B; padding: 16px; font-family: "Switzer"; width: calc(100% - 8px); }
            }
            """),
            (nil, "let x = 1\n")
        ]

        for (lang, code) in samples {
            let highlighted = CodeSyntaxHighlighter.highlight(code: code, language: lang)
            #expect(String(highlighted.characters) == code)
            let lines = CodeSyntaxHighlighter.highlightLines(code: code, language: lang)
            #expect(lines.count == code.components(separatedBy: "\n").count)
        }

        // Empty and oversized (> maxHighlightBytes) pass through cleanly
        #expect(String(CodeSyntaxHighlighter.highlight(code: "", language: "swift").characters) == "")
        let huge = String(repeating: "a", count: CodeSyntaxHighlighter.maxHighlightBytes + 32)
        #expect(String(CodeSyntaxHighlighter.highlight(code: huge, language: "swift").characters).count == huge.count)
    }

    // MARK: - Safe URL Filter & Inline Attributed

    @Test @MainActor func urlSafetyAndInlineAttributedStripUnsafeSchemes() throws {
        #expect(EditorialMarkdownView.isSafeExternalURL(try #require(URL(string: "https://zdr.sh/docs"))))
        #expect(!EditorialMarkdownView.isSafeExternalURL(try #require(URL(string: "http://zdr.sh"))))
        #expect(!EditorialMarkdownView.isSafeExternalURL(try #require(URL(string: "https://user:pass@zdr.sh"))))
        #expect(!EditorialMarkdownView.isSafeExternalURL(try #require(URL(string: "javascript:alert(1)"))))
        #expect(!EditorialMarkdownView.isSafeExternalURL(try #require(URL(string: "https://"))))
        let longURL = try #require(URL(string: "https://zdr.sh/" + String(repeating: "a", count: 2100)))
        #expect(!EditorialMarkdownView.isSafeExternalURL(longURL))
        let controlURL = try #require(URL(string: "https://zdr.sh/%0Aevil"))
        #expect(!EditorialMarkdownView.isSafeExternalURL(controlURL))
        if let bidi = URL(string: "https://zdr.sh/\u{202E}doc") {
            #expect(!EditorialMarkdownView.isSafeExternalURL(bidi))
        }
        if let zeroWidth = URL(string: "https://zdr.sh/\u{200B}doc") {
            #expect(!EditorialMarkdownView.isSafeExternalURL(zeroWidth))
        }
        if let tagScalar = URL(string: "https://zdr.sh/\u{E0001}doc") {
            #expect(!EditorialMarkdownView.isSafeExternalURL(tagScalar))
        }

        let attr = EditorialMarkdownView.parseInlineAttributed(
            "Check **bold**, *em*, ***bi***, ~~old~~, `code`, $x^2$, [ok](https://zdr.sh), [bad](http://zdr.sh)"
        )
        let links = attr.runs.compactMap(\.link)
        #expect(links.count == 1)
        #expect(links.first?.absoluteString == "https://zdr.sh")
    }

    // MARK: - Diff Parser, HoldToConfirm, Voice Waveform & Image Lattice Math

    @Test func unifiedDiffParserHandlesHunksAdditionsDeletionsAndContext() {
        let raw = """
        --- a/File.swift
        +++ b/File.swift
        @@ -10,3 +10,4 @@
         let a = 1
        -let b = 2
        +let b = 3
        +let c = 4
        @@ malformed
        """.replacingOccurrences(of: "\n", with: "\r\n")

        let parsed = UnifiedDiffParser.parse(raw)
        #expect(parsed.addedCount == 2)
        #expect(parsed.removedCount == 1)
        #expect(parsed.lines.count == 6)

        for line in parsed.lines {
            _ = line.lineNumberLabel
            _ = line.foreground
            _ = line.background
        }
        #expect(parsed.lines[0].kind == .hunk)
        #expect(parsed.lines[0].lineNumberLabel == "")
        #expect(parsed.lines[1].lineNumberLabel == "10")
        #expect(parsed.lines[2].kind == .deletion)
        #expect(parsed.lines[3].kind == .addition)
    }

    @Test func holdToConfirmMathCoversAllBoundaries() {
        #expect(ZDRHoldToConfirmMath.effectiveDurationSeconds(holdDurationMs: 900, clockHeadroomMs: 50) == 0.95)
        #expect(ZDRHoldToConfirmMath.effectiveDurationSeconds(holdDurationMs: 0, clockHeadroomMs: 50) == 0.0)
        #expect(ZDRHoldToConfirmMath.effectiveDurationSeconds(holdDurationMs: -100, clockHeadroomMs: -20) == 0.0)

        #expect(ZDRHoldToConfirmMath.progress(elapsedSeconds: 0.5, targetSeconds: 0.0) == 1.0)
        #expect(ZDRHoldToConfirmMath.progress(elapsedSeconds: -0.2, targetSeconds: 1.0) == 0.0)
        #expect(ZDRHoldToConfirmMath.progress(elapsedSeconds: 0.5, targetSeconds: 1.0) == 0.5)
        #expect(ZDRHoldToConfirmMath.progress(elapsedSeconds: 2.0, targetSeconds: 1.0) == 1.0)

        #expect(abs(ZDRHoldToConfirmMath.remainingSeconds(progress: 0.25, targetSeconds: 2.0) - 1.5) < 1e-6)
        #expect(ZDRHoldToConfirmMath.remainingSeconds(progress: 1.2, targetSeconds: 2.0) == 0.0)

        #expect(!ZDRHoldToConfirmMath.isDragCancelled(translation: CGSize(width: 30, height: 40)))
        #expect(ZDRHoldToConfirmMath.isDragCancelled(translation: CGSize(width: 40, height: 40)))

        #expect(!ZDRHoldToConfirmMath.shouldShowEarlyReleaseHint(progress: 0.05))
        #expect(ZDRHoldToConfirmMath.shouldShowEarlyReleaseHint(progress: 0.40))
        #expect(!ZDRHoldToConfirmMath.shouldShowEarlyReleaseHint(progress: 1.0))
    }

    @Test func voiceWaveformMathComputesBoundedHarmonicBars() {
        #expect(ZDRVoiceWaveformMath.normalizedLevel(-1.0) == 0.0)
        #expect(ZDRVoiceWaveformMath.normalizedLevel(.nan) == 0.0)
        #expect(ZDRVoiceWaveformMath.normalizedLevel(.infinity) == 0.0)
        #expect(ZDRVoiceWaveformMath.normalizedLevel(2.0) == 1.0)
        #expect(ZDRVoiceWaveformMath.normalizedLevel(0.5) > 0.5)

        let active = ZDRVoiceWaveformMath.barHeights(
            count: 18, audioLevel: 0.7, time: 1.25, isListening: true, reduceMotion: false
        )
        #expect(active.count == 18)
        #expect(active.allSatisfy { $0 >= 3.0 && $0 <= 22.0 })
        // Center bar taller than outer edge bar due to bell envelope
        #expect(active[9] > active[0])

        let paused = ZDRVoiceWaveformMath.barHeights(
            count: 18, audioLevel: 0.9, time: 1.25, isListening: false, reduceMotion: false
        )
        #expect(paused.count == 18)
        #expect(paused.allSatisfy { $0 >= 3.0 && $0 < 7.0 })

        let reduced = ZDRVoiceWaveformMath.barHeights(
            count: 1, audioLevel: 0.8, time: 1.25, isListening: true, reduceMotion: true
        )
        #expect(reduced.count == 1)
    }

    @Test func imageLatticeMathAndTransferableImageWorkCleanly() async throws {
        let darkDots = ZDRImageLatticeMath.computeDots(
            size: CGSize(width: 300, height: 300),
            time: 2.0,
            isDark: true,
            reduceMotion: false
        )
        #expect(darkDots.count == 225)
        #expect(darkDots.allSatisfy { $0.radius > 0 && $0.opacity > 0 && $0.boundingRect.width > 0 })

        let lightReduced = ZDRImageLatticeMath.computeDots(
            size: CGSize(width: 240, height: 240),
            time: 2.0,
            isDark: false,
            reduceMotion: true,
            columns: 5,
            rows: 5
        )
        #expect(lightReduced.count == 25)

        let sampleData = Data([0x89, 0x50, 0x4E, 0x47])
        let transferable = ZDRTransferableImage(pngData: sampleData, caption: "Quiet studio")
        #expect(transferable.caption == "Quiet studio")
        let exported = try await transferable.exported(as: .png)
        #expect(exported == sampleData)
    }

    @Test func concentricShapeGeneratesNonEmptyPath() {
        let path = ZDRConcentricShape().path(in: CGRect(x: 0, y: 0, width: 120, height: 48))
        #expect(!path.isEmpty)
    }

    // MARK: - Stateful Controllers (Transient Feedback, HoldToConfirm, StreamingReveal)

    @Test @MainActor func transientFeedbackStateTriggersResetsAndCancels() async {
        let feedback = ZDRTransientFeedbackState()
        #expect(!feedback.isActive)

        var invoked = 0
        feedback.trigger(duration: 0.02) { invoked += 1 }
        #expect(invoked == 1)
        #expect(feedback.isActive)

        let resetOk = await waitUntil { !feedback.isActive }
        #expect(resetOk)

        feedback.trigger(duration: 2.0) { invoked += 1 }
        #expect(invoked == 2)
        #expect(feedback.isActive)
        feedback.cancel()
        #expect(feedback.isActive)
    }

    @Test @MainActor func holdToConfirmControllerCoversFullInteractiveLifecycle() async {
        let controller = ZDRHoldToConfirmController()
        var completions = 0

        // Disabled tap & drag are ignored
        controller.handleTap(isDisabled: true, voiceOverEnabled: false, holdDurationMs: 100, reduceMotion: false) { completions += 1 }
        controller.handleDragChanged(translation: .zero, isDisabled: true, holdDurationMs: 100, clockHeadroomMs: 0, reduceMotion: false) { completions += 1 }
        #expect(completions == 0)
        #expect(!controller.isHolding)

        // Tap with non-zero duration shows early release hint and auto-dismisses
        controller.handleTap(isDisabled: false, voiceOverEnabled: false, holdDurationMs: 200, reduceMotion: false, hintDurationSeconds: 0.02) { completions += 1 }
        #expect(controller.showEarlyReleaseHint)
        let hintHidden = await waitUntil { !controller.showEarlyReleaseHint }
        #expect(hintHidden)

        // Tap with VoiceOver opens confirmation dialog
        controller.handleTap(isDisabled: false, voiceOverEnabled: true, holdDurationMs: 200, reduceMotion: false) { completions += 1 }
        #expect(controller.showAccessibleConfirm)
        controller.showAccessibleConfirm = false

        // Accessible delayed commit with 0ms commits immediately
        controller.runAccessibleDelayedCommit(holdDurationMs: 0, clockHeadroomMs: 0, reduceMotion: true) { completions += 1 }
        #expect(completions == 1)
        #expect(controller.isCompleted)

        // Reset restores idle state
        controller.reset()
        #expect(!controller.isCompleted)
        #expect(controller.progress == 0)

        // Instant tap when holdDurationMs == 0
        controller.handleTap(isDisabled: false, voiceOverEnabled: false, holdDurationMs: 0, reduceMotion: false) { completions += 1 }
        #expect(completions == 2)
        controller.reset()

        // Drag start -> early release after >8% shows hint (use generous duration so parallel MainActor tests never race completion)
        controller.handleDragChanged(translation: .zero, isDisabled: false, holdDurationMs: 2_500, clockHeadroomMs: 0, reduceMotion: false) { completions += 1 }
        #expect(controller.isHolding)
        let progressed = await waitUntil { controller.progress > 0.085 }
        #expect(progressed)
        controller.handleDragEnded(reduceMotion: false, hintDurationSeconds: 0.02)
        #expect(!controller.isHolding)
        #expect(controller.showEarlyReleaseHint)
        _ = await waitUntil { !controller.showEarlyReleaseHint }

        // Drag start -> drag far (>52pt) cancels without hint
        controller.handleDragChanged(translation: .zero, isDisabled: false, holdDurationMs: 2_500, clockHeadroomMs: 0, reduceMotion: false) { completions += 1 }
        controller.handleDragChanged(translation: CGSize(width: 80, height: 10), isDisabled: false, holdDurationMs: 2_500, clockHeadroomMs: 0, reduceMotion: false) { completions += 1 }
        #expect(!controller.isHolding)

        // Full hold to completion hits 33% & 66% milestones and fires onComplete
        controller.startHold(holdDurationMs: 0, clockHeadroomMs: 0, reduceMotion: true) { completions += 1 }
        #expect(completions == 3)
        controller.reset()

        controller.startHold(holdDurationMs: 55, clockHeadroomMs: 0, reduceMotion: false, pollMilliseconds: 8) { completions += 1 }
        let completedHold = await waitUntil { controller.isCompleted }
        #expect(completedHold)
        #expect(controller.milestoneTickCount >= 2)
        #expect(completions == 4)

        // Accessible delayed commit with short duration completes cleanly
        controller.reset()
        controller.runAccessibleDelayedCommit(holdDurationMs: 45, clockHeadroomMs: 0, reduceMotion: false, pollMilliseconds: 8) { completions += 1 }
        let completedAccessible = await waitUntil { controller.isCompleted }
        #expect(completedAccessible)
        #expect(completions == 5)

        controller.cancelTasks()
    }

    @Test @MainActor func streamingRevealControllerCovers120HzDriveCatchupAndSettlePaths() async {
        let controller = ZDRStreamingRevealController(initialLength: 6, isStreaming: true)
        #expect(!controller.pacer.isCaughtUp)

        // Sync starts the 120 Hz ProMotion display driver
        controller.sync(totalLength: 6, isStreaming: true, reduceMotion: false)
        #expect(controller.displayDriver.isActive)

        // Manual frame steps advance the cursor and auto-stop once caught up
        controller.handleDisplayFrame(timestamp: 100.0)
        let afterFirstTick = controller.pacer.revealedGlyphCursor
        #expect(afterFirstTick > 0)

        var ts = 100.0
        for _ in 0..<80 where controller.displayDriver.isActive {
            ts += StreamingRevealTimeline.proMotionFrameInterval
            controller.handleDisplayFrame(timestamp: ts)
        }
        #expect(controller.pacer.isCaughtUp)
        #expect(!controller.displayDriver.isActive)

        // New tokens restart the driver seamlessly
        controller.sync(totalLength: 24, isStreaming: true, reduceMotion: false)
        #expect(controller.displayDriver.isActive)

        // Wait briefly for real CADisplayLink frames to advance in Simulator
        let progressed = await waitUntil(timeoutSeconds: 0.6) {
            controller.pacer.revealedGlyphCursor > 6.5
        }
        #expect(progressed)

        // Immediate settle stops driver and marks all glyphs settled
        controller.settleAllImmediately(totalLength: 30)
        #expect(controller.pacer.isCaughtUp)
        #expect(controller.pacer.settledGlyphCount == 30)
        #expect(!controller.displayDriver.isActive)

        // Reduce motion keeps driver stopped even while streaming
        controller.sync(totalLength: 42, isStreaming: true, reduceMotion: true)
        #expect(controller.pacer.isCaughtUp)
        #expect(!controller.displayDriver.isActive)

        controller.stopAll()
        #expect(!controller.displayDriver.isActive)
    }
}
