import SwiftUI
#if canImport(QuartzCore)
import QuartzCore
#endif

// MARK: - 120 Hz ProMotion Streaming Timeline & Math

/// Immutable animation metrics for a single reveal frame of a streamed text cluster.
public struct StreamingRevealFrameMetrics: Equatable, Sendable {
    public let progress: Double
    public let opacity: Double
    public let verticalOffset: CGFloat
    public let isSettled: Bool

    public init(progress: Double, opacity: Double, verticalOffset: CGFloat, isSettled: Bool) {
        self.progress = progress
        self.opacity = opacity
        self.verticalOffset = verticalOffset
        self.isSettled = isSettled
    }
}

/// Active reveal cluster representing a freshly appended character range.
public struct StreamingRevealChunk: Equatable, Sendable {
    public let startOffset: Int
    public let endOffset: Int
    public let appearedAt: TimeInterval

    public init(startOffset: Int, endOffset: Int, appearedAt: TimeInterval) {
        self.startOffset = startOffset
        self.endOffset = endOffset
        self.appearedAt = appearedAt
    }
}

/// Pure, deterministic timing math for 120 Hz ProMotion streaming text reveal.
public enum StreamingRevealTimeline: Sendable {
    /// Target frame interval on 120 Hz ProMotion displays (~8.33 ms).
    public static let proMotionFrameInterval: TimeInterval = 1.0 / 120.0

    /// Default critically damped ease-out reveal duration per token cluster.
    public static let defaultRevealDuration: TimeInterval = 0.16

    /// Default micro-rise distance in points (`2.5 pt` to `0 pt`).
    public static let defaultRiseOffset: CGFloat = 2.5

    /// Maximum initial block character count that animates on mount during active streaming.
    public static let maxInitialRevealCount: Int = 48

    /// Evaluates critically damped cubic ease-out opacity and vertical micro-rise at `now`.
    public static func evaluate(
        now: TimeInterval,
        appearedAt: TimeInterval,
        duration: TimeInterval = defaultRevealDuration,
        riseOffset: CGFloat = defaultRiseOffset
    ) -> StreamingRevealFrameMetrics {
        let safeDuration = max(0.016, duration)
        let rawProgress = (now - appearedAt) / safeDuration
        let clamped = min(1.0, max(0.0, rawProgress))
        let eased = 1.0 - pow(1.0 - clamped, 3.0)
        return StreamingRevealFrameMetrics(
            progress: clamped,
            opacity: eased,
            verticalOffset: CGFloat(1.0 - eased) * riseOffset,
            isSettled: clamped >= 1.0
        )
    }

    /// Computes how long to wait before pruning the latest active reveal cluster.
    public static func nextCleanupDelay(
        chunks: [StreamingRevealChunk],
        now: TimeInterval,
        duration: TimeInterval = defaultRevealDuration
    ) -> TimeInterval? {
        guard let lastAppeared = chunks.map(\.appearedAt).max() else { return nil }
        return max(0.016, (lastAppeared + max(0.016, duration) + 0.02) - now)
    }
}

// MARK: - Pure Coalescing & Segmenting State Machine

/// Pure state machine managing settled ranges, 120 Hz sub-phrase arrival clusters,
/// Markdown delimiter shrinking clamps, and zero-flicker segmentation.
public struct StreamingDeltaSegmenter: Equatable, Sendable {
    public enum UpdateDecision: Equatable, Sendable {
        case noChange
        case committed
        case scheduleCoalesce(delay: TimeInterval)
        case settledAll
    }

    public enum Segment: Equatable, Sendable {
        case settled(Range<Int>)
        case revealing(Range<Int>, appearedAt: TimeInterval)
        case pendingTail(Range<Int>)
    }

    public private(set) var settledLength: Int
    public private(set) var committedLength: Int
    public private(set) var activeChunks: [StreamingRevealChunk]
    public private(set) var lastCommitTime: TimeInterval
    public let coalesceInterval: TimeInterval
    public let revealDuration: TimeInterval

