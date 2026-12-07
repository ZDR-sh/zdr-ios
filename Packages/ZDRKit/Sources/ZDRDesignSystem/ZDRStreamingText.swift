import SwiftUI

// MARK: - Fluid Streaming Text Reveal (ProMotion 60-120 Hz)

/// Smoothly reveals freshly streamed words and phrases inline with a crisp
/// opacity + micro-rise (`offset(y: 3 -> 0)`) transition without ever flickering
/// or re-animating already-settled text.
///
/// Coalesces rapid incoming deltas (~35 ms) to keep 60-120 Hz ProMotion locked
/// with zero layout thrash. Under `accessibilityReduceMotion` (or when idle),
/// renders plain native `Text` immediately with zero animation overhead.
public struct StreamingTextRevealView: View {
    public let attributedText: AttributedString
    public let isStreaming: Bool
    public let revealDuration: TimeInterval
    public let riseOffset: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var settledLength: Int
    @State private var committedLength: Int
    @State private var activeChunks: [RevealChunk] = []
    @State private var lastCommitTime: TimeInterval = 0
    @State private var coalesceTask: Task<Void, Never>?
    @State private var cleanupTask: Task<Void, Never>?

    private static let coalesceInterval: TimeInterval = 0.035

    public init(
        attributedText: AttributedString,
        isStreaming: Bool = false,
        revealDuration: TimeInterval = 0.26,
        riseOffset: CGFloat = 3.0
    ) {
        self.attributedText = attributedText
        self.isStreaming = isStreaming
        self.revealDuration = revealDuration
        self.riseOffset = riseOffset

        let initialCount = attributedText.characters.count
        // If a brand-new short block appears mid-stream, animate its initial phrase;
        // if an existing longer block mounts (e.g. session load or LazyVStack recycle),
        // render settled immediately so history never flashes.
        let shouldRevealInitial = isStreaming && initialCount > 0 && initialCount <= 48
        if shouldRevealInitial {
            let now = Date().timeIntervalSinceReferenceDate
            self._settledLength = State(initialValue: 0)
            self._committedLength = State(initialValue: initialCount)
            self._activeChunks = State(initialValue: [
                RevealChunk(startOffset: 0, endOffset: initialCount, appearedAt: now)
            ])
            self._lastCommitTime = State(initialValue: now)
        } else {
            self._settledLength = State(initialValue: initialCount)
            self._committedLength = State(initialValue: initialCount)
        }
    }

    public init(
        text: String,
        isStreaming: Bool = false,
        revealDuration: TimeInterval = 0.26,
        riseOffset: CGFloat = 3.0
    ) {
        self.init(
            attributedText: AttributedString(text),
            isStreaming: isStreaming,
            revealDuration: revealDuration,
            riseOffset: riseOffset
        )
    }

    public var body: some View {
        let totalLength = attributedText.characters.count
        let shouldAnimate = !reduceMotion && (!activeChunks.isEmpty || (isStreaming && committedLength < totalLength))

        Group {
            if shouldAnimate {
                TimelineView(.animation(minimumInterval: nil, paused: activeChunks.isEmpty)) { context in
                    composedRevealText(totalLength: totalLength)
                        .textRenderer(
                            StreamingRevealTextRenderer(
                                now: context.date.timeIntervalSinceReferenceDate,
                                duration: revealDuration,
                                riseOffset: riseOffset
                            )
                        )
                }
            } else {
                Text(attributedText)
            }
        }
        .onAppear {
            if !activeChunks.isEmpty {
                scheduleCleanup()
            }
        }
        .onChange(of: attributedText) { _, newValue in
            handleContentChange(newLength: newValue.characters.count)
        }
        .onChange(of: isStreaming) { _, nowStreaming in
            if !nowStreaming {
                commitPendingImmediately(totalLength: attributedText.characters.count)
            }
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced {
                settleAllImmediately(totalLength: attributedText.characters.count)
            }
        }
        .onDisappear {
            coalesceTask?.cancel()
            cleanupTask?.cancel()
        }
    }

