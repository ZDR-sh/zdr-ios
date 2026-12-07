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

        // Drag start -> early release after >8% shows hint
        controller.handleDragChanged(translation: .zero, isDisabled: false, holdDurationMs: 400, clockHeadroomMs: 0, reduceMotion: false) { completions += 1 }
        #expect(controller.isHolding)
        let progressed = await waitUntil { controller.progress > 0.10 }
        #expect(progressed)
        controller.handleDragEnded(reduceMotion: false, hintDurationSeconds: 0.02)
        #expect(!controller.isHolding)
        #expect(controller.showEarlyReleaseHint)
        _ = await waitUntil { !controller.showEarlyReleaseHint }

        // Drag start -> drag far (>52pt) cancels without hint
        controller.handleDragChanged(translation: .zero, isDisabled: false, holdDurationMs: 400, clockHeadroomMs: 0, reduceMotion: false) { completions += 1 }
        controller.handleDragChanged(translation: CGSize(width: 80, height: 10), isDisabled: false, holdDurationMs: 400, clockHeadroomMs: 0, reduceMotion: false) { completions += 1 }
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

    @Test @MainActor func streamingRevealControllerCoversCoalesceCleanupAndSettlePaths() async {
        @MainActor final class LengthBox {
            var value: Int
            init(_ value: Int) { self.value = value }
        }

        let box = LengthBox(5)
        let controller = ZDRStreamingRevealController(initialLength: 5, isStreaming: true, revealDuration: 0.04)
        controller.handleAppear(shouldAnimate: true, isStreaming: true, revealDuration: 0.04)
        #expect(controller.displayDriver.isActive)

        // First commit sets lastCommitTime = now; immediate back-to-back delta triggers .scheduleCoalesce
        box.value = 10
        controller.handleContentChange(
            newLength: box.value,
            isStreaming: true,
            reduceMotion: false,
            revealDuration: 0.04,
            currentLengthProvider: { box.value }
        )
        box.value = 14
        controller.handleContentChange(
            newLength: box.value,
            isStreaming: true,
            reduceMotion: false,
            revealDuration: 0.04,
            currentLengthProvider: { box.value }
        )
        // Duplicate call while coalesceTask is pending hits guard cleanly
        controller.scheduleCoalescedCommit(delay: 0.01, isStreaming: true, revealDuration: 0.04, currentLengthProvider: { box.value })
        let coalesced = await waitUntil { controller.segmenter.committedLength == 14 }
        #expect(coalesced)

        // Direct commit after coalesce interval
        try? await Task.sleep(for: .milliseconds(20))
        box.value = 20
        controller.handleContentChange(
            newLength: box.value,
            isStreaming: true,
            reduceMotion: false,
            revealDuration: 0.04,
            currentLengthProvider: { box.value }
        )

        // No-change shrink path
        box.value = 18
        controller.handleContentChange(
            newLength: box.value,
            isStreaming: true,
            reduceMotion: false,
            revealDuration: 0.04,
            currentLengthProvider: { box.value }
        )

        // Commit pending when ending stream, then allow cleanup to settle and stop driver
        controller.commitPendingImmediately(totalLength: 22, isStreaming: false, reduceMotion: false, revealDuration: 0.04)
        let settled = await waitUntil { !controller.segmenter.hasActiveReveal && !controller.displayDriver.isActive }
        #expect(settled)

        // Schedule cleanup with no active chunks stops driver cleanly
        controller.scheduleCleanup(isStreaming: false, revealDuration: 0.04)
        #expect(!controller.displayDriver.isActive)

        // SettledAll path (reduceMotion: true)
        controller.handleContentChange(
            newLength: 30,
            isStreaming: true,
            reduceMotion: true,
            revealDuration: 0.04,
            currentLengthProvider: { 30 }
        )
        #expect(controller.segmenter.settledLength == 30)

        // Commit pending under reduceMotion
        controller.commitPendingImmediately(totalLength: 35, isStreaming: false, reduceMotion: true, revealDuration: 0.04)
        #expect(controller.segmenter.settledLength == 35)

        controller.stopAll()
    }
}