    public init(
        initialLength: Int,
        isStreaming: Bool,
        now: TimeInterval,
        coalesceInterval: TimeInterval = StreamingRevealTimeline.proMotionFrameInterval,
        revealDuration: TimeInterval = StreamingRevealTimeline.defaultRevealDuration
    ) {
        let safeCount = max(0, initialLength)
        self.coalesceInterval = max(0.004, coalesceInterval)
        self.revealDuration = max(0.016, revealDuration)

        // If a brand-new short block appears mid-stream, animate its initial phrase;
        // if an existing longer block mounts (session load or LazyVStack recycle),
        // render settled immediately so history never flashes.
        let shouldRevealInitial = isStreaming
            && safeCount > 0
            && safeCount <= StreamingRevealTimeline.maxInitialRevealCount

        if shouldRevealInitial {
            self.settledLength = 0
            self.committedLength = safeCount
            self.activeChunks = [
                StreamingRevealChunk(startOffset: 0, endOffset: safeCount, appearedAt: now)
            ]
            self.lastCommitTime = now
        } else {
            self.settledLength = safeCount
            self.committedLength = safeCount
            self.activeChunks = []
            self.lastCommitTime = 0
        }
    }

    public var hasActiveReveal: Bool {
        !activeChunks.isEmpty
    }

    public func shouldAnimate(totalLength: Int, isStreaming: Bool, reduceMotion: Bool) -> Bool {
        guard !reduceMotion else { return false }
        return !activeChunks.isEmpty || (isStreaming && committedLength < totalLength)
    }

    @discardableResult
    public mutating func ingest(
        newLength: Int,
        isStreaming: Bool,
        reduceMotion: Bool,
        now: TimeInterval
    ) -> UpdateDecision {
        let safeLength = max(0, newLength)
        if reduceMotion || !isStreaming {
            settleAll(totalLength: safeLength)
            return .settledAll
        }

        // Markdown delimiter closure (e.g. closing bold markers) can briefly keep or shrink
        // rendered character length; clamp cleanly without re-animating visible text.
        if safeLength <= committedLength {
            settledLength = min(settledLength, safeLength)
            committedLength = safeLength
            activeChunks = activeChunks.compactMap { chunk in
                let clampedEnd = min(chunk.endOffset, safeLength)
                guard clampedEnd > chunk.startOffset else { return nil }
                return StreamingRevealChunk(
                    startOffset: chunk.startOffset,
                    endOffset: clampedEnd,
                    appearedAt: chunk.appearedAt
                )
            }
            return .noChange
        }

        let elapsed = now - lastCommitTime
        if elapsed >= coalesceInterval {
            commitRange(upTo: safeLength, at: now)
            return .committed
        } else {
            return .scheduleCoalesce(delay: max(0.004, coalesceInterval - elapsed))
        }
    }

    public mutating func commitPending(totalLength: Int, reduceMotion: Bool, now: TimeInterval) {
        let safeLength = max(0, totalLength)
        if reduceMotion {
            settleAll(totalLength: safeLength)
            return
        }
        if safeLength > committedLength {
            commitRange(upTo: safeLength, at: now)
        } else {
            pruneExpired(at: now)
        }
    }

    public mutating func commitRange(upTo newLength: Int, at now: TimeInterval) {
        pruneExpired(at: now)
        let safeLength = max(0, newLength)
        let start = min(committedLength, safeLength)
        guard safeLength > start else { return }

        activeChunks.append(
            StreamingRevealChunk(startOffset: start, endOffset: safeLength, appearedAt: now)
        )
        committedLength = safeLength
        lastCommitTime = now
    }

    public mutating func pruneExpired(at now: TimeInterval) {
        var nextSettled = settledLength
        var remaining: [StreamingRevealChunk] = []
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

    public mutating func settleAll(totalLength: Int) {
        let safeLength = max(0, totalLength)
        settledLength = safeLength
        committedLength = safeLength
        activeChunks = []
    }

    /// Produces ordered, non-overlapping character ranges covering `0..<totalLength`.
    public func segments(totalLength: Int) -> [Segment] {
        let safeTotal = max(0, totalLength)
        guard safeTotal > 0 else { return [] }

        var result: [Segment] = []
        let safeSettled = max(0, min(settledLength, safeTotal))
        if safeSettled > 0 {
            result.append(.settled(0..<safeSettled))
        }

        var cursor = safeSettled
        for chunk in activeChunks {
            let chunkStart = max(cursor, min(chunk.startOffset, safeTotal))
            let chunkEnd = max(chunkStart, min(chunk.endOffset, safeTotal))
            guard chunkEnd > chunkStart else { continue }
            if chunkStart > cursor {
                result.append(.settled(cursor..<chunkStart))
            }
            result.append(.revealing(chunkStart..<chunkEnd, appearedAt: chunk.appearedAt))
            cursor = chunkEnd
        }

        if cursor < safeTotal {
            result.append(.pendingTail(cursor..<safeTotal))
        }
        return result
    }
}

// MARK: - 120 Hz ProMotion CADisplayLink Driver

/// Requests native 120 Hz ProMotion cadence via `CADisplayLink` exclusively while
/// streaming animations are active, and invalidates immediately when idle so
/// battery impact is zero between turns.
@MainActor
public final class ZDRProMotionDisplayDriver {
    #if canImport(QuartzCore) && os(iOS)
    public static let preferredFrameRateRange = CAFrameRateRange(
        minimum: 80,
        maximum: 120,
        preferred: 120
    )

