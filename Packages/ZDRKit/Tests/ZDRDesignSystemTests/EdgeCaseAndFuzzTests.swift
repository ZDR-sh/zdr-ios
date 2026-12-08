import CoreGraphics
import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import ZDRDesignSystem

@Suite("ZDRDesignSystem Edge Cases, Fuzzing & Lifecycle", .serialized)
struct EdgeCaseAndFuzzTests {
    @MainActor
    private func waitUntil(
        timeoutSeconds: TimeInterval = 6.0,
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

    // MARK: - 1. Unicode / Italian / Emoji / Ligature Streaming Reveal Safety

    @Test func fluidRevealRendererMapsProportionalSlicesWithoutClippingFinalGlyph() {
        // Empty layout immediately resolves to fully revealed fast path
        let emptyRenderer = ZDRFluidRevealRenderer(
            revealedGlyphCursor: 4,
            settledGlyphCount: 0,
            expectedGlyphCount: 10
        )
        #expect(emptyRenderer.mappedFrontier(layoutSliceCount: 0).isFullyRevealed)

        // Logically settled cursor hits fast path even when caller leaves isFullyRevealed == false
        let logicallySettled = ZDRFluidRevealRenderer(
            revealedGlyphCursor: 25,
            settledGlyphCount: 25,
            tailBoundary: 0,
            tailHead: 25,
            expectedGlyphCount: 25,
            isFullyRevealed: false
        )
        let settledFrontier = logicallySettled.mappedFrontier(layoutSliceCount: 29)
        #expect(settledFrontier.isFullyRevealed)
        #expect(settledFrontier.settledCount == 29)

        // Explicit isFullyRevealed fast path
        let fastPath = ZDRFluidRevealRenderer(
            revealedGlyphCursor: 0,
            settledGlyphCount: 0,
            expectedGlyphCount: 12,
            isFullyRevealed: true
        )
        #expect(fastPath.mappedFrontier(layoutSliceCount: 14).isFullyRevealed)

        // Ratio sweep covering:
        // - IEEE-754 truncation traps (49->50, 29->30, 7->11, 3->5: Italian NFD accents / ZWJ emoji)
        // - Ligature compression (50->46, 20->15: fi/fl/ffi/->)
        // - Identity ratio (24->24)
        let ratioCases: [(expected: Int, slices: Int)] = [
            (49, 50),
            (29, 30),
            (7, 11),
            (3, 5),
            (18, 26),
            (50, 46),
            (20, 15),
            (24, 24)
        ]

        for pair in ratioCases {
            var pacer = StreamingGlyphCursor(
                initialCount: pair.expected,
                isStreaming: true,
                reduceMotion: false
            )
            // Force active sweep when expected > maxInitialRevealCount
            if pacer.isCaughtUp {
                pacer = StreamingGlyphCursor(initialCount: 0, isStreaming: true, reduceMotion: false)
                pacer.updateTarget(pair.expected, isStreaming: true, reduceMotion: false)
            }

            var prevOpacities = Array(repeating: 0.0, count: pair.slices)
            var frames = 0
            while !pacer.isCaughtUp && frames < 240 {
                _ = pacer.step(dt: StreamingRevealTimeline.proMotionFrameInterval)
                frames += 1

                let renderer = ZDRFluidRevealRenderer(
                    revealedGlyphCursor: pacer.revealedGlyphCursor,
                    settledGlyphCount: pacer.settledGlyphCount,
                    tailBoundary: pacer.tailBoundary,
                    tailHead: pacer.tailHead,
                    expectedGlyphCount: pair.expected,
                    featherWidth: pacer.featherWidth,
                    isFullyRevealed: pacer.isCaughtUp
                )
                let frontier = renderer.mappedFrontier(layoutSliceCount: pair.slices)

                for sliceIndex in 0..<pair.slices {
                    let opacity: Double
                    if frontier.isFullyRevealed {
                        opacity = 1.0
                    } else {
                        opacity = StreamingRevealTimeline.featherOpacity(
                            glyphIndex: sliceIndex,
                            settledCount: frontier.settledCount,
                            cursor: frontier.cursor,
                            tailBoundary: frontier.tailBoundary,
                            tailHead: frontier.tailHead,
                            featherWidth: pacer.featherWidth
                        )
                    }
                    #expect(
                        opacity + 1e-9 >= prevOpacities[sliceIndex],
                        "Non-monotonic opacity on slice \(sliceIndex) for \(pair)"
                    )
                    prevOpacities[sliceIndex] = opacity
                }
            }

            #expect(pacer.isCaughtUp, "Cursor failed to settle for \(pair)")
            // Verify final slice reached full opacity 1.0
            #expect(
                abs((prevOpacities.last ?? 0.0) - 1.0) < 1e-6,
                "Final slice clipped at \(prevOpacities.last ?? -1) for \(pair)"
            )
        }

        // Verify tail-settle right before final frame reaches opacity 1.0 on the LAST slice
        // for the 49->50 IEEE-754 rounding case
        let nearEnd = ZDRFluidRevealRenderer(
            revealedGlyphCursor: 49.0,
            settledGlyphCount: 45,
            tailBoundary: 49,
            tailHead: 49.0 + 9.0,
            expectedGlyphCount: 49,
            featherWidth: 9.0,
            isFullyRevealed: false
        )
        let nearEndFrontier = nearEnd.mappedFrontier(layoutSliceCount: 50)
        #expect(nearEndFrontier.tailBoundary == 50)
        let lastSliceOpacity = StreamingRevealTimeline.featherOpacity(
            glyphIndex: 49,
            settledCount: nearEndFrontier.settledCount,
            cursor: nearEndFrontier.cursor,
            tailBoundary: nearEndFrontier.tailBoundary,
            tailHead: nearEndFrontier.tailHead,
            featherWidth: 9.0
        )
        #expect(lastSliceOpacity == 1.0)

