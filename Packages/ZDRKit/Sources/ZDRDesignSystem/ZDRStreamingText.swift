import SwiftUI
#if canImport(QuartzCore)
import QuartzCore
#endif

// MARK: - 120 Hz ProMotion Streaming Timeline & Liquid-Ink Math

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

/// Pure, deterministic timing and feather math for 120 Hz ProMotion liquid-ink streaming reveal.
public enum StreamingRevealTimeline: Sendable {
    /// Target frame interval on 120 Hz ProMotion displays (~8.33 ms).
    public static let proMotionFrameInterval: TimeInterval = 1.0 / 120.0

    /// Default critically damped ease-out reveal duration per token cluster.
    public static let defaultRevealDuration: TimeInterval = 0.16

    /// Legacy micro-rise reference constant kept for API compatibility.
    /// Live streaming uses zero vertical offset to guarantee zero line micro-jitter.
    public static let defaultRiseOffset: CGFloat = 2.5

    /// Default trailing liquid-ink feather width in glyphs (8-10 glyphs).
    public static let defaultFeatherWidth: Double = 9.0

    /// Maximum initial block character count that animates on mount during active streaming.
    public static let maxInitialRevealCount: Int = 48

    /// Evaluates critically damped cubic ease-out opacity and offset at `now`.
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