    @MainActor
    private final class DisplayLinkProxy: NSObject {
        var onTick: (@MainActor (TimeInterval) -> Void)?

        @objc func handleDisplayLink(_ link: CADisplayLink) {
            onTick?(link.targetTimestamp)
        }
    }

    nonisolated(unsafe) private var displayLink: CADisplayLink?
    private let proxy = DisplayLinkProxy()
    #endif

    public private(set) var isActive: Bool = false
    public private(set) var frameCount: Int = 0
    public private(set) var lastFrameTimestamp: TimeInterval = 0
    public var onFrame: (@MainActor (TimeInterval) -> Void)?

    public init(onFrame: (@MainActor (TimeInterval) -> Void)? = nil) {
        self.onFrame = onFrame
    }

    deinit {
        #if canImport(QuartzCore) && os(iOS)
        displayLink?.invalidate()
        #endif
    }

    public func setActive(_ active: Bool) {
        if active {
            start()
        } else {
            stop()
        }
    }

    public func start() {
        guard !isActive else { return }
        isActive = true
        #if canImport(QuartzCore) && os(iOS)
        proxy.onTick = { [weak self] timestamp in
            self?.recordFrame(timestamp: timestamp)
        }
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.handleDisplayLink(_:)))
        link.preferredFrameRateRange = Self.preferredFrameRateRange
        link.add(to: .main, forMode: .common)
        displayLink = link
        #endif
    }

    public func stop() {
        guard isActive else { return }
        isActive = false
        #if canImport(QuartzCore) && os(iOS)
        displayLink?.invalidate()
        displayLink = nil
        proxy.onTick = nil
        #endif
    }

    internal func recordFrame(timestamp: TimeInterval) {
        guard isActive else { return }
        frameCount += 1
        lastFrameTimestamp = timestamp
        onFrame?(timestamp)
    }
}

/// Main-actor controller coordinating 120 Hz ProMotion coalescing, cleanup timers,
/// and `ZDRProMotionDisplayDriver` lifecycle for `StreamingTextRevealView`.
@Observable
@MainActor
internal final class ZDRStreamingRevealController {
    var segmenter: StreamingDeltaSegmenter
    let displayDriver = ZDRProMotionDisplayDriver()
    private var coalesceTask: Task<Void, Never>?
    private var cleanupTask: Task<Void, Never>?

    init(
        initialLength: Int,
        isStreaming: Bool,
        revealDuration: TimeInterval,
        now: TimeInterval = Date().timeIntervalSinceReferenceDate
    ) {
        self.segmenter = StreamingDeltaSegmenter(
            initialLength: initialLength,
            isStreaming: isStreaming,
            now: now,
            coalesceInterval: StreamingRevealTimeline.proMotionFrameInterval,
            revealDuration: revealDuration
        )
    }

    func handleAppear(shouldAnimate: Bool, isStreaming: Bool, revealDuration: TimeInterval) {
        displayDriver.setActive(shouldAnimate)
        if segmenter.hasActiveReveal {
            scheduleCleanup(isStreaming: isStreaming, revealDuration: revealDuration)
        }
    }

    func handleContentChange(
        newLength: Int,
        isStreaming: Bool,
        reduceMotion: Bool,
        revealDuration: TimeInterval,
        currentLengthProvider: @escaping @MainActor () -> Int
    ) {
        let now = Date().timeIntervalSinceReferenceDate
        let decision = segmenter.ingest(
            newLength: newLength,
            isStreaming: isStreaming,
            reduceMotion: reduceMotion,
            now: now
        )
        switch decision {
        case .settledAll:
            settleAllImmediately(totalLength: newLength)
        case .committed:
            scheduleCleanup(isStreaming: isStreaming, revealDuration: revealDuration)
        case let .scheduleCoalesce(delay):
            scheduleCoalescedCommit(
                delay: delay,
                isStreaming: isStreaming,
                revealDuration: revealDuration,
                currentLengthProvider: currentLengthProvider
            )
        case .noChange:
            break
        }
    }