    private func composedRevealText(totalLength: Int) -> Text {
        let safeSettled = max(0, min(settledLength, totalLength))
        var segments: [Text] = []

        if safeSettled > 0, let slice = sliceAttributed(attributedText, from: 0, to: safeSettled) {
            segments.append(Text(slice))
        }

        var cursor = safeSettled
        for chunk in activeChunks {
            let chunkStart = max(cursor, min(chunk.startOffset, totalLength))
            let chunkEnd = max(chunkStart, min(chunk.endOffset, totalLength))
            guard chunkEnd > chunkStart else { continue }
            if chunkStart > cursor, let gap = sliceAttributed(attributedText, from: cursor, to: chunkStart) {
                segments.append(Text(gap))
            }
            if let slice = sliceAttributed(attributedText, from: chunkStart, to: chunkEnd) {
                segments.append(
                    Text(slice)
                        .customAttribute(StreamingRevealAttribute(appearedAt: chunk.appearedAt))
                )
            }
            cursor = chunkEnd
        }

        // Any newly arrived uncommitted tail waiting on the 35ms coalescer stays hidden
        // at opacity 0 (still laid out natively!) so container height never snaps backwards.
        if cursor < totalLength, let tail = sliceAttributed(attributedText, from: cursor, to: totalLength) {
            let farFuture = Date().timeIntervalSinceReferenceDate + 10.0
            segments.append(
                Text(tail)
                    .customAttribute(StreamingRevealAttribute(appearedAt: farFuture))
            )
        }

        guard let first = segments.first else {
            return Text(attributedText)
        }
        return segments.dropFirst().reduce(first) { partial, next in
            Text("\(partial)\(next)")
        }
    }

    private func sliceAttributed(_ source: AttributedString, from start: Int, to end: Int) -> AttributedString? {
        let chars = source.characters
        let count = chars.count
        guard start >= 0, end <= count, start < end else { return nil }
        let startIndex = chars.index(chars.startIndex, offsetBy: start)
        let endIndex = chars.index(chars.startIndex, offsetBy: end)
        return AttributedString(source[startIndex..<endIndex])
    }

    private func handleContentChange(newLength: Int) {
        if reduceMotion || !isStreaming {
            settleAllImmediately(totalLength: newLength)
            return
        }

        // Markdown delimiter closure (e.g. closing `**bold**`) can briefly keep or shrink
        // rendered character length; clamp cleanly without re-animating visible text.
        if newLength <= committedLength {
            settledLength = min(settledLength, newLength)
            committedLength = newLength
            activeChunks = activeChunks.compactMap { chunk in
                let clampedEnd = min(chunk.endOffset, newLength)
                guard clampedEnd > chunk.startOffset else { return nil }
                return RevealChunk(startOffset: chunk.startOffset, endOffset: clampedEnd, appearedAt: chunk.appearedAt)
            }
            return
        }

        let now = Date().timeIntervalSinceReferenceDate
        let elapsed = now - lastCommitTime
        if elapsed >= Self.coalesceInterval {
            commitRange(upTo: newLength, at: now)
        } else {
            scheduleCoalescedCommit(delay: Self.coalesceInterval - elapsed)
        }
    }