    /// Evaluates smooth cubic ease-out liquid-ink opacity for a single glyph slice.
    ///
    /// - Glyphs below `settledCount` or behind `cursor - featherWidth` draw at `1.0`.
    /// - Glyphs within the `[cursor - featherWidth, cursor)` frontier ease smoothly `0.0` to `1.0`.
    /// - Glyphs at or beyond the active reveal frontier return `0.0` so drawing is skipped while
    ///   native `Text` reserves its exact final geometry.
    public static func featherOpacity(
        glyphIndex: Int,
        settledCount: Int,
        cursor: Double,
        tailBoundary: Int = 0,
        tailHead: Double = 0,
        featherWidth: Double = defaultFeatherWidth
    ) -> Double {
        if glyphIndex < settledCount {
            return 1.0
        }
        let effectiveHead = glyphIndex < tailBoundary ? max(cursor, tailHead) : cursor
        let distanceBehindHead = effectiveHead - Double(glyphIndex)
        if distanceBehindHead <= 0.0 {
            return 0.0
        }
        let safeFeather = max(1.0, featherWidth)
        if distanceBehindHead >= safeFeather {
            return 1.0
        }
        let normalized = distanceBehindHead / safeFeather
        return 1.0 - pow(1.0 - normalized, 3.0)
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

// MARK: - 120 Hz Critically Damped Glyph-Cursor Pacer

/// Pure, deterministic 120 Hz glyph-cursor pacer that glides across bursty network
/// token arrivals like liquid ink without ever popping, dimming backwards, or mutating
/// CoreText layout.
public struct StreamingGlyphCursor: Equatable, Sendable {
    public static let defaultFeatherWidth: Double = StreamingRevealTimeline.defaultFeatherWidth
    public static let defaultCatchupTimeConstant: TimeInterval = 0.065
    public static let defaultMinGlyphsPerSecond: Double = 48.0
    public static let defaultMaxGlyphsPerSecond: Double = 2400.0
    public static let defaultTailSettleDuration: TimeInterval = 0.095

    public private(set) var targetGlyphCount: Int
    public private(set) var settledGlyphCount: Int
    public private(set) var revealedGlyphCursor: Double
    public private(set) var tailBoundary: Int
    public private(set) var tailHead: Double

    public let featherWidth: Double
    public let catchupTimeConstant: TimeInterval
    public let minGlyphsPerSecond: Double
    public let maxGlyphsPerSecond: Double
    public let tailSettleDuration: TimeInterval

    public init(
        initialCount: Int,
        isStreaming: Bool,
        reduceMotion: Bool = false,
        featherWidth: Double = defaultFeatherWidth,
        catchupTimeConstant: TimeInterval = defaultCatchupTimeConstant,
        minGlyphsPerSecond: Double = defaultMinGlyphsPerSecond,
        maxGlyphsPerSecond: Double = defaultMaxGlyphsPerSecond,
        tailSettleDuration: TimeInterval = defaultTailSettleDuration
    ) {
        let safeCount = max(0, initialCount)
        self.featherWidth = max(1.0, featherWidth)
        self.catchupTimeConstant = max(0.016, catchupTimeConstant)
        self.minGlyphsPerSecond = max(8.0, minGlyphsPerSecond)
        self.maxGlyphsPerSecond = max(self.minGlyphsPerSecond, maxGlyphsPerSecond)
        self.tailSettleDuration = max(0.016, tailSettleDuration)

        let shouldRevealInitial = isStreaming
            && !reduceMotion
            && safeCount > 0
            && safeCount <= StreamingRevealTimeline.maxInitialRevealCount

        self.targetGlyphCount = safeCount
        if shouldRevealInitial {
            self.settledGlyphCount = 0
            self.revealedGlyphCursor = 0.0
            self.tailBoundary = 0
            self.tailHead = 0.0
        } else {
            self.settledGlyphCount = safeCount
            self.revealedGlyphCursor = Double(safeCount)
            self.tailBoundary = 0
            self.tailHead = Double(safeCount)
        }
    }

    public var isCaughtUp: Bool {
        settledGlyphCount >= targetGlyphCount
            && revealedGlyphCursor >= Double(targetGlyphCount)
            && tailBoundary == 0
    }

    public mutating func updateTarget(_ newCount: Int, isStreaming: Bool, reduceMotion: Bool) {
        let safeCount = max(0, newCount)
        if !isStreaming || reduceMotion {
            settleAll(totalCount: safeCount)
            return
        }
        guard safeCount != targetGlyphCount else { return }

        if safeCount < targetGlyphCount {
            // Markdown delimiter closure (e.g. closing bold markers) can briefly shrink
            // rendered character count; clamp monotonically without re-hiding visible text.
            targetGlyphCount = safeCount
            settledGlyphCount = min(settledGlyphCount, safeCount)
            revealedGlyphCursor = min(revealedGlyphCursor, Double(safeCount))
            tailBoundary = min(tailBoundary, safeCount)
            tailHead = min(tailHead, Double(tailBoundary) + featherWidth)
            if tailBoundary <= settledGlyphCount {
                tailBoundary = 0
            }
            return
        }

        targetGlyphCount = safeCount
    }

    /// Advances the liquid-ink cursor by `rawDelta` seconds (clamped to `[1 ms, 50 ms]`).
    /// Returns `true` while animation should continue, or `false` once fully settled.
    @discardableResult
    public mutating func step(dt rawDelta: TimeInterval) -> Bool {
        guard !isCaughtUp else { return false }

        let dt = min(0.05, max(0.001, rawDelta))
        let target = Double(targetGlyphCount)

        if revealedGlyphCursor < target {
            let backlog = target - revealedGlyphCursor
            let proportionalSpeed = backlog / catchupTimeConstant
            let clampedSpeed = min(maxGlyphsPerSecond, max(minGlyphsPerSecond, proportionalSpeed))
            revealedGlyphCursor = min(target, revealedGlyphCursor + clampedSpeed * dt)

            let cursorSettled = max(0, Int(floor(revealedGlyphCursor - featherWidth)) + 1)
            if cursorSettled > settledGlyphCount {
                settledGlyphCount = min(targetGlyphCount, cursorSettled)
            }
        }

        if revealedGlyphCursor >= target && settledGlyphCount < targetGlyphCount {
            if tailBoundary == 0 || (tailBoundary < targetGlyphCount && tailHead <= target) {
                tailBoundary = targetGlyphCount
                tailHead = target
            }
        }

        if tailBoundary > 0 {
            let tailTarget = Double(tailBoundary) + featherWidth
            let tailSpeed = max(minGlyphsPerSecond, featherWidth / tailSettleDuration)
            tailHead = min(tailTarget, tailHead + tailSpeed * dt)

            let tailSettled = max(0, Int(floor(tailHead - featherWidth)) + 1)
            if tailSettled > settledGlyphCount {
                settledGlyphCount = min(tailBoundary, tailSettled)
            }

            if tailHead >= tailTarget - 1e-6 {
                settledGlyphCount = max(settledGlyphCount, tailBoundary)
                tailBoundary = 0
                if settledGlyphCount < targetGlyphCount && revealedGlyphCursor >= target {
                    tailBoundary = targetGlyphCount
                    tailHead = target
                } else if revealedGlyphCursor >= target {
                    tailHead = target
                }
            }
        }

        return !isCaughtUp
    }

    public mutating func settleAll(totalCount: Int) {
        let safeCount = max(0, totalCount)
        targetGlyphCount = safeCount
        settledGlyphCount = safeCount
        revealedGlyphCursor = Double(safeCount)
        tailBoundary = 0
        tailHead = Double(safeCount)
    }
}

// MARK: - Pure Coalescing & Segmenting State Machine (Backwards-Compatible)

/// Pure state machine managing settled ranges, 120 Hz sub-phrase arrival clusters,
/// Markdown delimiter shrinking clamps, and deterministic segmentation.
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
/// streaming animations are active, and invalidates immediately when caught up or idle
/// so battery impact is zero between bursts and turns.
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

// MARK: - 120 Hz Liquid-Ink Streaming Controller

/// Main-actor controller driving `StreamingGlyphCursor` directly from the native 120 Hz
/// `ZDRProMotionDisplayDriver` (`CADisplayLink`) and auto-stopping whenever caught up.
@Observable
@MainActor
internal final class ZDRStreamingRevealController {
    var pacer: StreamingGlyphCursor
    let displayDriver = ZDRProMotionDisplayDriver()
    private var lastFrameTimestamp: TimeInterval?

    init(
        initialLength: Int,
        isStreaming: Bool,
        reduceMotion: Bool = false,
        featherWidth: Double = StreamingGlyphCursor.defaultFeatherWidth
    ) {
        self.pacer = StreamingGlyphCursor(
            initialCount: initialLength,
            isStreaming: isStreaming,
            reduceMotion: reduceMotion,
            featherWidth: featherWidth
        )
        self.displayDriver.onFrame = { [weak self] timestamp in
            self?.handleDisplayFrame(timestamp: timestamp)
        }
    }

    func sync(
        totalLength: Int,
        isStreaming: Bool,
        reduceMotion: Bool,
        isSceneActive: Bool = true
    ) {
        pacer.updateTarget(totalLength, isStreaming: isStreaming, reduceMotion: reduceMotion)
        if isStreaming && !reduceMotion && isSceneActive && !pacer.isCaughtUp {
            startDisplayDriver()
        } else {
            stopDisplayDriver()
        }
    }

    func handleDisplayFrame(timestamp: TimeInterval) {
        let dt: TimeInterval
        if let previous = lastFrameTimestamp, timestamp > previous {
            dt = timestamp - previous
        } else {
            dt = StreamingRevealTimeline.proMotionFrameInterval
        }
        lastFrameTimestamp = timestamp

        let stillAnimating = pacer.step(dt: dt)
        if !stillAnimating {
            stopDisplayDriver()
        }
    }

    func settleAllImmediately(totalLength: Int) {
        pacer.settleAll(totalCount: totalLength)
        stopDisplayDriver()
    }

    func stopAll() {
        stopDisplayDriver()
    }

    private func startDisplayDriver() {
        guard !displayDriver.isActive else { return }
        lastFrameTimestamp = nil
        displayDriver.start()
    }

    private func stopDisplayDriver() {
        lastFrameTimestamp = nil
        displayDriver.stop()
    }
}

// MARK: - Zero-Flicker 120 Hz Liquid-Ink Streaming Text View

/// Renders ONE single native `Text(attributedText)` and sweeps a smooth 120 Hz
/// liquid-ink glyph-opacity frontier across freshly arrived tokens with zero
/// `Text` concatenation, zero structural view swapping while streaming, zero vertical
/// bounce, and zero CoreText selection conflicts mid-stream.
public struct StreamingTextRevealView: View {
    public let attributedText: AttributedString
    public let isStreaming: Bool
    public let revealDuration: TimeInterval
    public let riseOffset: CGFloat
    public let featherWidth: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var controller: ZDRStreamingRevealController

    public init(
        attributedText: AttributedString,
        isStreaming: Bool = false,
        revealDuration: TimeInterval = StreamingRevealTimeline.defaultRevealDuration,
        riseOffset: CGFloat = 0,
        featherWidth: Double = StreamingGlyphCursor.defaultFeatherWidth
    ) {
        self.attributedText = attributedText
        self.isStreaming = isStreaming
        self.revealDuration = revealDuration
        self.riseOffset = riseOffset
        self.featherWidth = max(1.0, featherWidth)

        self._controller = State(
            initialValue: ZDRStreamingRevealController(
                initialLength: attributedText.characters.count,
                isStreaming: isStreaming,
                featherWidth: featherWidth
            )
        )
    }

    public init(
        text: String,
        isStreaming: Bool = false,
        revealDuration: TimeInterval = StreamingRevealTimeline.defaultRevealDuration,
        riseOffset: CGFloat = 0,
        featherWidth: Double = StreamingGlyphCursor.defaultFeatherWidth
    ) {
        self.init(
            attributedText: AttributedString(text),
            isStreaming: isStreaming,
            revealDuration: revealDuration,
            riseOffset: riseOffset,
            featherWidth: featherWidth
        )
    }

    public var body: some View {
        let totalLength = attributedText.characters.count

        Group {
            if isStreaming && !reduceMotion {
                Text(attributedText)
                    .textRenderer(
                        ZDRFluidRevealRenderer(
                            revealedGlyphCursor: controller.pacer.revealedGlyphCursor,
                            settledGlyphCount: controller.pacer.settledGlyphCount,
                            tailBoundary: controller.pacer.tailBoundary,
                            tailHead: controller.pacer.tailHead,
                            expectedGlyphCount: totalLength,
                            featherWidth: featherWidth,
                            isFullyRevealed: controller.pacer.isCaughtUp
                        )
                    )
                    .textSelection(.disabled)
            } else {
                Text(attributedText)
                    .textSelection(.enabled)
            }
        }
        .transaction { transaction in
            if isStreaming {
                transaction.animation = nil
            }
        }
        .onAppear {
            controller.sync(
                totalLength: totalLength,
                isStreaming: isStreaming,
                reduceMotion: reduceMotion,
                isSceneActive: scenePhase == .active
            )
        }
        .onChange(of: totalLength) { _, newLength in
            controller.sync(
                totalLength: newLength,
                isStreaming: isStreaming,
                reduceMotion: reduceMotion,
                isSceneActive: scenePhase == .active
            )
        }
        .onChange(of: isStreaming) { _, nowStreaming in
            controller.sync(
                totalLength: attributedText.characters.count,
                isStreaming: nowStreaming,
                reduceMotion: reduceMotion,
                isSceneActive: scenePhase == .active
            )
        }
        .onChange(of: reduceMotion) { _, reduced in
            controller.sync(
                totalLength: attributedText.characters.count,
                isStreaming: isStreaming,
                reduceMotion: reduced,
                isSceneActive: scenePhase == .active
            )
        }
        .onChange(of: scenePhase) { _, phase in
            controller.sync(
                totalLength: attributedText.characters.count,
                isStreaming: isStreaming,
                reduceMotion: reduceMotion,
                isSceneActive: phase == .active
            )
        }
        .onDisappear {
            controller.stopAll()
        }
    }
}

// MARK: - Native TextRenderer Liquid-Ink Reveal

public struct ZDRStreamingRevealAttribute: TextAttribute, Hashable, Sendable {
    public let appearedAt: TimeInterval

    public init(appearedAt: TimeInterval) {
        self.appearedAt = appearedAt
    }
}

/// Native SwiftUI `TextRenderer` drawing settled runs at full `1.0` opacity,
/// skipping unrevealed trailing runs while preserving full layout height, and
/// applying a smooth cubic ease-out per-glyph opacity feather across the active
/// streaming frontier with zero vertical jitter.
public struct ZDRFluidRevealRenderer: TextRenderer, Equatable, Sendable {
    public let revealedGlyphCursor: Double
    public let settledGlyphCount: Int
    public let tailBoundary: Int
    public let tailHead: Double
    public let expectedGlyphCount: Int
    public let featherWidth: Double
    public let isFullyRevealed: Bool

    public init(
        revealedGlyphCursor: Double,
        settledGlyphCount: Int = 0,
        tailBoundary: Int = 0,
        tailHead: Double = 0,
        expectedGlyphCount: Int = 0,
        featherWidth: Double = StreamingGlyphCursor.defaultFeatherWidth,
        isFullyRevealed: Bool = false
    ) {
        self.revealedGlyphCursor = revealedGlyphCursor
        self.settledGlyphCount = max(0, settledGlyphCount)
        self.tailBoundary = max(0, tailBoundary)
        self.tailHead = tailHead
        self.expectedGlyphCount = max(0, expectedGlyphCount)
        self.featherWidth = max(1.0, featherWidth)
        self.isFullyRevealed = isFullyRevealed
    }

    public struct MappedFrontier: Equatable, Sendable {
        public let isFullyRevealed: Bool
        public let settledCount: Int
        public let cursor: Double
        public let tailBoundary: Int
        public let tailHead: Double
        public let maxReachableHead: Double

        public init(
            isFullyRevealed: Bool,
            settledCount: Int,
            cursor: Double,
            tailBoundary: Int,
            tailHead: Double,
            maxReachableHead: Double
        ) {
            self.isFullyRevealed = isFullyRevealed
            self.settledCount = settledCount
            self.cursor = cursor
            self.tailBoundary = tailBoundary
            self.tailHead = tailHead
            self.maxReachableHead = maxReachableHead
        }
    }

    /// Proportionally maps character-space cursor state onto CoreText's actual rendered
    /// `RunSlice` count so emoji ZWJ sequences, decomposed Italian accents, and ligatures
    /// always sweep cleanly to `opacity = 1.0` on the final slice without clipping or stalling.
    public func mappedFrontier(layoutSliceCount: Int) -> MappedFrontier {
        let safeSlices = max(0, layoutSliceCount)
        guard safeSlices > 0 else {
            return MappedFrontier(
                isFullyRevealed: true,
                settledCount: 0,
                cursor: 0,
                tailBoundary: 0,
                tailHead: 0,
                maxReachableHead: 0
            )
        }

        let logicallySettled = isFullyRevealed
            || (expectedGlyphCount > 0
                && settledGlyphCount >= expectedGlyphCount
                && revealedGlyphCursor >= Double(expectedGlyphCount)
                && tailBoundary == 0)

        if logicallySettled {
            let full = Double(safeSlices)
            return MappedFrontier(
                isFullyRevealed: true,
                settledCount: safeSlices,
                cursor: full,
                tailBoundary: 0,
                tailHead: full,
                maxReachableHead: full
            )
        }

        let scaledSettled: Int
        let scaledCursor: Double
        let scaledTailBoundary: Int
        let scaledTailHead: Double

        if expectedGlyphCount > 0 && expectedGlyphCount != safeSlices {
            let expected = Double(expectedGlyphCount)
            let slices = Double(safeSlices)

            if settledGlyphCount >= expectedGlyphCount {
                scaledSettled = safeSlices
            } else {
                // Multiply before dividing and add a 1e-9 epsilon so exact rational endpoints
                // never truncate down by 1 slice due to IEEE-754 rounding.
                scaledSettled = min(
                    safeSlices,
                    Int(((Double(settledGlyphCount) * slices) / expected + 1e-9).rounded(.down))
                )
            }

            let clampedCursor = max(0.0, revealedGlyphCursor)
            let baseProgress = min(clampedCursor, expected)
            let overshoot = max(0.0, clampedCursor - expected)
            scaledCursor = (baseProgress * slices) / expected + overshoot

            if tailBoundary >= expectedGlyphCount {
                scaledTailBoundary = safeSlices
            } else {
                scaledTailBoundary = min(
                    safeSlices,
                    Int(((Double(tailBoundary) * slices) / expected + 1e-9).rounded(.down))
                )
            }

            let tailAdvance = max(0.0, tailHead - Double(tailBoundary))
            scaledTailHead = tailBoundary > 0
                ? (Double(scaledTailBoundary) + tailAdvance)
                : scaledCursor
        } else {
            scaledSettled = min(safeSlices, settledGlyphCount)
            scaledCursor = max(0.0, revealedGlyphCursor)
            scaledTailBoundary = min(safeSlices, tailBoundary)
            scaledTailHead = tailBoundary > 0
                ? max(Double(scaledTailBoundary), tailHead)
                : scaledCursor
        }

        let maxReachableHead = max(Double(scaledSettled), max(scaledCursor, scaledTailHead))
        return MappedFrontier(
            isFullyRevealed: false,
            settledCount: scaledSettled,
            cursor: scaledCursor,
            tailBoundary: scaledTailBoundary,
            tailHead: scaledTailHead,
            maxReachableHead: maxReachableHead
        )
    }

    public func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        if isFullyRevealed {
            for line in layout {
                for run in line {
                    ctx.draw(run)
                }
            }
            return
        }

        var layoutSliceCount = 0
        for line in layout {
            for run in line {
                layoutSliceCount += run.count
            }
        }
        guard layoutSliceCount > 0 else { return }

        let frontier = mappedFrontier(layoutSliceCount: layoutSliceCount)
        if frontier.isFullyRevealed {
            for line in layout {
                for run in line {
                    ctx.draw(run)
                }
            }
            return
        }

        let safeFeather = max(1.0, featherWidth)
        var glyphIndex = 0

        for line in layout {
            for run in line {
                let runCount = run.count
                guard runCount > 0 else { continue }
                let runEnd = glyphIndex + runCount

                // Fast path 1: entire run is fully settled at opacity 1.0
                if runEnd <= frontier.settledCount || Double(runEnd - 1) <= frontier.cursor - safeFeather {
                    ctx.draw(run)
                    glyphIndex = runEnd
                    continue
                }

                // Fast path 2: entire run is ahead of the active liquid-ink frontier
                if Double(glyphIndex) >= frontier.maxReachableHead {
                    glyphIndex = runEnd
                    continue
                }

                // Active frontier run: smooth per-glyph cubic ease-out opacity feather
                for slice in run {
                    let opacity = StreamingRevealTimeline.featherOpacity(
                        glyphIndex: glyphIndex,
                        settledCount: frontier.settledCount,
                        cursor: frontier.cursor,
                        tailBoundary: frontier.tailBoundary,
                        tailHead: frontier.tailHead,
                        featherWidth: safeFeather
                    )
                    if opacity >= 0.999 {
                        ctx.draw(slice)
                    } else if opacity > 0.001 {
                        var copy = ctx
                        copy.opacity = opacity
                        copy.draw(slice)
                    }
                    glyphIndex += 1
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
        let hiddenOffset: CGFloat = (isUserMessage && !reduceMotion) ? 8 : 0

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
            .onChange(of: shouldAnimateEntrance) { _, shouldAnimate in
                if !shouldAnimate && !hasAppeared {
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

// MARK: - Staged App-Open Optical Focus Reveal

/// Immutable visual targets evaluated for a staged launch reveal element.
public struct ZDRLaunchRevealMetrics: Equatable, Sendable {
    public let opacity: Double
    public let scale: CGFloat
    public let offsetY: CGFloat
    public let blurRadius: CGFloat

    public init(opacity: Double, scale: CGFloat, offsetY: CGFloat, blurRadius: CGFloat) {
        self.opacity = opacity
        self.scale = scale
        self.offsetY = offsetY
        self.blurRadius = blurRadius
    }
}

/// Pure evaluator for `ZDRLaunchRevealModifier` ensuring instant no-op settlement
/// under `accessibilityReduceMotion` and bounded optical parameters otherwise.
public enum ZDRLaunchRevealMath: Sendable {
    /// Returns whether a Gaussian blur pass should be attached to the render tree.
    /// Avoids leaving an idle offscreen blur pass attached once settled (`radius <= 0.01`).
    public static func shouldApplyBlur(radius: CGFloat) -> Bool {
        radius > 0.01
    }

    public static func evaluate(
        appeared: Bool,
        offsetY: CGFloat,
        blurRadius: CGFloat,
        scale: CGFloat,
        reduceMotion: Bool
    ) -> ZDRLaunchRevealMetrics {
        if appeared || reduceMotion {
            return ZDRLaunchRevealMetrics(opacity: 1.0, scale: 1.0, offsetY: 0, blurRadius: 0)
        }
        return ZDRLaunchRevealMetrics(
            opacity: 0.0,
            scale: max(0.5, min(1.5, scale)),
            offsetY: offsetY,
            blurRadius: max(0, blurRadius)
        )
    }
}

/// Animatable conditional blur modifier that smoothly interpolates active blur frames
/// and detaches `.blur(radius:)` completely once `radius <= 0.01` so no idle offscreen
/// blur pass remains attached to settled views.
internal struct ZDRConditionalBlurModifier: ViewModifier, Animatable {
    var radius: CGFloat

    nonisolated var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    func body(content: Content) -> some View {
        if ZDRLaunchRevealMath.shouldApplyBlur(radius: radius) {
            content.blur(radius: radius)
        } else {
            content
        }
    }
}

/// Serene optical-focus entrance modifier for staged app-open choreography.
/// Uses a critically damped spring (`response: 0.42, dampingFraction: 0.88`) and
/// settles immediately with zero motion under `accessibilityReduceMotion`.
public struct ZDRLaunchRevealModifier: ViewModifier {
    public let appeared: Bool
    public let delay: Double
    public let offsetY: CGFloat
    public let blurRadius: CGFloat
    public let scale: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        appeared: Bool,
        delay: Double = 0,
        offsetY: CGFloat = 10,
        blurRadius: CGFloat = 0,
        scale: CGFloat = 0.985
    ) {
        self.appeared = appeared
        self.delay = max(0, delay)
        self.offsetY = offsetY
        self.blurRadius = max(0, blurRadius)
        self.scale = scale
    }

    public func body(content: Content) -> some View {
        let metrics = ZDRLaunchRevealMath.evaluate(
            appeared: appeared,
            offsetY: offsetY,
            blurRadius: blurRadius,
            scale: scale,
            reduceMotion: reduceMotion
        )
        let animation: Animation? = reduceMotion
            ? nil
            : .spring(response: 0.42, dampingFraction: 0.88).delay(delay)

        content
            .opacity(metrics.opacity)
            .scaleEffect(metrics.scale)
            .offset(y: metrics.offsetY)
            .modifier(ZDRConditionalBlurModifier(radius: metrics.blurRadius))
            .animation(animation, value: appeared)
    }
}

public extension View {
    func zdrLaunchReveal(
        appeared: Bool,
        delay: Double = 0,
        offsetY: CGFloat = 10,
        blurRadius: CGFloat = 0,
        scale: CGFloat = 0.985
    ) -> some View {
        modifier(
            ZDRLaunchRevealModifier(
                appeared: appeared,
                delay: delay,
                offsetY: offsetY,
                blurRadius: blurRadius,
                scale: scale
            )
        )
    }
}