    func scheduleCoalescedCommit(
        delay: TimeInterval,
        isStreaming: Bool,
        revealDuration: TimeInterval,
        currentLengthProvider: @escaping @MainActor () -> Int
    ) {
        guard coalesceTask == nil else { return }
        coalesceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self else { return }
            self.coalesceTask = nil
            guard !Task.isCancelled else { return }
            let currentLength = currentLengthProvider()
            if currentLength > self.segmenter.committedLength {
                self.segmenter.commitRange(
                    upTo: currentLength,
                    at: Date().timeIntervalSinceReferenceDate
                )
                self.scheduleCleanup(isStreaming: isStreaming, revealDuration: revealDuration)
            }
        }
    }

    func commitPendingImmediately(
        totalLength: Int,
        isStreaming: Bool,
        reduceMotion: Bool,
        revealDuration: TimeInterval
    ) {
        coalesceTask?.cancel()
        coalesceTask = nil
        segmenter.commitPending(
            totalLength: totalLength,
            reduceMotion: reduceMotion,
            now: Date().timeIntervalSinceReferenceDate
        )
        if segmenter.hasActiveReveal {
            scheduleCleanup(isStreaming: isStreaming, revealDuration: revealDuration)
        } else {
            displayDriver.stop()
        }
    }

    func scheduleCleanup(isStreaming: Bool, revealDuration: TimeInterval) {
        cleanupTask?.cancel()
        let now = Date().timeIntervalSinceReferenceDate
        guard let remaining = StreamingRevealTimeline.nextCleanupDelay(
            chunks: segmenter.activeChunks,
            now: now,
            duration: revealDuration
        ) else {
            displayDriver.stop()
            return
        }
        cleanupTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled, let self else { return }
            self.segmenter.pruneExpired(at: Date().timeIntervalSinceReferenceDate)
            if self.segmenter.hasActiveReveal {
                self.scheduleCleanup(isStreaming: isStreaming, revealDuration: revealDuration)
            } else {
                self.cleanupTask = nil
                if !isStreaming {
                    self.displayDriver.stop()
                }
            }
        }
    }

    func settleAllImmediately(totalLength: Int) {
        coalesceTask?.cancel()
        coalesceTask = nil
        cleanupTask?.cancel()
        cleanupTask = nil
        segmenter.settleAll(totalLength: totalLength)
        displayDriver.stop()
    }

    func stopAll() {
        coalesceTask?.cancel()
        coalesceTask = nil
        cleanupTask?.cancel()
        cleanupTask = nil
        displayDriver.stop()
    }
}

// MARK: - Fluid 120 Hz ProMotion Streaming Text Reveal

/// Smoothly reveals freshly streamed token clusters inline at up to 120 Hz ProMotion
/// with a critically damped cubic ease-out opacity + micro-rise (`2.5 pt` to `0 pt`
/// over `0.16 s`) transition without ever flickering or re-animating settled text.
///
/// Under `accessibilityReduceMotion` or when idle (`!isStreaming` and all clusters settled),
/// renders plain native `Text` directly with zero animation or display-link overhead.
public struct StreamingTextRevealView: View {
    public let attributedText: AttributedString
    public let isStreaming: Bool
    public let revealDuration: TimeInterval
    public let riseOffset: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var controller: ZDRStreamingRevealController

    public init(
        attributedText: AttributedString,
        isStreaming: Bool = false,
        revealDuration: TimeInterval = StreamingRevealTimeline.defaultRevealDuration,
        riseOffset: CGFloat = StreamingRevealTimeline.defaultRiseOffset
    ) {
        self.attributedText = attributedText
        self.isStreaming = isStreaming
        self.revealDuration = revealDuration
        self.riseOffset = riseOffset

        self._controller = State(
            initialValue: ZDRStreamingRevealController(
                initialLength: attributedText.characters.count,
                isStreaming: isStreaming,
                revealDuration: revealDuration
            )
        )
    }