    private func scheduleCoalescedCommit(delay: TimeInterval) {
        guard coalesceTask == nil else { return }
        let clampedDelay = max(0.008, delay)
        coalesceTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(clampedDelay))
            coalesceTask = nil
            guard !Task.isCancelled else { return }
            let currentLength = attributedText.characters.count
            if currentLength > committedLength {
                commitRange(upTo: currentLength, at: Date().timeIntervalSinceReferenceDate)
            }
        }
    }

    private func commitPendingImmediately(totalLength: Int) {
        coalesceTask?.cancel()
        coalesceTask = nil
        if reduceMotion {
            settleAllImmediately(totalLength: totalLength)
            return
        }
        if totalLength > committedLength {
            commitRange(upTo: totalLength, at: Date().timeIntervalSinceReferenceDate)
        } else {
            scheduleCleanup()
        }
    }

    private func commitRange(upTo newLength: Int, at now: TimeInterval) {
        pruneExpiredChunks(at: now)
        let start = min(committedLength, newLength)
        guard newLength > start else { return }

        activeChunks.append(
            RevealChunk(startOffset: start, endOffset: newLength, appearedAt: now)
        )
        committedLength = newLength
        lastCommitTime = now
        scheduleCleanup()
    }

    private func pruneExpiredChunks(at now: TimeInterval) {
        var nextSettled = settledLength
        var remaining: [RevealChunk] = []
        remaining.reserveCapacity(activeChunks.count)

        for chunk in activeChunks {
            if now - chunk.appearedAt >= revealDuration {
                nextSettled = max(nextSettled, chunk.endOffset)
            } else {
                remaining.append(chunk)
            }
        }
        settledLength = nextSettled
        activeChunks = remaining
    }

    private func scheduleCleanup() {
        cleanupTask?.cancel()
        guard let lastAppeared = activeChunks.map(\.appearedAt).max() else { return }
        let remaining = max(0.02, (lastAppeared + revealDuration + 0.03) - Date().timeIntervalSinceReferenceDate)
        cleanupTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled else { return }
            let now = Date().timeIntervalSinceReferenceDate
            pruneExpiredChunks(at: now)
            if !activeChunks.isEmpty {
                scheduleCleanup()
            } else {
                cleanupTask = nil
            }
        }
    }

    private func settleAllImmediately(totalLength: Int) {
        coalesceTask?.cancel()
        coalesceTask = nil
        cleanupTask?.cancel()
        cleanupTask = nil
        settledLength = totalLength
        committedLength = totalLength
        activeChunks = []
    }
}

private struct RevealChunk: Equatable {
    let startOffset: Int
    let endOffset: Int
    let appearedAt: TimeInterval
}

// MARK: - Native TextRenderer Inline Reveal

private struct StreamingRevealAttribute: TextAttribute, Hashable {
    let appearedAt: TimeInterval
}

private struct StreamingRevealTextRenderer: TextRenderer {
    let now: TimeInterval
    let duration: TimeInterval
    let riseOffset: CGFloat

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        let safeDuration = max(0.05, duration)
        for line in layout {
            for run in line {
                if let attr = run[StreamingRevealAttribute.self] {
                    let rawProgress = (now - attr.appearedAt) / safeDuration
                    let clamped = min(1.0, max(0.0, rawProgress))
                    // Smooth critically damped ease-out matching ZDRMotion.snappy
                    let eased = 1.0 - pow(1.0 - clamped, 3.0)
                    var copy = ctx
                    copy.opacity = eased
                    copy.translateBy(x: 0, y: CGFloat(1.0 - eased) * riseOffset)
                    copy.draw(run)
                } else {
                    ctx.draw(run)
                }
            }
        }
    }
}

// MARK: - Message Entrance Transition Modifier

/// Smoothly settles newly sent or newly started chat turns into the stream
/// without re-animating historical messages on session switch or scroll reuse.
public struct ZDRMessageEntranceModifier: ViewModifier {
    public let isUserMessage: Bool
    public let shouldAnimateEntrance: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasAppeared: Bool

    public init(isUserMessage: Bool, shouldAnimateEntrance: Bool) {
        self.isUserMessage = isUserMessage
        self.shouldAnimateEntrance = shouldAnimateEntrance
        self._hasAppeared = State(initialValue: !shouldAnimateEntrance)
    }

    public func body(content: Content) -> some View {
        let hiddenScale: CGFloat = (isUserMessage && !reduceMotion) ? 0.96 : 1.0
        let hiddenOffset: CGFloat = reduceMotion ? 0 : (isUserMessage ? 8 : 4)

        content
            .opacity(hasAppeared ? 1.0 : 0.0)
            .scaleEffect(hasAppeared ? 1.0 : hiddenScale, anchor: isUserMessage ? .bottomTrailing : .topLeading)
            .offset(y: hasAppeared ? 0 : hiddenOffset)
            .onAppear {
                guard !hasAppeared else { return }
                withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                    hasAppeared = true
                }
            }
    }
}

public extension View {
    func zdrMessageEntrance(isUserMessage: Bool, shouldAnimateEntrance: Bool) -> some View {
        modifier(
            ZDRMessageEntranceModifier(
                isUserMessage: isUserMessage,
                shouldAnimateEntrance: shouldAnimateEntrance
            )
        )
    }
}