        // Overshoot cursor with ligature compression still reaches 1.0 on final slice
        let compressedOvershoot = ZDRFluidRevealRenderer(
            revealedGlyphCursor: 109.0,
            settledGlyphCount: 95,
            expectedGlyphCount: 100,
            featherWidth: 9.0,
            isFullyRevealed: false
        )
        let compressedFrontier = compressedOvershoot.mappedFrontier(layoutSliceCount: 80)
        #expect(compressedFrontier.cursor >= 89.0)
        #expect(
            StreamingRevealTimeline.featherOpacity(
                glyphIndex: 79,
                settledCount: compressedFrontier.settledCount,
                cursor: compressedFrontier.cursor,
                featherWidth: 9.0
            ) == 1.0
        )

        // Direct slice indexing when expectedGlyphCount == 0 includes settledCount in maxReachableHead
        let directRenderer = ZDRFluidRevealRenderer(
            revealedGlyphCursor: 0.0,
            settledGlyphCount: 6,
            expectedGlyphCount: 0,
            isFullyRevealed: false
        )
        let directFrontier = directRenderer.mappedFrontier(layoutSliceCount: 10)
        #expect(directFrontier.settledCount == 6)
        #expect(directFrontier.maxReachableHead >= 6.0)
    }

    @Test func streamingDeltaSegmenterHandlesGapBetweenSettledAndActiveChunk() {
        var seg = StreamingDeltaSegmenter(initialLength: 4, isStreaming: true, now: 1.0)
        // Commit second chunk after expiry so first chunk settles to 4 and second starts at 4
        seg.commitRange(upTo: 8, at: 1.05)
        seg.pruneExpired(at: 1.18) // chunk 0..4 expires -> settledLength = 4, chunk 4..8 stays
        // Shrink below settled? No, test segments with settled == 2 via fresh chunk past settled
        let segments = seg.segments(totalLength: 10)
        #expect(segments == [
            .settled(0..<4),
            .revealing(4..<8, appearedAt: 1.05),
            .pendingTail(8..<10)
        ])

        // Construct a scenario with a gap between settled and chunkStart by ingesting shrink then commit
        var gapSeg = StreamingDeltaSegmenter(initialLength: 10, isStreaming: true, now: 0.0)
        _ = gapSeg.ingest(newLength: 15, isStreaming: true, reduceMotion: false, now: 0.05)
        // First chunk (0..<10) expires at 0.20, leaving 10..<15; next shrink clamps settledLength to 8 if total shrinks
        _ = gapSeg.ingest(newLength: 12, isStreaming: true, reduceMotion: false, now: 0.06)
        #expect(gapSeg.segments(totalLength: 12).count >= 1)
    }

    @Test @MainActor func displayDriverAndRevealControllerStopOnCatchupAndDeinitWithoutRetainCycles() {
        // 1. Display driver stops cleanly and produces zero ticks after stop
        var ticks = 0
        weak var weakDriver: ZDRProMotionDisplayDriver?
        do {
            let driver = ZDRProMotionDisplayDriver { _ in
                ticks += 1
            }
            weakDriver = driver
            driver.start()
            #expect(driver.isActive)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
            driver.stop()
            #expect(!driver.isActive)
            let countAfterStop = ticks
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
            #expect(ticks == countAfterStop)
            // Restart and drop strong reference while active -> deinit MUST invalidate CADisplayLink with zero leak
            driver.start()
            #expect(driver.isActive)
        }
        #expect(weakDriver == nil)
        let ticksAfterDeinit = ticks
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
        #expect(ticks == ticksAfterDeinit)

        // 2. Reveal controller stops driver immediately on catchup and deallocates cleanly while active
        weak var weakController: ZDRStreamingRevealController?
        weak var weakOwnedDriver: ZDRProMotionDisplayDriver?
        do {
            let controller = ZDRStreamingRevealController(initialLength: 12, isStreaming: true)
            weakController = controller
            weakOwnedDriver = controller.displayDriver
            controller.sync(totalLength: 12, isStreaming: true, reduceMotion: false)
            #expect(controller.displayDriver.isActive)

            var ts = 500.0
            for _ in 0..<120 where controller.displayDriver.isActive {
                ts += StreamingRevealTimeline.proMotionFrameInterval
                controller.handleDisplayFrame(timestamp: ts)
            }
            #expect(controller.pacer.isCaughtUp)
            #expect(!controller.displayDriver.isActive)

            // Re-activate and drop strong reference -> must deallocate cleanly
            controller.sync(totalLength: 40, isStreaming: true, reduceMotion: false)
            #expect(controller.displayDriver.isActive)
        }
        #expect(weakController == nil)
        #expect(weakOwnedDriver == nil)
    }

    // MARK: - 2. CodeBlockWell Indentation Wrapping (AX2 P2 Fix)

    @Test @MainActor func codeBlockWellWrapPreservingIndentationProtectsLeadingIndentAndRawCode() {
        // Empty line preserves blank line height
        let empty = CodeBlockWell.wrapPreservingIndentation(AttributedString(""))
        #expect(String(empty.characters) == " ")

        // Unindented line returns verbatim
        let plain = CodeSyntaxHighlighter.highlight(code: "let value = 42", language: "swift")
        let wrappedPlain = CodeBlockWell.wrapPreservingIndentation(plain)
        #expect(wrappedPlain == plain)

        // 4-space indented Swift line converts ONLY leading spaces to NBSP, keeps interior spaces breakable & colors intact
        let rawLine = "    scheduleReconnect(after: exponentialBackoff(attempt))"
        let highlighted = CodeSyntaxHighlighter.highlight(code: rawLine, language: "swift")
        let wrapped = CodeBlockWell.wrapPreservingIndentation(highlighted)
        let wrappedString = String(wrapped.characters)

        #expect(wrappedString.hasPrefix("\u{00A0}\u{00A0}\u{00A0}\u{00A0}scheduleReconnect"))
        #expect(wrappedString.contains("after: exponentialBackoff"))
        #expect(!wrappedString.contains("\u{00A0}exponentialBackoff"))
        #expect(wrappedString.count == rawLine.count)

        // Verify syntax highlighting color on `scheduleReconnect` survived intact
        let fnRange = wrapped.range(of: "scheduleReconnect")
        #expect(fnRange != nil)
        if let fnRange {
            #expect(wrapped[fnRange].foregroundColor == ZDRColor.codeFunction)
        }

        // Tab indentation converts to 4 non-breaking spaces while keeping keyword color
        let tabbed = CodeSyntaxHighlighter.highlight(code: "\treturn result", language: "swift")
        let wrappedTab = CodeBlockWell.wrapPreservingIndentation(tabbed)
        #expect(String(wrappedTab.characters) == "\u{00A0}\u{00A0}\u{00A0}\u{00A0}return result")
        if let kwRange = wrappedTab.range(of: "return") {
            #expect(wrappedTab[kwRange].foregroundColor == ZDRColor.codeKeyword)
        }

        // Whitespace-only line converts all leading spaces cleanly
        let spacesOnly = CodeBlockWell.wrapPreservingIndentation(AttributedString("   "))
        #expect(String(spacesOnly.characters) == "\u{00A0}\u{00A0}\u{00A0}")

        // Raw code passed to CodeBlockWell is never mutated by display wrapping
        let rawCode = "func connect() {\n    scheduleReconnect(after: 1.5)\n}"
        var copiedValue: String?
        let well = CodeBlockWell(language: "swift", code: rawCode) { copied in
            copiedValue = copied
        }
        #expect(well.code == rawCode)
        #expect(!well.code.contains("\u{00A0}"))
        well.onCopy?(well.code)
        #expect(copiedValue == rawCode)
    }

    @Test @MainActor func codeBlockWellExtractWrappedIndentationEliminatesOrphanBlankLinesAndHyphenation() {
        // Empty line preserves blank line height with zero indent and disabled hyphenation
        let empty = CodeBlockWell.extractWrappedIndentation(AttributedString(""))
        #expect(empty.indentColumns == 0)
        #expect(String(empty.trimmed.characters) == " ")
        #expect(empty.trimmed.languageIdentifier == "zxx")

        // Whitespace-only line collapses cleanly without dangling empty indent
        let spacesOnly = CodeBlockWell.extractWrappedIndentation(AttributedString("    \t  "))
        #expect(spacesOnly.indentColumns == 0)
        #expect(String(spacesOnly.trimmed.characters) == " ")

        // Unindented identifier keeps 0 indent, exact text, and disables auto-hyphenation
        let unindented = CodeSyntaxHighlighter.highlight(code: "zeroizeSessionBuffers()", language: "swift")
        let extractedUnindented = CodeBlockWell.extractWrappedIndentation(unindented)
        #expect(extractedUnindented.indentColumns == 0)
        #expect(String(extractedUnindented.trimmed.characters) == "zeroizeSessionBuffers()")
        #expect(extractedUnindented.trimmed.languageIdentifier == "zxx")

        // 4-space indented long call strips leading whitespace so first token starts flush on gutter baseline
        let indentedRaw = "    scheduleReconnect(delaySeconds: 1.5)"
        let highlighted = CodeSyntaxHighlighter.highlight(code: indentedRaw, language: "swift")
        let extracted = CodeBlockWell.extractWrappedIndentation(highlighted, maxColumns: 6)
        #expect(extracted.indentColumns == 4)
        #expect(String(extracted.trimmed.characters) == "scheduleReconnect(delaySeconds: 1.5)")
        #expect(!String(extracted.trimmed.characters).hasPrefix(" "))
        #expect(!String(extracted.trimmed.characters).hasPrefix("\u{00A0}"))
        if let fnRange = extracted.trimmed.range(of: "scheduleReconnect") {
            #expect(extracted.trimmed[fnRange].foregroundColor == ZDRColor.codeFunction)
        }

        // Tabs count as 4 columns each and cap cleanly at maxColumns for narrow AX2 viewports
        let deepTabs = CodeSyntaxHighlighter.highlight(code: "\t\t  return true", language: "swift")
        let cappedAX = CodeBlockWell.extractWrappedIndentation(deepTabs, maxColumns: 6)
        #expect(cappedAX.indentColumns == 6)
        #expect(String(cappedAX.trimmed.characters) == "return true")
        if let kwRange = cappedAX.trimmed.range(of: "return") {
            #expect(cappedAX.trimmed[kwRange].foregroundColor == ZDRColor.codeKeyword)
        }

        let uncappedDefault = CodeBlockWell.extractWrappedIndentation(deepTabs)
        #expect(uncappedDefault.indentColumns == 8)

        // Negative cap clamps safely to 0
        let zeroCap = CodeBlockWell.extractWrappedIndentation(highlighted, maxColumns: -4)
        #expect(zeroCap.indentColumns == 0)
        #expect(String(zeroCap.trimmed.characters) == "scheduleReconnect(delaySeconds: 1.5)")

        // Indentation column config scales cleanly between standard and AX sizes
        let stdCfg = CodeBlockWell.wrappedIndentConfig(isAccessibilitySize: false, gutterDigitWidth: 8)
        #expect(stdCfg.maxColumns == 8 && stdCfg.columnWidth == 8)
        let axCfg = CodeBlockWell.wrappedIndentConfig(isAccessibilitySize: true, gutterDigitWidth: 18)
        #expect(axCfg.maxColumns == 6 && axCfg.columnWidth == 11)

        // Raw code passed to Copy is never mutated
        let qaCode = """
        // Preserve session across transient Wi-Fi sleep drops
        guard reason == .explicitBurn else {
            scheduleReconnect(delaySeconds: 1.5)
            return
        }
        zeroizeSessionBuffers()
        """
        var copied: String?
        let well = CodeBlockWell(language: "swift", code: qaCode) { copied = $0 }
        well.onCopy?(well.code)
        #expect(copied == qaCode)
    }

    // MARK: - 3. Parser, Math & Cache Hardening

    @Test func mathFormatterRejectsCurrencyAndShellVariablesWhilePreservingInlineMath() {
        let nonMathInputs = [
            "$5",
            "$100 to $200",
            "$4.50 and $9.99",
            "\u{20AC}10 / $12",
            "$50-$100",
            "Raise $50k-$100k or $2.5M$ in funding",
            "$HOME and $PATH",
            "$HOME/$PATH",
            "$HOME:$PATH",
            "$FOO=$BAR",
            "${HOME}/${PATH}",
            "Export $USER,$SHELL to env",
            "Identifier foo$bar$baz stays prose",
            "Unbalanced $alpha + beta without close",
            "Trailing dollar sign alone $",
            "Nested ``code with `tick` and $x^2$`` stays code"
        ]

        for sample in nonMathInputs {
            let parts = ZDRMathFormatter.splitInlineMath(sample)
            let hasMath = parts.contains {
                if case .math = $0 { return true }
                return false
            }
            #expect(!hasMath, "Falsely triggered math mode on: \(sample)")
        }

        // Genuine inline math must still split crisply even next to currency / shell vars / nested code
        let mixedCurrencyAndMath = ZDRMathFormatter.splitInlineMath(
            "From $100 to $200, plus $x^2 + y^2 = r^2$ and $\\alpha + \\beta$!"
        )
        #expect(mixedCurrencyAndMath == [
            .prose("From $100 to $200, plus "),
            .math("x^2 + y^2 = r^2"),
            .prose(" and "),
            .math("\\alpha + \\beta"),
            .prose("!")
        ])

        let mixedShellAndMath = ZDRMathFormatter.splitInlineMath(
            "Compare $HOME ($\\alpha + \\beta$) and $100+($x^2$)."
        )
        let extractedMath = mixedShellAndMath.compactMap { segment -> String? in
            if case let .math(tex) = segment { return tex }
            return nil
        }
        #expect(extractedMath == ["\\alpha + \\beta", "x^2"])

        let nestedCodeThenMath = ZDRMathFormatter.splitInlineMath(
            "Use ``a `b` $not_math$`` with $y^2$."
        )
        #expect(nestedCodeThenMath == [
            .prose("Use ``a `b` $not_math$`` with "),
            .math("y^2"),
            .prose(".")
        ])

        // Whitespace before TeX brace groups & embedded double-quotes inside triple-quoted strings
        #expect(ZDRMathFormatter.format("\\frac {a} {b}") == "a/b")
        let tripleWithInnerDouble = "\"\"\"hello \"\" world\"\"\""
        let hiTriple = CodeSyntaxHighlighter.highlight(code: tripleWithInnerDouble, language: "swift")
        #expect(String(hiTriple.characters) == tripleWithInnerDouble)
    }

    @Test func markdownParserHardensStreamingArtifactsTablesEmptyConstructsAndHugeInputs() {
        // 1. Empty input
        #expect(EditorialMarkdownParser.parse("").isEmpty)

        // 2. Unclosed code fences, tilde fences, 4-backtick nested fences, info strings, and inline triple backticks
        let nestedFenceDoc = """
        ````markdown
        ```swift
        let inner = 1
        ```
        ````

        ~~~python title="app.py"
        print("hi")
        ~~~

        ```rust extra-info
        fn unclosed() {
        """
        let fenceBlocks = EditorialMarkdownParser.parse(nestedFenceDoc)
        #expect(fenceBlocks.count == 3)
        #expect(fenceBlocks[0].kind == .codeBlock(language: "markdown", code: "```swift\nlet inner = 1\n```"))
        #expect(fenceBlocks[1].kind == .codeBlock(language: "python", code: "print(\"hi\")"))
        #expect(fenceBlocks[2].kind == .codeBlock(language: "rust", code: "fn unclosed() {"))

        // Inline triple backticks with closing ticks on same line are prose, not a fence opening
        let inlineTriple = EditorialMarkdownParser.parse("```inline``` prose")
        #expect(inlineTriple.first?.kind == .paragraph("```inline``` prose"))

        // 3. Unclosed & empty display math blocks mid-stream
        #expect(EditorialMarkdownParser.parse("$$").isEmpty)
        #expect(EditorialMarkdownParser.parse("$$   $$").isEmpty)
        #expect(EditorialMarkdownParser.parse("\\[ \\]").isEmpty)
        #expect(EditorialMarkdownParser.parse("$$\n").isEmpty)
        let partialMath = EditorialMarkdownParser.parse("\\[\n\\alpha + \\beta")
        #expect(partialMath.first?.kind == .mathBlock("\\alpha + \\beta"))

        // 4. Tables: escaped pipes, uneven columns, missing cells, empty body, malformed separators, >maxTableColumns
        let tableDoc = """
        | Op | Formula | Notes |
        | :--- | :---: | ---: |
        | Or | a \\| b | ok |
        | Short |
        | Extra | 1 | 2 | 3 | 4 |
        """
        let tableBlocks = EditorialMarkdownParser.parse(tableDoc)
        guard case let .table(parsedTable) = tableBlocks.first?.kind else {
            Issue.record("Expected table block")
            return
        }
        #expect(parsedTable.headers == ["Op", "Formula", "Notes"])
        #expect(parsedTable.rows.count == 3)
        #expect(parsedTable.rows[0] == ["Or", "a | b", "ok"])
        #expect(parsedTable.rows[1] == ["Short", "", ""])
        #expect(parsedTable.rows[2] == ["Extra", "1", "2"])

        // Zero-row streaming table (header + separator arrived, rows pending)
        let headerOnlyTable = EditorialMarkdownParser.parse("| Key | Value |\n| --- | --- |")
        if case let .table(t) = headerOnlyTable.first?.kind {
            #expect(t.headers == ["Key", "Value"])
            #expect(t.rows.isEmpty)
        } else {
            Issue.record("Expected header-only streaming table")
        }

        // Malformed separators & all-empty headers fall back safely to paragraph
        let malformedTables = [
            "| A | B |\n| --- |",
            "| A | B |\n| -:- | --- |",
            "| A | B |\n| : | --- |",
            "|   |   |\n| --- | --- |",
            "| " + (0..<40).map { "C\($0)" }.joined(separator: " | ") + " |\n| "
                + Array(repeating: "---", count: 40).joined(separator: " | ") + " |"
        ]
        for badTable in malformedTables {
            let parsed = EditorialMarkdownParser.parse(badTable)
            let producedTable = parsed.contains {
                if case .table = $0.kind { return true }
                return false
            }
            #expect(!producedTable, "Malformed table should fall back to paragraph: \(badTable.prefix(40))")
        }

        // 5. Empty headings, blockquotes, checklists
        let emptyConstructs = """
        #
        ###

        >
        >

        > First line
        >
        > Second line

        - [ ]
        - [x]
        - [X] Checked
        """
        let emptyBlocks = EditorialMarkdownParser.parse(emptyConstructs)
        // Empty headings become paragraphs (`#`, `###`), empty blockquote is skipped, real blockquote kept, empty checklists parsed
        #expect(!emptyBlocks.contains {
            if case let .blockquote(text) = $0.kind { return text.isEmpty }
            return false
        })
        #expect(emptyBlocks.contains {
            if case let .blockquote(text) = $0.kind { return text == "First line\n\nSecond line" }
            return false
        })
        let checklists = emptyBlocks.compactMap { block -> [MarkdownChecklistItem]? in
            if case let .checklist(items) = block.kind { return items }
            return nil
        }.first
        #expect(checklists == [
            MarkdownChecklistItem(depth: 0, isChecked: false, text: ""),
            MarkdownChecklistItem(depth: 0, isChecked: true, text: ""),
            MarkdownChecklistItem(depth: 0, isChecked: true, text: "Checked")
        ])

        // 6. Huge adversarial inputs (> 100 KB) execute via bounded fast fallback without freezing
        let hugeMultiline = String(repeating: "| col1 | col2 | **bold** $x^2$ |\n", count: 3_600)
        #expect(hugeMultiline.utf8.count > EditorialMarkdownParser.maxParsedBytes)
        let startMulti = ContinuousClock().now
        let hugeMultiBlocks = EditorialMarkdownParser.parse(hugeMultiline)
        let elapsedMulti = startMulti.duration(to: ContinuousClock().now)
        #expect(!hugeMultiBlocks.isEmpty)
        #expect(hugeMultiBlocks.count <= EditorialMarkdownParser.maxFallbackBlocks)
        #expect(elapsedMulti < .seconds(1))

        // Huge single line with NO newlines and adversarial inline syntax
        let hugeSingleLine = String(repeating: "`$*a", count: 30_000)
        #expect(hugeSingleLine.utf8.count > EditorialMarkdownParser.maxParsedBytes)
        let hugeSingleBlocks = EditorialMarkdownParser.parse(hugeSingleLine)
        #expect(!hugeSingleBlocks.isEmpty)
        #expect(hugeSingleBlocks.count <= EditorialMarkdownParser.maxFallbackBlocks)

        // Oversized inline string bypasses Markdown/math parser cleanly
        let hugeInline = String(repeating: "**bold** $x^2$ ", count: 1_400)
        #expect(hugeInline.utf8.count > EditorialMarkdownView.maxInlineParsedBytes)
        let plainAttr = EditorialMarkdownView.parseInlineAttributed(hugeInline)
        #expect(String(plainAttr.characters) == hugeInline)
        #expect(EditorialMarkdownView.parseInlineAttributed("").characters.isEmpty)
    }

    @Test func streamingPrefixFuzzNeverCrashesOrHangs() {
        let corpus = """
        # Streaming Report
        Budget is $100 to $200 ($4.50 and $9.99) using $HOME/$PATH and $x^2 + y^2 = r^2$.

        > Quote line
        >

        - [ ] First task
        - [x]

        | Col A | Col B |
        | :--- | ---: |
        | x \\| y | 10 |
        | only one |

        $$
        \\frac{a + b}{c} = \\alpha
        $$

        ````swift
        ```
        let s = "hello"
        ```
        ````
        """

        // Sweep prefix lengths stepping through every tricky boundary
        var offset = 1
        while offset <= corpus.count {
            let prefix = String(corpus.prefix(offset))
            let blocks = EditorialMarkdownParser.parse(prefix)
            for block in blocks {
                switch block.kind {
                case let .paragraph(text), let .blockquote(text), let .heading(_, text):
                    _ = EditorialMarkdownView.parseInlineAttributed(text)
                case let .mathBlock(tex):
                    _ = ZDRMathFormatter.format(tex)
                case let .codeBlock(lang, code):
                    let lines = CodeSyntaxHighlighter.highlightLines(code: code, language: lang)
                    for line in lines {
                        _ = CodeBlockWell.wrapPreservingIndentation(line)
                    }
                case let .table(table):
                    for row in table.rows {
                        #expect(row.count == table.headers.count)
                    }
                default:
                    break
                }
            }
            offset += 5
        }
    }

    @Test func markdownCacheClearAllWipesAllFourCachesAndSkipsHugeKeys() {
        let cache = ZDRMarkdownCache(countLimit: 64)
        let md = "# Burn Verification\n\nSecret **content** with $x^2$."
        let inline = "Secret **inline** with `code`"
        let code = "let secret = 42\nprint(secret)"

        _ = cache.blocks(for: md)
        _ = cache.inlineAttributed(inline, baseFontKey: "prose")
        _ = cache.highlightedCode(code, language: "swift", colorScheme: .dark, isHighContrast: false)
        _ = cache.highlightedLines(code, language: "swift", colorScheme: .dark, isHighContrast: false)

        // All 4 caches populated
        #expect(cache.cachedBlocks(for: md) != nil)
        #expect(cache.cachedInlineAttributed(inline, baseFontKey: "prose") != nil)
        #expect(cache.cachedHighlightedCode(code, language: "swift", colorScheme: .dark, isHighContrast: false) != nil)
        #expect(cache.cachedHighlightedLines(code, language: "swift", colorScheme: .dark, isHighContrast: false) != nil)

        // clearAll() wipes ALL 4 caches with zero RAM residue
        cache.clearAll()
        #expect(cache.cachedBlocks(for: md) == nil)
        #expect(cache.cachedInlineAttributed(inline, baseFontKey: "prose") == nil)
        #expect(cache.cachedHighlightedCode(code, language: "swift", colorScheme: .dark, isHighContrast: false) == nil)
        #expect(cache.cachedHighlightedLines(code, language: "swift", colorScheme: .dark, isHighContrast: false) == nil)

        // Oversized > 100 KB markdown parses cleanly without pinning huge NSString keys in blockCache
        let huge = String(repeating: "line of text\n", count: 9_000)
        #expect(huge.utf8.count > EditorialMarkdownParser.maxParsedBytes)
        let parsedHuge = cache.blocks(for: huge)
        #expect(!parsedHuge.isEmpty)
        #expect(cache.cachedBlocks(for: huge) == nil)

        // Also verify ZDRMarkdownCache.shared.clearAll() works identically
        _ = ZDRMarkdownCache.shared.blocks(for: md)
        _ = ZDRMarkdownCache.shared.inlineAttributed(inline, baseFontKey: "prose")
        _ = ZDRMarkdownCache.shared.highlightedLines(code, language: "swift")
        ZDRMarkdownCache.shared.clearAll()
        #expect(ZDRMarkdownCache.shared.cachedBlocks(for: md) == nil)
        #expect(ZDRMarkdownCache.shared.cachedInlineAttributed(inline, baseFontKey: "prose") == nil)
        #expect(ZDRMarkdownCache.shared.cachedHighlightedCode(code, language: "swift") == nil)
        #expect(ZDRMarkdownCache.shared.cachedHighlightedLines(code, language: "swift") == nil)
    }

    @Test func editorialMarkdownHandleOpenURLRoutesSafeAndDiscardsUnsafe() throws {
        var opened: [URL] = []
        let safeURL = try #require(URL(string: "https://zdr.sh/security"))
        let unsafeURL = try #require(URL(string: "javascript:alert(1)"))

        let rUnsafe = EditorialMarkdownView.handleOpenURL(unsafeURL) { opened.append($0) }
        let rSafeHandled = EditorialMarkdownView.handleOpenURL(safeURL) { opened.append($0) }
        let rSafeNoHandler = EditorialMarkdownView.handleOpenURL(safeURL, onOpenSafeURL: nil)

        #expect(String(describing: rUnsafe).contains("discarded"))
        #expect(String(describing: rSafeHandled).contains("handled"))
        #expect(String(describing: rSafeNoHandler).contains("discarded"))
        #expect(opened == [safeURL])
    }

    // MARK: - 4. HoldToConfirm Drag-Off, A11y Fallback & Disappear Cleanup

    @Test @MainActor func holdToConfirmControllerPreventsReEngageAfterDragOffAndRecoversOnDisappear() async {
        let controller = ZDRHoldToConfirmController()
        var completions = 0

        // 1. Start hold -> drag off > 52pt cancels -> dragging BACK inside 52pt must NOT re-engage
        controller.handleDragChanged(
            translation: .zero,
            isDisabled: false,
            holdDurationMs: 5_000,
            clockHeadroomMs: 0,
            reduceMotion: false
        ) { completions += 1 }
        #expect(controller.isHolding)

        controller.handleDragChanged(
            translation: CGSize(width: 75, height: 0),
            isDisabled: false,
            holdDurationMs: 5_000,
            clockHeadroomMs: 0,
            reduceMotion: false
        ) { completions += 1 }
        #expect(!controller.isHolding)
        #expect(controller.didCancelCurrentDrag)
        #expect(!controller.showEarlyReleaseHint)

        // Dragging finger back to origin without lifting is ignored
        controller.handleDragChanged(
            translation: .zero,
            isDisabled: false,
            holdDurationMs: 5_000,
            clockHeadroomMs: 0,
            reduceMotion: false
        ) { completions += 1 }
        #expect(!controller.isHolding)
        #expect(controller.didCancelCurrentDrag)

        // Lifting finger clears didCancelCurrentDrag without showing early-release hint
        controller.handleDragEnded(reduceMotion: false)
        #expect(!controller.didCancelCurrentDrag)
        #expect(!controller.showEarlyReleaseHint)

        // 2. Mid-hold disappear (cancelTasks) resets isHolding & progress so control is never wedged
        controller.handleDragChanged(
            translation: .zero,
            isDisabled: false,
            holdDurationMs: 5_000,
            clockHeadroomMs: 0,
            reduceMotion: false
        ) { completions += 1 }
        #expect(controller.isHolding)
        let progressed = await waitUntil { controller.progress > 0.005 }
        #expect(progressed)
        #expect(!controller.isCompleted)

        controller.cancelTasks()
        #expect(!controller.isHolding)
        #expect(controller.progress == 0)
        #expect(!controller.didCancelCurrentDrag)

        // Re-appearing control can immediately start a new hold
        controller.handleDragChanged(
            translation: .zero,
            isDisabled: false,
            holdDurationMs: 50,
            clockHeadroomMs: 0,
            reduceMotion: false
        ) { completions += 1 }
        #expect(controller.isHolding)
        let doneAfterReappear = await waitUntil { controller.isCompleted }
        #expect(doneAfterReappear)
        #expect(completions == 1)

        // 3. Accessible action paths (disabled, completed, 0ms instant, >0ms dialog)
        controller.handleAccessibleAction(isDisabled: false, holdDurationMs: 900, reduceMotion: false) { completions += 1 }
        #expect(!controller.showAccessibleConfirm) // already completed -> ignored

        controller.reset()
        #expect(!controller.isCompleted)
        #expect(!controller.showAccessibleConfirm)

        controller.handleAccessibleAction(isDisabled: true, holdDurationMs: 900, reduceMotion: false) { completions += 1 }
        #expect(!controller.showAccessibleConfirm)

        controller.handleAccessibleAction(isDisabled: false, holdDurationMs: 900, reduceMotion: false) { completions += 1 }
        #expect(controller.showAccessibleConfirm)

        controller.reset()
        #expect(!controller.showAccessibleConfirm)

        controller.handleAccessibleAction(isDisabled: false, holdDurationMs: 0, reduceMotion: true) { completions += 1 }
        #expect(controller.isCompleted)
        #expect(completions == 2)
    }

    // MARK: - 5. Live SwiftUI Rendering of Unicode Reveal, Paused Timelines & HoldToConfirm Actions

    #if canImport(UIKit)
    @Test @MainActor func renderUnicodeStreamingPausedTimelinesAndHoldToConfirmActions() async {
        let bounds = CGRect(x: 0, y: 0, width: 393, height: 852)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            let win = UIWindow(windowScene: scene)
            win.frame = bounds
            win.makeKeyAndVisible()
            window = win
        } else {
            let windowClass: UIView.Type = UIWindow.self
            guard let win = windowClass.init(frame: bounds) as? UIWindow else {
                Issue.record("Unable to create UIWindow")
                return
            }
            win.makeKeyAndVisible()
            window = win
        }
        defer {
            window.rootViewController = nil
        }

        // 1. Live Unicode / Italian NFD / ZWJ emoji / ligature CoreText rendering
        let italianNFD = "Perche\u{0301} e\u{0300} gia\u{0300} piu\u{0300} veloce: citta\u{0300}, caffe\u{0300}, universita\u{0300}."
        let zwjEmoji = "Family \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466} coder \u{1F469}\u{200D}\u{1F4BB} flag \u{1F1EE}\u{1F1F9}"
        let ligatures = "official offline workflow -> affine != difficult"
        let combined = "\(italianNFD) \(zwjEmoji) \(ligatures)"

        let unicodeView = VStack(alignment: .leading, spacing: 10) {
            // Active mid-frontier proportional mapping across Unicode/ZWJ/ligatures
            Text(combined)
                .textRenderer(
                    ZDRFluidRevealRenderer(
                        revealedGlyphCursor: Double(combined.count) * 0.65,
                        settledGlyphCount: combined.count / 3,
                        tailBoundary: combined.count / 2,
                        tailHead: Double(combined.count / 2) + 4.0,
                        expectedGlyphCount: combined.count,
                        featherWidth: 9.0,
                        isFullyRevealed: false
                    )
                )
            // Logically settled (hits frontier.isFullyRevealed fast path inside draw)
            Text(combined)
                .textRenderer(
                    ZDRFluidRevealRenderer(
                        revealedGlyphCursor: Double(combined.count),
                        settledGlyphCount: combined.count,
                        expectedGlyphCount: combined.count,
                        isFullyRevealed: false
                    )
                )
            // Wrapped AX2 indented CodeBlockWell & FullScreenCodeViewerSheet
            CodeBlockWell(
                language: "swift",
                code: "func connect() {\n    if retry {\n        scheduleReconnect(after: exponentialBackoff(attempt))\n    }\n}"
            )
            FullScreenCodeViewerSheet(
                language: "swift",
                code: "func connect() {\n    scheduleReconnect(after: exponentialBackoff(attempt))\n}",
                initialWrapped: true
            )
        }
        .padding()
        .environment(\.dynamicTypeSize, .accessibility2)
        .environment(\.colorScheme, .dark)

        let unicodeHost = UIHostingController(rootView: unicodeView)
        window.rootViewController = unicodeHost
        unicodeHost.loadViewIfNeeded()
        unicodeHost.view.frame = bounds
        unicodeHost.view.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(unicodeHost.view.bounds.width > 0)

        // 2. Live pause/resume transitions for TimelineView-backed components & MessageEntrance
        let animState = AnimationPauseHostModel()
        let pauseHost = UIHostingController(
            rootView: AnimationPauseHostView(model: animState)
                .environment(\.zdrHapticsEnabled, true)
        )
        window.rootViewController = pauseHost
        pauseHost.loadViewIfNeeded()
        pauseHost.view.frame = bounds
        pauseHost.view.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(40))

        // Pause everything -> zero background wakeups
        animState.isActive = false
        animState.shouldAnimateEntrance = false
        try? await Task.sleep(for: .milliseconds(40))

        // Resume everything
        animState.isActive = true
        try? await Task.sleep(for: .milliseconds(40))

        // 3. Mounted HoldToConfirmCapsule direct action & sensoryFeedback verification
        let holdController = ZDRHoldToConfirmController()
        var holdCompletions = 0
        let capsule = HoldToConfirmCapsule(
            title: "Hold to burn",
            holdDurationMs: 45,
            clockHeadroomMs: 0,
            isDestructive: true,
            controller: holdController,
            onComplete: { holdCompletions += 1 }
        )

        let holdHost = UIHostingController(
            rootView: VStack(spacing: 12) {
                capsule
                HoldToConfirmCapsule(
                    title: "Hold quiet",
                    holdDurationMs: 45,
                    clockHeadroomMs: 0,
                    isDestructive: false,
                    controller: holdController,
                    onComplete: {}
                )
                .environment(\.zdrHapticsEnabled, false)
            }
            .padding()
            .environment(\.zdrHapticsEnabled, true)
        )
        window.rootViewController = holdHost
        holdHost.loadViewIfNeeded()
        holdHost.view.frame = bounds
        holdHost.view.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(40))

        // Exercise tap -> early release hint, accessible action, drag changed/ended, full hold milestones & completion
        capsule.performTap(voiceOverOverride: false, reduceMotionOverride: false)
        #expect(holdController.showEarlyReleaseHint)

        capsule.performAccessibleConfirmAction(reduceMotionOverride: false)
        #expect(holdController.showAccessibleConfirm)
        try? await Task.sleep(for: .milliseconds(30))

        holdController.reset()
        capsule.performDragChanged(translation: .zero, reduceMotionOverride: false)
        #expect(holdController.isHolding)
        try? await Task.sleep(for: .milliseconds(20))
        capsule.performDragEnded(reduceMotionOverride: false)
        #expect(!holdController.isHolding)

        holdController.reset()
        capsule.performAccessibleDelayedCommit(reduceMotionOverride: false)
        let finished = await waitUntil(timeoutSeconds: 1.0) { holdController.isCompleted }
        #expect(finished)
        #expect(holdCompletions == 1)
        try? await Task.sleep(for: .milliseconds(40))

        // Also run a normal drag hold through 33%/66% milestones & completion to fire all 3 sensoryFeedback triggers
        holdController.reset()
        holdController.startHold(holdDurationMs: 50, clockHeadroomMs: 0, reduceMotion: false, pollMilliseconds: 8) {
            holdCompletions += 1
        }
        let milestoneDone = await waitUntil(timeoutSeconds: 1.0) { holdController.isCompleted }
        #expect(milestoneDone)
        #expect(holdController.pressTickCount >= 1)
        #expect(holdController.milestoneTickCount >= 2)
        #expect(holdController.successTickCount >= 2)
        try? await Task.sleep(for: .milliseconds(40))

        // 4. Live Copied/Saved transient feedback, AX2 wrap transition & reasoning collapse
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16))
        let samplePNG = renderer.image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }.pngData() ?? Data()

        let feedbackModel = InteractiveFeedbackHostModel()
        let feedbackHost = UIHostingController(
            rootView: InteractiveFeedbackHostView(model: feedbackModel, pngData: samplePNG)
        )
        window.rootViewController = feedbackHost
        feedbackHost.loadViewIfNeeded()
        feedbackHost.view.frame = bounds
        feedbackHost.view.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(40))

        // Trigger all transient feedback states while mounted so Copied/Saved UI & sensoryFeedback execute live
        feedbackModel.mathCopy.trigger(duration: 0.5)
        feedbackModel.codeCopy.trigger(duration: 0.5)
        feedbackModel.sheetCopy.trigger(duration: 0.5)
        feedbackModel.diffCopy.trigger(duration: 0.5)
        feedbackModel.toolCopy.trigger(duration: 0.5)
        feedbackModel.reasoningCopy.trigger(duration: 0.5)
        feedbackModel.imageSave.trigger(duration: 0.5)
        feedbackModel.dynamicType = .accessibility2
        feedbackModel.reasoningStreaming = false
        try? await Task.sleep(for: .milliseconds(50))

        // Exercise false-branch sensoryFeedback resets
        feedbackModel.hapticsEnabled = false
        feedbackModel.mathCopy.isActive = false
        feedbackModel.codeCopy.isActive = false
        feedbackModel.sheetCopy.isActive = false
        feedbackModel.diffCopy.isActive = false
        feedbackModel.toolCopy.isActive = false
        feedbackModel.reasoningCopy.isActive = false
        feedbackModel.imageSave.isActive = false
        feedbackModel.dynamicType = .large
        try? await Task.sleep(for: .milliseconds(40))
    }
    #endif
}