    public init(
        text: String,
        isStreaming: Bool = false,
        revealDuration: TimeInterval = StreamingRevealTimeline.defaultRevealDuration,
        riseOffset: CGFloat = StreamingRevealTimeline.defaultRiseOffset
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
        let shouldAnimate = controller.segmenter.shouldAnimate(
            totalLength: totalLength,
            isStreaming: isStreaming,
            reduceMotion: reduceMotion
        )

        Group {
            if shouldAnimate {
                TimelineView(
                    .animation(
                        minimumInterval: StreamingRevealTimeline.proMotionFrameInterval,
                        paused: !controller.segmenter.hasActiveReveal
                    )
                ) { context in
                    composedRevealText(totalLength: totalLength)
                        .textRenderer(
                            ZDRFluidRevealRenderer(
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
            controller.handleAppear(
                shouldAnimate: shouldAnimate,
                isStreaming: isStreaming,
                revealDuration: revealDuration
            )
        }
        .onChange(of: shouldAnimate) { _, active in
            controller.displayDriver.setActive(active)
        }
        .onChange(of: attributedText) { _, newValue in
            controller.handleContentChange(
                newLength: newValue.characters.count,
                isStreaming: isStreaming,
                reduceMotion: reduceMotion,
                revealDuration: revealDuration,
                currentLengthProvider: { attributedText.characters.count }
            )
        }
        .onChange(of: isStreaming) { _, nowStreaming in
            if !nowStreaming {
                controller.commitPendingImmediately(
                    totalLength: attributedText.characters.count,
                    isStreaming: false,
                    reduceMotion: reduceMotion,
                    revealDuration: revealDuration
                )
            }
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced {
                controller.settleAllImmediately(totalLength: attributedText.characters.count)
            }
        }
        .onDisappear {
            controller.stopAll()
        }
    }

    private func composedRevealText(totalLength: Int) -> Text {
        let logicalSegments = controller.segmenter.segments(totalLength: totalLength)
        var renderedSegments: [Text] = []
        renderedSegments.reserveCapacity(logicalSegments.count)

        let farFuture = Date().timeIntervalSinceReferenceDate + 10.0
        for segment in logicalSegments {
            switch segment {
            case let .settled(range):
                if let slice = sliceAttributed(attributedText, range: range) {
                    renderedSegments.append(Text(slice))
                }
            case let .revealing(range, appearedAt):
                if let slice = sliceAttributed(attributedText, range: range) {
                    renderedSegments.append(
                        Text(slice)
                            .customAttribute(ZDRStreamingRevealAttribute(appearedAt: appearedAt))
                    )
                }
            case let .pendingTail(range):
                // Newly arrived tail waiting on the ~8.3 ms coalescer stays hidden
                // at opacity 0 while preserving native layout geometry so height never jumps.
                if let slice = sliceAttributed(attributedText, range: range) {
                    renderedSegments.append(
                        Text(slice)
                            .customAttribute(ZDRStreamingRevealAttribute(appearedAt: farFuture))
                    )
                }
            }
        }

        guard let first = renderedSegments.first else {
            return Text(attributedText)
        }
        return renderedSegments.dropFirst().reduce(first) { partial, next in
            Text("\(partial)\(next)")
        }
    }

    private func sliceAttributed(_ source: AttributedString, range: Range<Int>) -> AttributedString? {
        let chars = source.characters
        let count = chars.count
        guard range.lowerBound >= 0, range.upperBound <= count, range.lowerBound < range.upperBound else {
            return nil
        }
        let startIndex = chars.index(chars.startIndex, offsetBy: range.lowerBound)
        let endIndex = chars.index(chars.startIndex, offsetBy: range.upperBound)
        return AttributedString(source[startIndex..<endIndex])
    }
}

// MARK: - Native TextRenderer Inline Reveal

public struct ZDRStreamingRevealAttribute: TextAttribute, Hashable, Sendable {
    public let appearedAt: TimeInterval

    public init(appearedAt: TimeInterval) {
        self.appearedAt = appearedAt
    }
}

/// Native SwiftUI `TextRenderer` applying critically damped cubic ease-out
/// opacity and micro-rise exclusively to freshly arrived token runs.
public struct ZDRFluidRevealRenderer: TextRenderer, Sendable {
    public let now: TimeInterval
    public let duration: TimeInterval
    public let riseOffset: CGFloat

    public init(
        now: TimeInterval,
        duration: TimeInterval = StreamingRevealTimeline.defaultRevealDuration,
        riseOffset: CGFloat = StreamingRevealTimeline.defaultRiseOffset
    ) {
        self.now = now
        self.duration = duration
        self.riseOffset = riseOffset
    }

    public func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        for line in layout {
            for run in line {
                if let attr = run[ZDRStreamingRevealAttribute.self] {
                    let metrics = StreamingRevealTimeline.evaluate(
                        now: now,
                        appearedAt: attr.appearedAt,
                        duration: duration,
                        riseOffset: riseOffset
                    )
                    var copy = ctx
                    copy.opacity = metrics.opacity
                    copy.translateBy(x: 0, y: metrics.verticalOffset)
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