#if canImport(UIKit)
@Observable
@MainActor
private final class InteractiveFeedbackHostModel {
    let mathCopy = ZDRTransientFeedbackState()
    let codeCopy = ZDRTransientFeedbackState()
    let sheetCopy = ZDRTransientFeedbackState()
    let diffCopy = ZDRTransientFeedbackState()
    let toolCopy = ZDRTransientFeedbackState()
    let reasoningCopy = ZDRTransientFeedbackState()
    let imageSave = ZDRTransientFeedbackState()
    var dynamicType: DynamicTypeSize = .large
    var reasoningStreaming: Bool = true
    var hapticsEnabled: Bool = true
}

private struct InteractiveFeedbackHostView: View {
    let model: InteractiveFeedbackHostModel
    let pngData: Data

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                MathFormulaCard(tex: "x^2 + y^2 = r^2", copyFeedback: model.mathCopy)
                CodeBlockWell(
                    language: "swift",
                    code: "func run() {\n    let a = 1\n    let b = 2\n    let c = a + b\n}",
                    copyFeedback: model.codeCopy,
                    initiallyShowingFullScreen: true
                )
                FullScreenCodeViewerSheet(
                    language: "swift",
                    code: "let z = 9",
                    initialWrapped: true,
                    copyFeedback: model.sheetCopy
                )
                UnifiedDiffWell(
                    filePath: "Main.swift",
                    unifiedDiff: "@@ -1,2 +1,2 @@\n-let a = 1\n+let a = 2",
                    copyFeedback: model.diffCopy
                )
                CollapsibleToolRow(
                    title: "Checks",
                    status: .completed(summary: "OK"),
                    output: "All checks passed",
                    initiallyExpanded: true,
                    copyFeedback: model.toolCopy
                )
                ZDRReasoningDisclosure(
                    durationSeconds: 5,
                    reasoningText: "Checking every edge case thoroughly.",
                    isStreaming: model.reasoningStreaming,
                    initiallyExpanded: true,
                    copyFeedback: model.reasoningCopy
                )
                ZDRGeneratedImageCard(
                    prompt: "Minimal object",
                    styleLabel: "Editorial",
                    pngData: pngData,
                    isGenerating: false,
                    createdAt: Date().addingTimeInterval(-30),
                    saveFeedback: model.imageSave,
                    onTapImage: {},
                    onSave: {},
                    onRegenerate: {}
                )
            }
            .padding()
        }
        .environment(\.dynamicTypeSize, model.dynamicType)
        .environment(\.zdrHapticsEnabled, model.hapticsEnabled)
    }
}
@Observable
@MainActor
private final class AnimationPauseHostModel {
    var isActive: Bool = true
    var shouldAnimateEntrance: Bool = true
}

private struct AnimationPauseHostView: View {
    let model: AnimationPauseHostModel

    var body: some View {
        VStack(spacing: 12) {
            ZDRThinkingPulseMark(size: 14, isActive: model.isActive)
            ZDRThinkingShimmerText("Thinking", isActive: model.isActive)
            ZDRImageGeneratingCanvas(
                createdAt: Date().addingTimeInterval(-3),
                prompt: "Editorial study",
                styleLabel: "Sketch",
                isGenerating: model.isActive
            )
            ZDRVoiceWaveformView(
                audioLevel: 0.5,
                isListening: model.isActive,
                onStop: {}
            )
            Text("Entrance toggle")
                .zdrMessageEntrance(isUserMessage: true, shouldAnimateEntrance: model.shouldAnimateEntrance)
        }
        .padding()
    }
}
#endif
