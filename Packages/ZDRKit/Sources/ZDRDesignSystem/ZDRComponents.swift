import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - 120 Hz Sculptural Thinking Lattice & Luminance Sweep

/// Deterministic dot specification for `ZDRThinkingPulseMark`.
public struct ZDRThinkingLatticeDot: Equatable, Sendable {
    public let x: CGFloat
    public let y: CGFloat
    public let radius: CGFloat
    public let opacity: Double

    public init(x: CGFloat, y: CGFloat, radius: CGFloat, opacity: Double) {
        self.x = x
        self.y = y
        self.radius = radius
        self.opacity = opacity
    }

    public var boundingRect: CGRect {
        CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
    }
}

/// Pure harmonic 3x3 micro-lattice evaluator echoing `ZDRImageGeneratingCanvas`
/// at compact editorial scale (`14x14`).
public enum ZDRThinkingPulseMath: Sendable {
    public static let gridDimension: Int = 3
    /// Calm 30 Hz cadence shared by the thinking lattice pulse and status luminance sweep.
    public static let thinkingFrameInterval: TimeInterval = 1.0 / 30.0

    public static func computeDots(
        size: CGSize,
        time: TimeInterval,
        isActive: Bool,
        reduceMotion: Bool
    ) -> [ZDRThinkingLatticeDot] {
        let side = max(6.0, min(size.width, size.height))
        let inset = side * 0.17
        let usable = max(2.0, side - inset * 2.0)
        let step = usable / CGFloat(gridDimension - 1)
        let originX = (size.width - usable) * 0.5
        let originY = (size.height - usable) * 0.5
        let scale = side / 14.0

        var dots: [ZDRThinkingLatticeDot] = []
        dots.reserveCapacity(gridDimension * gridDimension)

        for row in 0..<gridDimension {
            for col in 0..<gridDimension {
                let cx = originX + CGFloat(col) * step
                let cy = originY + CGFloat(row) * step

                if !isActive || reduceMotion {
                    let distFromCenter = abs(row - 1) + abs(col - 1)
                    let (baseRadius, baseOpacity): (CGFloat, Double) = switch distFromCenter {
                    case 0: (1.45, 0.88)
                    case 1: (1.20, 0.56)
                    default: (1.02, 0.34)
                    }
                    dots.append(
                        ZDRThinkingLatticeDot(
                            x: cx,
                            y: cy,
                            radius: baseRadius * scale,
                            opacity: baseOpacity
                        )
                    )
                } else {
                    let diagonalPhase = Double(row + col) * 0.72
                    let radial = hypot(Double(col - 1), Double(row - 1))
                    let diagonalWave = (sin(time * 3.1 - diagonalPhase) + 1.0) * 0.5
                    let radialRipple = (cos(time * 1.9 - radial * 1.25) + 1.0) * 0.5
                    let energy = diagonalWave * 0.72 + radialRipple * 0.28
                    let radius = CGFloat(0.92 + energy * 0.84) * scale
                    let opacity = 0.24 + energy * 0.72
                    dots.append(
                        ZDRThinkingLatticeDot(
                            x: cx,
                            y: cy,
                            radius: radius,
                            opacity: opacity
                        )
                    )
                }
            }
        }
        return dots
    }
}

/// Stateless canvas body for the 3x3 monochrome thinking lattice, rendered from a
/// caller-provided timestamp so paired indicators can share a single `TimelineView`.
private struct ZDRThinkingPulseCanvas: View {
    let size: CGFloat
    let tint: Color
    let isActive: Bool
    let time: TimeInterval
    let shouldAnimate: Bool

    var body: some View {
        Canvas { graphics, canvasSize in
            let dots = ZDRThinkingPulseMath.computeDots(
                size: canvasSize,
                time: time,
                isActive: isActive,
                reduceMotion: !shouldAnimate
            )
            for dot in dots {
                graphics.fill(
                    Path(ellipseIn: dot.boundingRect),
                    with: .color(tint.opacity(dot.opacity))
                )
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Sculptural `14x14` 3x3 monochrome micro-lattice pulsing in a calm diagonal
/// harmonic wave at 30 Hz, with a tranquil static fallback under
/// `accessibilityReduceMotion`.
public struct ZDRThinkingPulseMark: View {
    public let size: CGFloat
    public let tint: Color
    public let isActive: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    public init(
        size: CGFloat = 14,
        tint: Color = ZDRColor.inkPrimary,
        isActive: Bool = true
    ) {
        self.size = max(8, size)
        self.tint = tint
        self.isActive = isActive
    }

    public var body: some View {
        let shouldAnimate = isActive && !ZDRMotion.effectiveReduceMotion(reduceMotion) && scenePhase == .active

        TimelineView(
            .animation(
                minimumInterval: ZDRThinkingPulseMath.thinkingFrameInterval,
                paused: !shouldAnimate
            )
        ) { context in
            let time = shouldAnimate ? context.date.timeIntervalSinceReferenceDate : 0.0
            ZDRThinkingPulseCanvas(
                size: size,
                tint: tint,
                isActive: isActive,
                time: time,
                shouldAnimate: shouldAnimate
            )
        }
    }
}

/// Pure deterministic luminance-crest math for `ZDRThinkingShimmerRenderer`.
public enum ZDRThinkingShimmerMath: Sendable {
    public static let sweepPeriod: TimeInterval = 1.9
    public static let baseOpacity: Double = 0.52
    public static let peakOpacity: Double = 1.0
    public static let crestRadius: Double = 3.2

    public static func glyphOpacity(
        index: Int,
        totalCount: Int,
        time: TimeInterval,
        reduceMotion: Bool
    ) -> Double {
        guard !reduceMotion, totalCount > 0 else {
            return 0.88
        }
        let wrapped = (time.truncatingRemainder(dividingBy: sweepPeriod) + sweepPeriod)
            .truncatingRemainder(dividingBy: sweepPeriod)
        let phase = wrapped / sweepPeriod
        let travelSpan = Double(totalCount) + crestRadius * 2.0
        let crestCenter = -crestRadius + phase * travelSpan
        let distance = abs(Double(index) - crestCenter)
        guard distance < crestRadius else {
            return baseOpacity
        }
        let bell = 0.5 * (1.0 + cos(.pi * distance / crestRadius))
        return baseOpacity + (peakOpacity - baseOpacity) * bell
    }
}

/// Native SwiftUI `TextRenderer` sweeping a subtle monochrome opacity crest
/// (`0.52` to `1.0` to `0.52`) across individual glyph slices with zero color ramps.
public struct ZDRThinkingShimmerRenderer: TextRenderer, Equatable, Sendable {
    public let time: TimeInterval
    public let reduceMotion: Bool

    public init(time: TimeInterval, reduceMotion: Bool = false) {
        self.time = time
        self.reduceMotion = reduceMotion
    }

    public func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        if reduceMotion {
            for line in layout {
                for run in line {
                    ctx.draw(run)
                }
            }
            return
        }

        var totalGlyphs = 0
        for line in layout {
            for run in line {
                totalGlyphs += run.count
            }
        }
        guard totalGlyphs > 0 else { return }

        var glyphIndex = 0
        for line in layout {
            for run in line {
                for slice in run {
                    let opacity = ZDRThinkingShimmerMath.glyphOpacity(
                        index: glyphIndex,
                        totalCount: totalGlyphs,
                        time: time,
                        reduceMotion: false
                    )
                    var copy = ctx
                    copy.opacity = opacity
                    copy.draw(slice)
                    glyphIndex += 1
                }
            }
        }
    }
}

/// Whisper-quiet 30 Hz luminance-swept status text using native `TextRenderer`.
public struct ZDRThinkingShimmerText: View {
    public let text: String
    public let isActive: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    public init(_ text: String, isActive: Bool = true) {
        self.text = text
        self.isActive = isActive
    }

    public var body: some View {
        let shouldAnimate = isActive && !ZDRMotion.effectiveReduceMotion(reduceMotion) && scenePhase == .active

        TimelineView(
            .animation(
                minimumInterval: ZDRThinkingPulseMath.thinkingFrameInterval,
                paused: !shouldAnimate
            )
        ) { context in
            let time = shouldAnimate ? context.date.timeIntervalSinceReferenceDate : 0.0
            Text(text)
                .textRenderer(
                    ZDRThinkingShimmerRenderer(
                        time: time,
                        reduceMotion: !shouldAnimate
                    )
                )
        }
    }
}

/// Shared single-`TimelineView` thinking indicator pairing the 3x3 lattice mark and
/// shimmer status text on one synchronized 30 Hz timer instead of dual timers.
private struct ZDRThinkingAnimatedPair: View {
    let status: String
    let markSize: CGFloat
    let markTint: Color
    let isActive: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let shouldAnimate = isActive && !ZDRMotion.effectiveReduceMotion(reduceMotion) && scenePhase == .active

        TimelineView(
            .animation(
                minimumInterval: ZDRThinkingPulseMath.thinkingFrameInterval,
                paused: !shouldAnimate
            )
        ) { context in
            let time = shouldAnimate ? context.date.timeIntervalSinceReferenceDate : 0.0
            HStack(spacing: ZDRSpacing.xs) {
                ZDRThinkingPulseCanvas(
                    size: markSize,
                    tint: markTint,
                    isActive: isActive,
                    time: time,
                    shouldAnimate: shouldAnimate
                )

                Text(status)
                    .textRenderer(
                        ZDRThinkingShimmerRenderer(
                            time: time,
                            reduceMotion: !shouldAnimate
                        )
                    )
                    .font(ZDRTypography.metadata.weight(.medium))
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .lineLimit(1)
            }
        }
    }
}

// MARK: - Quiet Thinking Row (Synchronized Sculptural Mark & Luminance Sweep)

/// Calm editorial progress indicator pairing the 3x3 micro-lattice mark,
/// a whisper-quiet `TextRenderer` luminance sweep on the real status verb driven by
/// a single shared 30 Hz `TimelineView`, and tabular numeric elapsed seconds.
public struct QuietThinkingRow: View {
    public let status: String
    public let elapsedSeconds: Int?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(status: String = "Thinking", elapsedSeconds: Int? = nil) {
        self.status = status
        self.elapsedSeconds = elapsedSeconds
    }

    public var body: some View {
        HStack(spacing: ZDRSpacing.xs) {
            ZDRThinkingAnimatedPair(
                status: status,
                markSize: 14,
                markTint: ZDRColor.inkSecondary,
                isActive: true
            )

            if let elapsedSeconds, elapsedSeconds > 0 {
                Text("\(elapsedSeconds)s")
                    .font(ZDRTypography.metadata.monospacedDigit())
                    .foregroundStyle(ZDRColor.inkTertiary)
                    .contentTransition(.numericText())
                    .animation(ZDRMotion.snappy(reduceMotion: reduceMotion), value: elapsedSeconds)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Semantic Status Pill Badge (Non-Color-Only)

public enum ZDRStatusTone: Sendable {
    case neutral
    case positive
    case warning
    case danger

    var foreground: Color {
        switch self {
        case .neutral: return ZDRColor.inkSecondary
        case .positive: return ZDRColor.positive
        case .warning: return ZDRColor.warning
        case .danger: return ZDRColor.dangerText
        }
    }

    var background: Color {
        switch self {
        case .neutral: return ZDRColor.surfaceElevated
        case .positive: return ZDRColor.positiveTint
        case .warning: return ZDRColor.warningTint
        case .danger: return ZDRColor.dangerTint
        }
    }

    var border: Color {
        switch self {
        case .neutral: return ZDRColor.hairline
        case .positive: return ZDRColor.positive.opacity(0.28)
        case .warning: return ZDRColor.warning.opacity(0.32)
        case .danger: return ZDRColor.danger.opacity(0.35)
        }
    }
}

/// Non-color-only semantic status pill always pairing an SF Symbol and concise text.
public struct StatusPillBadge: View {
    public let systemImage: String
    public let label: String
    public let tone: ZDRStatusTone

    public init(systemImage: String, label: String, tone: ZDRStatusTone = .neutral) {
        self.systemImage = systemImage
        self.label = label
        self.tone = tone
    }

    public var body: some View {
        HStack(spacing: ZDRSpacing.xxs) {
            Image(systemName: systemImage)
                .font(.caption2.weight(.medium))
                .accessibilityHidden(true)
            Text(label)
                .font(.caption.weight(.medium))
                .lineLimit(1)
        }
        .foregroundStyle(tone.foreground)
        .padding(.horizontal, ZDRSpacing.xs)
        .padding(.vertical, ZDRSpacing.xxs)
        .background(tone.background, in: Capsule())
        .zdrHairlineBorder(in: Capsule(), color: tone.border, strongColor: tone.foreground)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Inline Section Notice (Full Border, Zero Left-Edge Accent Bar)

/// Calm notice container for high-risk warnings, offline notices, and recovery prompts.
/// Uses a full 1px border, subtle semantic tint, and leading SF Symbol (never a left bar).
public struct ZDRSectionNotice: View {
    public let systemImage: String
    public let message: String
    public let tone: ZDRStatusTone
    public let actionTitle: String?
    public let onAction: (() -> Void)?
    public let secondaryActionTitle: String?
    public let onSecondaryAction: (() -> Void)?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(
        systemImage: String,
        message: String,
        tone: ZDRStatusTone,
        actionTitle: String? = nil,
        onAction: (() -> Void)? = nil,
        secondaryActionTitle: String? = nil,
        onSecondaryAction: (() -> Void)? = nil
    ) {
        self.systemImage = systemImage
        self.message = message
        self.tone = tone
        self.actionTitle = actionTitle
        self.onAction = onAction
        self.secondaryActionTitle = secondaryActionTitle
        self.onSecondaryAction = onSecondaryAction
    }

    public nonisolated static func shouldStackActions(
        dynamicTypeSize: DynamicTypeSize,
        hasPrimaryAction: Bool,
        hasSecondaryAction: Bool
    ) -> Bool {
        guard hasPrimaryAction || hasSecondaryAction else { return false }
        if dynamicTypeSize.isAccessibilitySize {
            return true
        }
        return hasPrimaryAction && hasSecondaryAction && dynamicTypeSize >= .xLarge
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: ZDRRadius.tool, style: .continuous)
        let hasPrimary = actionTitle != nil && onAction != nil
        let hasSecondary = secondaryActionTitle != nil && onSecondaryAction != nil
        let hasActions = hasPrimary || hasSecondary
        let stackActions = Self.shouldStackActions(
            dynamicTypeSize: dynamicTypeSize,
            hasPrimaryAction: hasPrimary,
            hasSecondaryAction: hasSecondary
        )

        Group {
            if stackActions {
                VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                    HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                        noticeIcon
                            .padding(.top, 2)
                        noticeMessage
                    }

                    if dynamicTypeSize.isAccessibilitySize && hasPrimary && hasSecondary {
                        VStack(alignment: .leading, spacing: 0) {
                            noticeActionButtons(stacked: true)
                        }
                    } else {
                        HStack(spacing: ZDRSpacing.md) {
                            noticeActionButtons(stacked: true)
                            Spacer(minLength: 0)
                        }
                    }
                }
            } else {
                HStack(alignment: dynamicTypeSize.isAccessibilitySize ? .top : .center, spacing: ZDRSpacing.sm) {
                    noticeIcon
                        .padding(.top, dynamicTypeSize.isAccessibilitySize ? 2 : 0)
                    noticeMessage
                    if hasActions {
                        HStack(spacing: ZDRSpacing.xs) {
                            noticeActionButtons(stacked: false)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, ZDRSpacing.sm)
        .padding(.vertical, ZDRSpacing.xs)
        .background(ZDRColor.surface, in: shape)
        .background(tone.background, in: shape)
        .zdrHairlineBorder(in: shape, color: tone.border, strongColor: tone.foreground)
    }

    private var noticeIcon: some View {
        Image(systemName: systemImage)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(tone.foreground)
            .accessibilityHidden(true)
    }

    private var noticeMessage: some View {
        Text(message)
            .font(ZDRTypography.metadata)
            .foregroundStyle(tone == .danger ? ZDRColor.dangerText : ZDRColor.inkPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func noticeActionButtons(stacked: Bool) -> some View {
        if let secondaryActionTitle, let onSecondaryAction {
            Button(secondaryActionTitle, action: onSecondaryAction)
                .font(ZDRTypography.metadata.weight(.medium))
                .foregroundStyle(ZDRColor.inkSecondary)
                .fixedSize(horizontal: !stacked, vertical: true)
                .frame(
                    minWidth: ZDRSpacing.minTouchTarget,
                    minHeight: ZDRSpacing.minTouchTarget,
                    alignment: stacked ? .leading : .center
                )
                .contentShape(Rectangle())
                .buttonStyle(.plain)
        }

        if let actionTitle, let onAction {
            Button(actionTitle, action: onAction)
                .font(ZDRTypography.metadata.weight(.semibold))
                .foregroundStyle(ZDRColor.inkPrimary)
                .fixedSize(horizontal: !stacked, vertical: true)
                .frame(
                    minWidth: ZDRSpacing.minTouchTarget,
                    minHeight: ZDRSpacing.minTouchTarget,
                    alignment: stacked ? .leading : .center
                )
                .contentShape(Rectangle())
                .buttonStyle(.plain)
        }
    }
}

// MARK: - Unified Diff Well (Opaque Layer 1 Content)

/// Recessed monospace unified diff viewer with tabular line numbers, semantic
/// addition/deletion tints, horizontal scrolling, Copy action, and optional expand trigger.
public struct UnifiedDiffWell: View {
    public let filePath: String
    public let unifiedDiff: String
    public let addedLines: Int?
    public let removedLines: Int?
    public let maxHeight: CGFloat?
    public let embedded: Bool
    public let onCopy: ((String) -> Void)?
    public let onExpand: (() -> Void)?

    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled
    @State private var copyFeedback: ZDRTransientFeedbackState
    @State private var wellWidth: CGFloat = 0

    public init(
        filePath: String,
        unifiedDiff: String,
        addedLines: Int? = nil,
        removedLines: Int? = nil,
        maxHeight: CGFloat? = 260,
        embedded: Bool = false,
        onCopy: ((String) -> Void)? = nil,
        onExpand: (() -> Void)? = nil
    ) {
        self.init(
            filePath: filePath,
            unifiedDiff: unifiedDiff,
            addedLines: addedLines,
            removedLines: removedLines,
            maxHeight: maxHeight,
            embedded: embedded,
            copyFeedback: ZDRTransientFeedbackState(),
            onCopy: onCopy,
            onExpand: onExpand
        )
    }

    internal init(
        filePath: String,
        unifiedDiff: String,
        addedLines: Int? = nil,
        removedLines: Int? = nil,
        maxHeight: CGFloat? = 260,
        embedded: Bool = false,
        copyFeedback: ZDRTransientFeedbackState,
        onCopy: ((String) -> Void)? = nil,
        onExpand: (() -> Void)? = nil
    ) {
        self.filePath = filePath
        self.unifiedDiff = unifiedDiff
        self.addedLines = addedLines
        self.removedLines = removedLines
        self.maxHeight = maxHeight
        self.embedded = embedded
        self._copyFeedback = State(initialValue: copyFeedback)
        self.onCopy = onCopy
        self.onExpand = onExpand
    }

    public var body: some View {
        let parsed = ZDRMarkdownCache.shared.parsedDiff(for: unifiedDiff)
        let adds = addedLines ?? parsed.addedCount
        let dels = removedLines ?? parsed.removedCount
        let shape = RoundedRectangle(cornerRadius: ZDRRadius.tool, style: .continuous)

        let bodyStack = VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: ZDRSpacing.xs) {
                if embedded {
                    Text("Diff")
                        .font(ZDRTypography.micro)
                        .foregroundStyle(ZDRColor.inkTertiary)
                } else {
                    Text(filePath)
                        .font(ZDRTypography.metadata.monospaced())
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: ZDRSpacing.xs)

                if !embedded {
                    HStack(spacing: ZDRSpacing.xxs) {
                        if adds > 0 {
                            Text("+\(adds)")
                                .foregroundStyle(ZDRColor.positive)
                        }
                        if dels > 0 {
                            Text("-\(dels)")
                                .foregroundStyle(ZDRColor.danger)
                        }
                    }
                    .font(ZDRTypography.micro.monospacedDigit())
                }

                if let onExpand, parsed.lines.count > 10 {
                    Button(action: onExpand) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.caption)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Expand diff"))
                }

                Button(action: performCopyDiff) {
                    Image(systemName: copyFeedback.isActive ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                        .contentTransition(.symbolEffect(.replace))
                        .foregroundStyle(copyFeedback.isActive ? ZDRColor.positive : ZDRColor.inkSecondary)
                        .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(copyFeedback.isActive ? "Copied diff" : "Copy diff"))
            }
            .padding(.leading, ZDRSpacing.sm)
            .padding(.trailing, ZDRSpacing.xxs)

            Divider()
                .overlay(ZDRColor.hairline)

            diffScrollBody(lines: parsed.lines)
        }

        Group {
            if embedded {
                bodyStack
                    .background(ZDRColor.codeWell)
            } else {
                bodyStack
                    .background(ZDRColor.codeWell, in: shape)
                    .zdrHairlineBorder(in: shape)
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            if newWidth > 0 && abs(newWidth - wellWidth) > 0.5 {
                wellWidth = newWidth
            }
        }
        .sensoryFeedback(trigger: copyFeedback.isActive) {
            (hapticsEnabled && copyFeedback.isActive) ? .selection : nil
        }
        .onDisappear {
            copyFeedback.cancel()
        }
    }

    @ViewBuilder
    private func diffScrollBody(lines: [DiffLine]) -> some View {
        let rows = LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(lines) { line in
                HStack(alignment: .top, spacing: ZDRSpacing.xs) {
                    Text(line.lineNumberLabel)
                        .font(ZDRTypography.micro.monospacedDigit())
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .frame(minWidth: 28, alignment: .trailing)
                        .accessibilityHidden(true)

                    Text(line.text)
                        .font(ZDRTypography.codeBlock)
                        .foregroundStyle(line.foreground)
                        .fixedSize(horizontal: true, vertical: false)

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, ZDRSpacing.sm)
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(line.background)
            }
        }
        .frame(minWidth: wellWidth, alignment: .leading)
        .padding(.vertical, ZDRSpacing.xs)

        if let maxHeight {
            ScrollView([.horizontal, .vertical], showsIndicators: true) {
                rows
            }
            .scrollEdgeEffectStyle(.soft, for: .horizontal)
            .textSelection(.enabled)
            .frame(maxHeight: maxHeight)
        } else {
            ScrollView(.horizontal, showsIndicators: true) {
                rows
            }
            .scrollEdgeEffectStyle(.soft, for: .horizontal)
            .textSelection(.enabled)
        }
    }

    internal func performCopyDiff() {
        copyFeedback.trigger { onCopy?(unifiedDiff) }
    }
}

public struct DiffLine: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case hunk
        case addition
        case deletion
        case context
    }

    public let id: Int
    public let kind: Kind
    public let oldNumber: Int?
    public let newNumber: Int?
    public let text: String

    public init(id: Int, kind: Kind, oldNumber: Int?, newNumber: Int?, text: String) {
        self.id = id
        self.kind = kind
        self.oldNumber = oldNumber
        self.newNumber = newNumber
        self.text = text
    }

    public var lineNumberLabel: String {
        switch kind {
        case .hunk: return ""
        case .addition: return newNumber.map(String.init) ?? ""
        case .deletion: return oldNumber.map(String.init) ?? ""
        case .context: return newNumber.map(String.init) ?? oldNumber.map(String.init) ?? ""
        }
    }

    public var foreground: Color {
        switch kind {
        case .hunk: return ZDRColor.inkTertiary
        case .addition: return ZDRColor.inkPrimary
        case .deletion: return ZDRColor.dangerText
        case .context: return ZDRColor.inkSecondary
        }
    }

    public var background: Color {
        switch kind {
        case .hunk: return Color.clear
        case .addition: return ZDRColor.positiveTint
        case .deletion: return ZDRColor.dangerTint
        case .context: return Color.clear
        }
    }
}

public struct ParsedDiff: Equatable, Sendable {
    public let lines: [DiffLine]
    public let addedCount: Int
    public let removedCount: Int

    public init(lines: [DiffLine], addedCount: Int, removedCount: Int) {
        self.lines = lines
        self.addedCount = addedCount
        self.removedCount = removedCount
    }
}

internal enum UnifiedDiffParser {
    static func parse(_ raw: String) -> ParsedDiff {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let rawLines = normalized.components(separatedBy: "\n")

        var result: [DiffLine] = []
        var oldLine = 1
        var newLine = 1
        var added = 0
        var removed = 0

        for (index, line) in rawLines.enumerated() {
            if line.hasPrefix("@@") {
                if let (o, n) = parseHunkHeader(line) {
                    oldLine = o
                    newLine = n
                }
                result.append(DiffLine(id: index, kind: .hunk, oldNumber: nil, newNumber: nil, text: line))
            } else if line.hasPrefix("+++") || line.hasPrefix("---") {
                // Skip redundant unified diff file headers; filename is already shown in the well header.
                continue
            } else if line.hasPrefix("+") {
                added += 1
                result.append(DiffLine(id: index, kind: .addition, oldNumber: nil, newNumber: newLine, text: line))
                newLine += 1
            } else if line.hasPrefix("-") {
                removed += 1
                result.append(DiffLine(id: index, kind: .deletion, oldNumber: oldLine, newNumber: nil, text: line))
                oldLine += 1
            } else {
                result.append(DiffLine(id: index, kind: .context, oldNumber: oldLine, newNumber: newLine, text: line))
                oldLine += 1
                newLine += 1
            }
        }
        return ParsedDiff(lines: result, addedCount: added, removedCount: removed)
    }

    private static func parseHunkHeader(_ header: String) -> (Int, Int)? {
        // Parses `@@ -oldStart,count +newStart,count @@`
        let parts = header.split(separator: " ")
        guard parts.count >= 3 else { return nil }
        let oldToken = parts[1].dropFirst().split(separator: ",").first.flatMap { Int($0) }
        let newToken = parts[2].dropFirst().split(separator: ",").first.flatMap { Int($0) }
        guard let oldToken, let newToken else { return nil }
        return (oldToken, newToken)
    }
}

// MARK: - Collapsible Tool Trace Row (Opaque Layer 1 Content)

public enum ZDRToolRowStatus: Sendable, Equatable {
    case running
    case completed(summary: String?)
    case failed(summary: String?)
    case diff(added: Int, removed: Int)
}

/// Single-line `44 pt` opaque tool disclosure row expanding smoothly into
/// an optional recessed command preview, unified diff, or monospace output. Zero glass.
public struct CollapsibleToolRow: View {
    public let systemImage: String
    public let title: String
    public let status: ZDRToolRowStatus
    public let commandPreview: String?
    public let output: String?
    public let diffFilePath: String?
    public let unifiedDiff: String?
    public let onCopy: ((String) -> Void)?
    public let onExpandDiff: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled
    @State private var isExpanded: Bool
    @State private var copyFeedback: ZDRTransientFeedbackState
    @State private var commandCopyFeedback: ZDRTransientFeedbackState

    public init(
        systemImage: String = "terminal",
        title: String,
        status: ZDRToolRowStatus = .completed(summary: nil),
        commandPreview: String? = nil,
        output: String? = nil,
        diffFilePath: String? = nil,
        unifiedDiff: String? = nil,
        initiallyExpanded: Bool = false,
        onCopy: ((String) -> Void)? = nil,
        onExpandDiff: (() -> Void)? = nil
    ) {
        self.init(
            systemImage: systemImage,
            title: title,
            status: status,
            commandPreview: commandPreview,
            output: output,
            diffFilePath: diffFilePath,
            unifiedDiff: unifiedDiff,
            initiallyExpanded: initiallyExpanded,
            copyFeedback: ZDRTransientFeedbackState(),
            commandCopyFeedback: ZDRTransientFeedbackState(),
            onCopy: onCopy,
            onExpandDiff: onExpandDiff
        )
    }

    internal init(
        systemImage: String = "terminal",
        title: String,
        status: ZDRToolRowStatus = .completed(summary: nil),
        commandPreview: String? = nil,
        output: String? = nil,
        diffFilePath: String? = nil,
        unifiedDiff: String? = nil,
        initiallyExpanded: Bool = false,
        copyFeedback: ZDRTransientFeedbackState,
        commandCopyFeedback: ZDRTransientFeedbackState = ZDRTransientFeedbackState(),
        onCopy: ((String) -> Void)? = nil,
        onExpandDiff: (() -> Void)? = nil
    ) {
        self.systemImage = systemImage
        self.title = title
        self.status = status
        self.commandPreview = commandPreview
        self.output = output
        self.diffFilePath = diffFilePath
        self.unifiedDiff = unifiedDiff
        self._isExpanded = State(initialValue: initiallyExpanded)
        self._copyFeedback = State(initialValue: copyFeedback)
        self._commandCopyFeedback = State(initialValue: commandCopyFeedback)
        self.onCopy = onCopy
        self.onExpandDiff = onExpandDiff
    }

    /// Formats an optional tool command preview, prepending `$ ` exclusively for
    /// shell tools (`systemImage == "terminal"`) without duplicating an existing prefix.
    public nonisolated static func formattedCommandPreview(
        _ commandPreview: String?,
        systemImage: String
    ) -> String? {
        guard let commandPreview else { return nil }
        let trimmed = commandPreview.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if systemImage == "terminal" {
            return trimmed.hasPrefix("$ ") ? trimmed : "$ \(trimmed)"
        }
        return trimmed
    }

    private var formattedCommand: String? {
        Self.formattedCommandPreview(commandPreview, systemImage: systemImage)
    }

    private var hasDetails: Bool {
        let hasCmd = formattedCommand != nil
        let hasOut = output.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        let hasDiff = unifiedDiff.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        return hasCmd || hasOut || hasDiff
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: ZDRRadius.tool, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            Button(action: performToggleExpanded) {
                HStack(spacing: ZDRSpacing.xs) {
                    Image(systemName: systemImage)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(leadingIconColor)
                        .frame(width: 18)
                        .accessibilityHidden(true)

                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title)
                                .font(ZDRTypography.control)
                                .foregroundStyle(ZDRColor.inkPrimary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                            trailingStatusView
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(title)
                            .font(ZDRTypography.control)
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        trailingStatusView
                    }

                    if hasDetails {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(ZDRColor.inkTertiary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, ZDRSpacing.sm)
                .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? ZDRSpacing.xs : 0)
                .frame(minHeight: ZDRSpacing.minTouchTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!hasDetails)
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text(isExpanded ? "Expanded" : "Collapsed"))

            if isExpanded && hasDetails {
                Divider()
                    .overlay(ZDRColor.hairline)

                VStack(alignment: .leading, spacing: 0) {
                    if let formattedCommand {
                        commandWell(formattedCommand)
                    }

                    if let unifiedDiff, !unifiedDiff.isEmpty {
                        if formattedCommand != nil {
                            Divider()
                                .overlay(ZDRColor.hairline)
                        }
                        UnifiedDiffWell(
                            filePath: diffFilePath ?? "Changes",
                            unifiedDiff: unifiedDiff,
                            maxHeight: 240,
                            embedded: true,
                            onCopy: onCopy,
                            onExpand: onExpandDiff
                        )
                    }

                    if let output, !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if formattedCommand != nil || (unifiedDiff.map { !$0.isEmpty } ?? false) {
                            Divider()
                                .overlay(ZDRColor.hairline)
                        }
                        outputWell(output)
                    }
                }
                .background(ZDRColor.codeWell)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(ZDRColor.surface)
        .clipShape(shape)
        .zdrHairlineBorder(in: shape)
        .zdrSensoryFeedback(.selection, trigger: isExpanded, enabled: hapticsEnabled)
        .sensoryFeedback(trigger: copyFeedback.isActive) {
            (hapticsEnabled && copyFeedback.isActive) ? .selection : nil
        }
        .sensoryFeedback(trigger: commandCopyFeedback.isActive) {
            (hapticsEnabled && commandCopyFeedback.isActive) ? .selection : nil
        }
        .onDisappear {
            copyFeedback.cancel()
            commandCopyFeedback.cancel()
        }
    }

    private var leadingIconColor: Color {
        switch status {
        case .running: return ZDRColor.inkPrimary
        case .completed: return ZDRColor.inkSecondary
        case .failed: return ZDRColor.danger
        case .diff: return ZDRColor.inkSecondary
        }
    }

    @ViewBuilder
    private var trailingStatusView: some View {
        switch status {
        case .running:
            ZDRThinkingPulseMark(size: 12, tint: ZDRColor.inkSecondary, isActive: true)

        case let .completed(summary):
            if let summary, !summary.isEmpty {
                Text(summary)
                    .font(ZDRTypography.micro.monospacedDigit())
                    .foregroundStyle(ZDRColor.inkTertiary)
            }

        case let .failed(summary):
            HStack(spacing: ZDRSpacing.xxs) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.caption2)
                Text(summary ?? "Failed")
                    .font(ZDRTypography.micro)
            }
            .foregroundStyle(ZDRColor.dangerText)

        case let .diff(added, removed):
            HStack(spacing: ZDRSpacing.xxs) {
                if added > 0 {
                    Text("+\(added)")
                        .foregroundStyle(ZDRColor.positive)
                }
                if removed > 0 {
                    Text("-\(removed)")
                        .foregroundStyle(ZDRColor.danger)
                }
            }
            .font(ZDRTypography.micro.monospacedDigit())
        }
    }

    private func commandWell(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Command")
                    .font(ZDRTypography.micro)
                    .foregroundStyle(ZDRColor.inkTertiary)
                Spacer()
                Button(action: { performCopyCommand(formattedText: text) }) {
                    Image(systemName: commandCopyFeedback.isActive ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                        .contentTransition(.symbolEffect(.replace))
                        .foregroundStyle(commandCopyFeedback.isActive ? ZDRColor.positive : ZDRColor.inkSecondary)
                        .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(commandCopyFeedback.isActive ? "Copied command" : "Copy command"))
            }
            .padding(.leading, ZDRSpacing.sm)
            .padding(.trailing, ZDRSpacing.xxs)

            ScrollView(.vertical, showsIndicators: true) {
                Text(text)
                    .font(ZDRTypography.codeBlock)
                    .lineSpacing(3)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding([.horizontal, .bottom], ZDRSpacing.sm)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 140)
        }
        .background(ZDRColor.codeWell)
    }

    private func outputWell(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Output")
                    .font(ZDRTypography.micro)
                    .foregroundStyle(ZDRColor.inkTertiary)
                Spacer()
                Button(action: { performCopyOutput(text) }) {
                    Image(systemName: copyFeedback.isActive ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                        .contentTransition(.symbolEffect(.replace))
                        .foregroundStyle(copyFeedback.isActive ? ZDRColor.positive : ZDRColor.inkSecondary)
                        .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(copyFeedback.isActive ? "Copied output" : "Copy output"))
            }
            .padding(.leading, ZDRSpacing.sm)
            .padding(.trailing, ZDRSpacing.xxs)

            ScrollView(.vertical, showsIndicators: true) {
                Text(text)
                    .font(ZDRTypography.codeBlock)
                    .lineSpacing(3)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding([.horizontal, .bottom], ZDRSpacing.sm)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 220)
        }
        .background(ZDRColor.codeWell)
    }

    internal func performToggleExpanded() {
        guard hasDetails else { return }
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            isExpanded.toggle()
        }
    }

    internal func performCopyCommand(formattedText: String) {
        commandCopyFeedback.trigger {
            let rawCopy = commandPreview?.trimmingCharacters(in: .whitespacesAndNewlines)
            onCopy?(rawCopy?.isEmpty == false ? (rawCopy ?? formattedText) : formattedText)
        }
    }

    internal func performCopyOutput(_ text: String) {
        copyFeedback.trigger { onCopy?(text) }
    }
}

// MARK: - Verification Code Display (Pairing)

/// Large tabular monospace 6-digit verification code for device pairing.
/// Zero cryptographic jargon; VoiceOver announces each digit clearly.
public struct VerificationCodeDisplay: View {
    public let code: String
    public let caption: String

    public init(
        code: String,
        caption: String = "Confirm this verification code matches your computer."
    ) {
        self.code = code
        self.caption = caption
    }

    private var formattedCode: String {
        let stripped = code.filter { !$0.isWhitespace }
        guard stripped.count == 6 else { return code }
        let idx = stripped.index(stripped.startIndex, offsetBy: 3)
        return "\(stripped[..<idx]) \(stripped[idx...])"
    }

    private var spokenDigits: String {
        code.filter { !$0.isWhitespace }.map(String.init).joined(separator: " ")
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: ZDRRadius.card, style: .continuous)
        VStack(spacing: ZDRSpacing.sm) {
            Text(formattedCode)
                .font(ZDRTypography.verificationCode)
                .monospacedDigit()
                .tracking(3)
                .foregroundStyle(ZDRColor.inkPrimary)
                .padding(.vertical, ZDRSpacing.lg)
                .padding(.horizontal, ZDRSpacing.xl)
                .frame(maxWidth: .infinity)
                .background(ZDRColor.codeWell, in: shape)
                .zdrHairlineBorder(in: shape, color: ZDRColor.hairlineStrong, strongColor: ZDRColor.hairlineStrong)
                .accessibilityLabel(Text("Verification code, \(spokenDigits)"))

            Text(caption)
                .font(ZDRTypography.metadata)
                .foregroundStyle(ZDRColor.inkSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Curated Live Thinking Box (Opaque Layer 1 Content)

/// Pure math helpers for the live reasoning viewport's throttled auto-scroll.
public enum ZDRReasoningViewportMath: Sendable {
    public static let minimumAutoScrollInterval: TimeInterval = 0.12

    public static func shouldAutoScroll(
        now: TimeInterval,
        lastScrollAt: TimeInterval,
        minimumInterval: TimeInterval = minimumAutoScrollInterval
    ) -> Bool {
        now - lastScrollAt >= max(0.016, minimumInterval)
    }
}

/// Tactile, living reasoning container that streams live thoughts inside a compact
/// auto-scrolling 3-line viewport with native soft vertical scroll edge effects, a
/// sculptural micro-lattice mark, and a whisper-quiet luminance sweep, then smoothly
/// folds into an understated summary row ("Thought for 8s") once prose starts or thinking completes.
public struct ZDRReasoningDisclosure: View {
    public let durationSeconds: Int?
    public let reasoningText: String
    public let reasoningWordCount: Int?
    public let isStreaming: Bool
    public let onCopy: ((String) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @State private var isExpanded: Bool
    @State private var lastAutoScrollAt: TimeInterval = 0
    @State private var copyFeedback: ZDRTransientFeedbackState

    public init(
        durationSeconds: Int? = nil,
        reasoningText: String,
        reasoningWordCount: Int? = nil,
        isStreaming: Bool = false,
        initiallyExpanded: Bool = false,
        onCopy: ((String) -> Void)? = nil
    ) {
        self.init(
            durationSeconds: durationSeconds,
            reasoningText: reasoningText,
            reasoningWordCount: reasoningWordCount,
            isStreaming: isStreaming,
            initiallyExpanded: initiallyExpanded,
            copyFeedback: ZDRTransientFeedbackState(),
            onCopy: onCopy
        )
    }

    internal init(
        durationSeconds: Int? = nil,
        reasoningText: String,
        reasoningWordCount: Int? = nil,
        isStreaming: Bool = false,
        initiallyExpanded: Bool = false,
        copyFeedback: ZDRTransientFeedbackState,
        onCopy: ((String) -> Void)? = nil
    ) {
        self.durationSeconds = durationSeconds
        self.reasoningText = reasoningText
        self.reasoningWordCount = reasoningWordCount
        self.isStreaming = isStreaming
        self._isExpanded = State(initialValue: initiallyExpanded)
        self._copyFeedback = State(initialValue: copyFeedback)
        self.onCopy = onCopy
    }

    private var completedTitle: String {
        if let durationSeconds, durationSeconds > 0 {
            return "Thought for \(durationSeconds)s"
        }
        return "Reasoning"
    }

    internal var wordCount: Int {
        if let reasoningWordCount {
            return max(0, reasoningWordCount)
        }
        return reasoningText.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }

    private var containerRadius: CGFloat {
        (isStreaming || isExpanded) ? ZDRRadius.card : 12
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: containerRadius, style: .continuous)

        VStack(alignment: .leading, spacing: 0) {
            if isStreaming {
                streamingHeader
            } else {
                completedHeader
            }

            if isStreaming {
                ZDRHairlineDivider()
                liveThoughtViewport
            } else if isExpanded {
                ZDRHairlineDivider()
                expandedCompletedBody
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(ZDRColor.surface, in: shape)
        .clipShape(shape)
        .zdrHairlineBorder(in: shape)
        .animation(ZDRMotion.smooth(reduceMotion: reduceMotion), value: isStreaming)
        .animation(ZDRMotion.smooth(reduceMotion: reduceMotion), value: isExpanded)
        .onChange(of: isStreaming) { wasStreaming, nowStreaming in
            if wasStreaming && !nowStreaming {
                withAnimation(ZDRMotion.smooth(reduceMotion: reduceMotion)) {
                    isExpanded = false
                }
            }
        }
        .zdrSensoryFeedback(.selection, trigger: isExpanded, enabled: hapticsEnabled)
        .sensoryFeedback(trigger: copyFeedback.isActive) {
            (hapticsEnabled && copyFeedback.isActive) ? .selection : nil
        }
        .onDisappear {
            copyFeedback.cancel()
        }
    }

    private var streamingHeader: some View {
        Button(action: performToggleExpanded) {
            HStack(spacing: ZDRSpacing.xs) {
                ZDRThinkingAnimatedPair(
                    status: "Thinking",
                    markSize: 14,
                    markTint: ZDRColor.inkPrimary,
                    isActive: isStreaming
                )

                if let durationSeconds, durationSeconds > 0 {
                    Text("\(durationSeconds)s")
                        .font(ZDRTypography.metadata.monospacedDigit())
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .contentTransition(.numericText())
                        .animation(ZDRMotion.snappy(reduceMotion: reduceMotion), value: durationSeconds)
                }

                Spacer(minLength: ZDRSpacing.xs)

                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(ZDRColor.inkTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, ZDRSpacing.sm)
            .frame(minHeight: ZDRSpacing.minTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(durationSeconds.map { "Thinking, \($0) seconds" } ?? "Thinking"))
        .accessibilityValue(Text(isExpanded ? "Expanded" : "Compact preview"))
    }

    /// Maximum trailing UTF-8 byte window rendered inside the compact live reasoning
    /// viewport so multi-thousand-token thinking traces never run a 120 Hz `TextRenderer`
    /// across tens of thousands of offscreen characters.
    public nonisolated static let liveViewportMaxBytes: Int = 1_600

    /// Returns a clean character/line/word-aligned trailing window of `text` bounded to
    /// at most `maxBytes` UTF-8 bytes for the compact live reasoning preview.
    public nonisolated static func liveReasoningViewportWindow(
        for text: String,
        maxBytes: Int = liveViewportMaxBytes
    ) -> String {
        let safeLimit = max(1, maxBytes)
        let utf8 = text.utf8
        guard utf8.count > safeLimit else {
            return text
        }
        var start = utf8.index(utf8.endIndex, offsetBy: -safeLimit)
        while start < text.endIndex && start.samePosition(in: text) == nil {
            start = utf8.index(after: start)
        }
        guard start < text.endIndex else {
            return String(text.suffix(1))
        }
        let remaining = utf8.distance(from: start, to: utf8.endIndex)
        let searchBudget = min(160, remaining / 2)
        if searchBudget > 0 {
            let searchLimit = utf8.index(start, offsetBy: searchBudget)
            var scan = start
            var firstWhitespaceAfter: String.Index?
            while scan < searchLimit {
                let byte = utf8[scan]
                if byte == 0x0A {
                    return String(text[utf8.index(after: scan)...])
                }
                if firstWhitespaceAfter == nil && (byte == 0x20 || byte == 0x09) {
                    firstWhitespaceAfter = utf8.index(after: scan)
                }
                scan = utf8.index(after: scan)
            }
            if let spaceBoundary = firstWhitespaceAfter {
                return String(text[spaceBoundary...])
            }
        }
        return String(text[start...])
    }

    private var liveThoughtViewport: some View {
        let compactHeight: CGFloat = dynamicTypeSize.isAccessibilitySize ? 112 : 76
        let minHeight: CGFloat = isExpanded ? 120 : compactHeight
        let maxHeight: CGFloat = isExpanded ? 320 : compactHeight

        return ScrollViewReader { scrollProxy in
            ScrollView(.vertical, showsIndicators: isExpanded) {
                VStack(alignment: .leading, spacing: 0) {
                    Group {
                        if isExpanded {
                            Text(reasoningText)
                                .textSelection(.enabled)
                        } else {
                            StreamingTextRevealView(
                                text: Self.liveReasoningViewportWindow(for: reasoningText),
                                isStreaming: isStreaming
                            )
                        }
                    }
                    .font(ZDRTypography.metadata)
                    .lineSpacing(3)
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)

                    Color.clear
                        .frame(height: 1)
                        .id("live-thought-bottom")
                }
                .padding(.horizontal, ZDRSpacing.sm)
                .padding(.vertical, ZDRSpacing.sm)
            }
            .defaultScrollAnchor(.bottom)
            .scrollEdgeEffectStyle(.soft, for: .vertical)
            .frame(minHeight: minHeight, maxHeight: maxHeight, alignment: .top)
            .transaction { transaction in
                if isStreaming {
                    transaction.animation = nil
                }
            }
            .onAppear {
                lastAutoScrollAt = Date().timeIntervalSinceReferenceDate
                scrollProxy.scrollTo("live-thought-bottom", anchor: .bottom)
            }
            .onChange(of: reasoningText.utf8.count) { _, _ in
                guard !isExpanded else { return }
                let now = Date().timeIntervalSinceReferenceDate
                guard ZDRReasoningViewportMath.shouldAutoScroll(now: now, lastScrollAt: lastAutoScrollAt) else {
                    return
                }
                lastAutoScrollAt = now
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    scrollProxy.scrollTo("live-thought-bottom", anchor: .bottom)
                }
            }
        }
    }

    private var completedHeader: some View {
        Button(action: performToggleExpanded) {
            HStack(spacing: ZDRSpacing.xs) {
                Image(systemName: "sparkle")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .accessibilityHidden(true)

                Text(completedTitle)
                    .font(ZDRTypography.metadata.weight(.medium).monospacedDigit())
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .lineLimit(1)

                if !dynamicTypeSize.isAccessibilitySize && wordCount > 0 {
                    Text("· \(wordCount) \(wordCount == 1 ? "word" : "words")")
                        .font(ZDRTypography.micro.monospacedDigit())
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .lineLimit(1)
                }

                Spacer(minLength: ZDRSpacing.xs)

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(ZDRColor.inkTertiary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, ZDRSpacing.sm)
            .frame(minHeight: ZDRSpacing.minTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(completedTitle))
        .accessibilityValue(Text(isExpanded ? "Expanded" : "Collapsed"))
    }

    private var expandedCompletedBody: some View {
        VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
            Text(reasoningText)
                .font(ZDRTypography.metadata)
                .lineSpacing(3)
                .foregroundStyle(ZDRColor.inkSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.horizontal, ZDRSpacing.sm)
                .padding(.top, ZDRSpacing.sm)

            HStack {
                Spacer(minLength: 0)
                Button(action: performCopyReasoning) {
                    HStack(spacing: 4) {
                        Image(systemName: copyFeedback.isActive ? "checkmark" : "doc.on.doc")
                            .font(.caption.weight(.medium))
                            .contentTransition(.symbolEffect(.replace))
                        Text(copyFeedback.isActive ? "Copied" : "Copy")
                            .font(ZDRTypography.micro.weight(.medium))
                    }
                    .foregroundStyle(copyFeedback.isActive ? ZDRColor.positive : ZDRColor.inkTertiary)
                    .padding(.horizontal, ZDRSpacing.sm)
                    .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(copyFeedback.isActive ? "Copied reasoning" : "Copy reasoning"))
            }
        }
    }

    internal func performToggleExpanded() {
        withAnimation(ZDRMotion.smooth(reduceMotion: reduceMotion)) {
            isExpanded.toggle()
        }
    }

    internal func performCopyReasoning() {
        copyFeedback.trigger { onCopy?(reasoningText) }
    }
}

// MARK: - User Message Bubble (Opaque Layer 1 Content)

/// Right-aligned tailored asymmetric iOS user bubble (`ZDRColor.surfaceElevated` + 1px hairline).
public struct ZDRUserMessageBubble: View {
    public nonisolated static let maxVisibleAttachmentChips: Int = 3

    public let text: String
    public let attachmentNames: [String]
    public let photoDataList: [Data]
    public let photoIDs: [String]
    public let isHighlighted: Bool
    public let onTapPhoto: ((Int) -> Void)?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(
        text: String,
        attachmentNames: [String] = [],
        photoDataList: [Data] = [],
        photoIDs: [String] = [],
        isHighlighted: Bool = false,
        onTapPhoto: ((Int) -> Void)? = nil
    ) {
        self.text = text
        self.attachmentNames = attachmentNames
        self.photoDataList = photoDataList
        self.photoIDs = photoIDs
        self.isHighlighted = isHighlighted
        self.onTapPhoto = onTapPhoto
    }

    public nonisolated static func overflowAttachmentCount(totalCount: Int) -> Int {
        max(0, totalCount - maxVisibleAttachmentChips)
    }

    public nonisolated static func overflowAttachmentLabel(totalCount: Int) -> String? {
        let overflow = overflowAttachmentCount(totalCount: totalCount)
        guard overflow > 0 else { return nil }
        return "+\(overflow) more"
    }

    public nonisolated static func overflowAttachmentAccessibilityLabel(totalCount: Int) -> String? {
        let overflow = overflowAttachmentCount(totalCount: totalCount)
        guard overflow > 0 else { return nil }
        let noun = overflow == 1 ? "attachment" : "attachments"
        return "\(overflow) more \(noun), \(totalCount) total attachments"
    }

    private var bubbleShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: 20,
            bottomLeadingRadius: 20,
            bottomTrailingRadius: 6,
            topTrailingRadius: 20,
            style: .continuous
        )
    }

    public var body: some View {
        HStack {
            Spacer(minLength: ZDRSpacing.xxl)

            VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                if !photoDataList.isEmpty {
                    photoStrip
                }

                if !attachmentNames.isEmpty {
                    attachmentChipRow
                }

                if !text.isEmpty {
                    Text(text)
                        .font(ZDRTypography.userMessage)
                        .lineSpacing(3)
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(ZDRColor.surfaceElevated, in: bubbleShape)
            .zdrHairlineBorder(in: bubbleShape)
            .overlay {
                if isHighlighted {
                    bubbleShape
                        .strokeBorder(ZDRColor.brandAccent.opacity(0.82), lineWidth: 1.5)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    @ViewBuilder
    private var attachmentChipRow: some View {
        let visibleNames = Array(attachmentNames.prefix(Self.maxVisibleAttachmentChips))
        let overflowText = Self.overflowAttachmentLabel(totalCount: attachmentNames.count)
        let overflowA11y = Self.overflowAttachmentAccessibilityLabel(totalCount: attachmentNames.count)

        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: ZDRSpacing.xxs) {
                attachmentChips(visibleNames: visibleNames, overflowText: overflowText, overflowA11y: overflowA11y)
            }
        } else {
            HStack(spacing: ZDRSpacing.xxs) {
                attachmentChips(visibleNames: visibleNames, overflowText: overflowText, overflowA11y: overflowA11y)
            }
        }
    }

    @ViewBuilder
    private func attachmentChips(
        visibleNames: [String],
        overflowText: String?,
        overflowA11y: String?
    ) -> some View {
        ForEach(Array(visibleNames.enumerated()), id: \.offset) { _, name in
            HStack(spacing: ZDRSpacing.xxs) {
                Image(systemName: "paperclip")
                    .font(.caption2)
                    .accessibilityHidden(true)
                Text(name)
                    .font(ZDRTypography.micro.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .foregroundStyle(ZDRColor.inkSecondary)
            .padding(.horizontal, ZDRSpacing.xs)
            .padding(.vertical, 3)
            .background(ZDRColor.surface, in: Capsule())
            .zdrHairlineBorder(in: Capsule())
        }

        if let overflowText, let overflowA11y {
            Text(overflowText)
                .font(ZDRTypography.micro.weight(.medium).monospacedDigit())
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(ZDRColor.inkSecondary)
                .padding(.horizontal, ZDRSpacing.xs)
                .padding(.vertical, 3)
                .background(ZDRColor.surface, in: Capsule())
                .zdrHairlineBorder(in: Capsule())
                .layoutPriority(1)
                .accessibilityLabel(Text(overflowA11y))
                .accessibilityIdentifier("userBubble.attachmentOverflowBadge")
        }
    }

    @ViewBuilder
    private var photoStrip: some View {
        #if canImport(UIKit)
        HStack(spacing: ZDRSpacing.xs) {
            ForEach(Array(photoDataList.prefix(4).enumerated()), id: \.offset) { index, data in
                let photoKey = index < photoIDs.count ? photoIDs[index] : ""
                ZDRUserPhotoThumbnailView(
                    photoKey: photoKey,
                    data: data,
                    index: index,
                    onTap: onTapPhoto.map { handler in { handler(index) } }
                )
            }
        }
        #else
        EmptyView()
        #endif
    }
}

#if canImport(UIKit)
/// Cache-first, async-decoding photo thumbnail tile for `ZDRUserMessageBubble`.
/// Never calls synchronous `UIImage(data:)` on the main thread when the image cache misses.
private struct ZDRUserPhotoThumbnailView: View {
    let photoKey: String
    let data: Data
    let index: Int
    let onTap: (() -> Void)?

    @State private var loadedImage: UIImage?
    @State private var decodeFailed: Bool = false

    private var taskID: String {
        let fp = ZDRDecodedImageCache.fastFingerprint(for: data)
        return "\(photoKey)|\(data.count)|\(fp)"
    }

    private var displayImage: UIImage? {
        if let cached = ZDRDecodedImageCache.shared.cachedImage(
            forKey: photoKey,
            data: data,
            bucket: .thumb144
        ) {
            return cached
        }
        return loadedImage
    }

    var body: some View {
        let thumbShape = RoundedRectangle(cornerRadius: 12, style: .continuous)

        Group {
            if let uiImage = displayImage {
                Button {
                    onTap?()
                } label: {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 72, height: 72)
                        .clipShape(thumbShape)
                        .zdrHairlineBorder(in: thumbShape)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Attached photo \(index + 1)"))
            } else if !data.isEmpty && !decodeFailed {
                thumbShape
                    .fill(ZDRColor.surface)
                    .frame(width: 72, height: 72)
                    .zdrHairlineBorder(in: thumbShape)
                    .accessibilityHidden(true)
            }
        }
        .task(id: taskID) {
            decodeFailed = false
            if let cached = ZDRDecodedImageCache.shared.cachedImage(
                forKey: photoKey,
                data: data,
                bucket: .thumb144
            ) {
                loadedImage = cached
                return
            }
            loadedImage = nil
            let decoded = await ZDRDecodedImageCache.shared.loadImageAsync(
                forKey: photoKey,
                data: data,
                bucket: .thumb144
            )
            guard !Task.isCancelled else { return }
            if let decoded {
                loadedImage = decoded
            } else {
                decodeFailed = true
            }
        }
    }
}
#endif

// MARK: - Curated Chrome-Free UI Craft Primitives (Settings, Targets & Sidebar)

/// Warm-stone circular monogram avatar showing an account initial or a monochrome person symbol.
public struct ZDRMonogramAvatar: View {
    public let text: String?
    public let size: CGFloat

    public init(text: String?, size: CGFloat = 36) {
        self.text = text
        self.size = size
    }

    private var initialCharacter: String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, first.isLetter || first.isNumber else {
            return nil
        }
        return String(first).uppercased()
    }

    public var body: some View {
        ZStack {
            Circle()
                .fill(ZDRColor.surfaceElevated)
            if let initial = initialCharacter {
                Text(initial)
                    .font(size >= 44 ? .headline.weight(.semibold) : .subheadline.weight(.semibold))
                    .foregroundStyle(ZDRColor.inkPrimary)
            } else {
                Image(systemName: "person.fill")
                    .font(size >= 44 ? .body.weight(.medium) : .footnote.weight(.medium))
                    .foregroundStyle(ZDRColor.inkSecondary)
            }
        }
        .frame(width: size, height: size)
        .zdrHairlineBorder(in: Circle(), color: ZDRColor.hairlineStrong, strongColor: ZDRColor.hairlineStrong)
        .accessibilityHidden(true)
    }
}

/// Uniform rounded icon badge used across curated Settings, Targets, and Sidebar rows.
public struct ZDRSettingIcon: View {
    public let systemImage: String
    public let tone: ZDRStatusTone
    public let size: CGFloat
    public let cornerRadius: CGFloat
    public let elevatedOnSurface: Bool

    public init(
        systemImage: String,
        tone: ZDRStatusTone = .neutral,
        size: CGFloat = 30,
        cornerRadius: CGFloat = 8,
        elevatedOnSurface: Bool = false
    ) {
        self.systemImage = systemImage
        self.tone = tone
        self.size = size
        self.cornerRadius = cornerRadius
        self.elevatedOnSurface = elevatedOnSurface
    }

    private var badgeFill: Color {
        switch tone {
        case .neutral:
            return elevatedOnSurface ? ZDRColor.surface : ZDRColor.surfaceElevated
        case .positive:
            return ZDRColor.positiveTint
        case .warning:
            return ZDRColor.warningTint
        case .danger:
            return ZDRColor.dangerTint
        }
    }

    private var iconColor: Color {
        switch tone {
        case .neutral: return ZDRColor.inkPrimary
        case .positive: return ZDRColor.positive
        case .warning: return ZDRColor.warning
        case .danger: return ZDRColor.dangerText
        }
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            shape.fill(badgeFill)
            Image(systemName: systemImage)
                .font(.footnote.weight(.medium))
                .foregroundStyle(iconColor)
        }
        .frame(width: size, height: size)
        .zdrHairlineBorder(
            in: shape,
            color: tone == .neutral ? ZDRColor.hairline : tone.border,
            strongColor: tone == .neutral ? ZDRColor.hairlineStrong : tone.foreground
        )
        .accessibilityHidden(true)
    }
}

/// Compact inline metadata pill (e.g. `1M`, `Reasoning`, `Private`) with tabular digits.
public struct ZDRMicroBadge: View {
    public let label: String
    public let systemImage: String?
    public let tone: ZDRStatusTone

    @ScaledMetric(relativeTo: .caption2) private var horizontalPadding: CGFloat = 6
    @ScaledMetric(relativeTo: .caption2) private var verticalPadding: CGFloat = 2
    @ScaledMetric(relativeTo: .caption2) private var iconSpacing: CGFloat = 3

    public init(_ label: String, systemImage: String? = nil, tone: ZDRStatusTone = .neutral) {
        self.label = label
        self.systemImage = systemImage
        self.tone = tone
    }

    public var body: some View {
        HStack(spacing: iconSpacing) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(ZDRTypography.micro.weight(.semibold))
                    .imageScale(.small)
                    .accessibilityHidden(true)
            }
            Text(label)
                .font(ZDRTypography.micro.weight(.medium).monospacedDigit())
                .lineLimit(1)
        }
        .foregroundStyle(tone.foreground)
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, verticalPadding)
        .background(tone.background, in: Capsule())
        .zdrHairlineBorder(in: Capsule(), color: tone.border, strongColor: tone.foreground)
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// Precision hairline-grouped container surface (`ZDRColor.surface`, `18pt` continuous radius, `1px` hairline).
public struct ZDRGroupedCard<Content: View>: View {
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: ZDRRadius.bubble, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ZDRColor.surface, in: shape)
        .clipShape(shape)
        .zdrHairlineBorder(in: shape)
    }
}

/// Curated sentence-case section container pairing a quiet header, hairline card, and optional footer.
public struct ZDRGroupedSection<Content: View>: View {
    private let title: String?
    private let footer: String?
    private let content: Content

    public init(
        _ title: String? = nil,
        footer: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
            if let title, !title.isEmpty {
                Text(title)
                    .font(ZDRTypography.metadata.weight(.medium))
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .padding(.leading, ZDRSpacing.xxs)
                    .accessibilityAddTraits(.isHeader)
            }

            ZDRGroupedCard {
                content
            }

            if let footer, !footer.isEmpty {
                Text(footer)
                    .font(ZDRTypography.micro)
                    .foregroundStyle(ZDRColor.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, ZDRSpacing.xxs)
            }
        }
    }
}

// MARK: - 120 Hz Monochrome Voice Dictation Waveform Pill

/// Pure harmonic waveform math for `ZDRVoiceWaveformView`.
public enum ZDRVoiceWaveformMath: Sendable {
    public static func normalizedLevel(_ raw: Double) -> Double {
        guard raw.isFinite else { return 0 }
        let clamped = min(1.0, max(0.0, raw))
        return pow(clamped, 0.72)
    }

    public static func formattedElapsedTime(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        let minutes = clamped / 60
        let remainingSeconds = clamped % 60
        return String(format: "%d:%02d", minutes, remainingSeconds)
    }

    public static func statusText(
        isListening: Bool,
        isPaused: Bool,
        elapsedSeconds: Int
    ) -> String {
        if elapsedSeconds > 0 {
            return formattedElapsedTime(elapsedSeconds)
        }
        return (isListening && !isPaused) ? "Listening" : "Paused"
    }

    public static func accessibilityStatusLabel(
        isListening: Bool,
        isPaused: Bool,
        elapsedSeconds: Int
    ) -> String {
        let isActive = isListening && !isPaused
        let base = isActive ? "On-device voice dictation active" : "Voice dictation paused"
        if elapsedSeconds > 0 {
            return "\(base), \(formattedElapsedTime(elapsedSeconds))"
        }
        return base
    }

    public static func barHeights(
        count: Int,
        audioLevel: Double,
        time: TimeInterval,
        isListening: Bool,
        reduceMotion: Bool,
        minHeight: CGFloat = 3.0,
        maxHeight: CGFloat = 22.0
    ) -> [CGFloat] {
        let safeCount = max(1, count)
        let safeMin = max(1.0, minHeight)
        let safeMax = max(safeMin, maxHeight)
        let level = normalizedLevel(audioLevel)

        return (0..<safeCount).map { index in
            let position = safeCount > 1
                ? (Double(index) / Double(safeCount - 1))
                : 0.5
            // Bell-shaped symmetric envelope tapering smoothly at outer edges
            let envelope = sin(position * .pi)
            let centeredEnvelope = 0.28 + 0.72 * pow(max(0, envelope), 0.85)

            if !isListening {
                return safeMin + CGFloat(centeredEnvelope * 0.12) * (safeMax - safeMin)
            }

            if reduceMotion {
                let amplitude = (0.18 + 0.82 * level) * centeredEnvelope
                return safeMin + CGFloat(amplitude) * (safeMax - safeMin)
            }

            let waveA = sin(time * 7.4 + Double(index) * 0.62)
            let waveB = cos(time * 4.8 - Double(index) * 0.41)
            let harmonic = (waveA * 0.62 + waveB * 0.38 + 1.0) * 0.5
            let dynamicFloor = 0.14 + 0.24 * harmonic
            let vocalLift = level * (0.52 + 0.48 * harmonic)
            let amplitude = min(1.0, (dynamicFloor + vocalLift) * centeredEnvelope)
            return safeMin + CGFloat(amplitude) * (safeMax - safeMin)
        }
    }
}

/// Crisp 120 Hz monochrome voice-dictation bar rendered via native `Canvas` with
/// optional elapsed timer, native multilingual `Menu` picker, pause/resume, discard,
/// and direct-send controls. Automatically pauses 120 Hz rendering when paused,
/// inactive, under `accessibilityReduceMotion`, or backgrounded.
public struct ZDRVoiceWaveformView: View {
    public let audioLevel: Double
    public let isListening: Bool
    public let barCount: Int
    public let isPaused: Bool
    public let elapsedSeconds: Int
    public let languageBadge: String?
    public let languageOptions: [(id: String, title: String, isSelected: Bool)]
    public let onSelectLanguage: ((String) -> Void)?
    public let canSend: Bool
    public let onTogglePause: (() -> Void)?
    public let onDiscard: (() -> Void)?
    public let onSend: (() -> Void)?
    public let onStop: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @State private var isDotBright = false
    @State private var actionTick = 0

    public init(
        audioLevel: Double,
        isListening: Bool,
        barCount: Int = 18,
        isPaused: Bool = false,
        elapsedSeconds: Int = 0,
        languageBadge: String? = nil,
        languageOptions: [(id: String, title: String, isSelected: Bool)] = [],
        onSelectLanguage: ((String) -> Void)? = nil,
        canSend: Bool = false,
        onTogglePause: (() -> Void)? = nil,
        onDiscard: (() -> Void)? = nil,
        onSend: (() -> Void)? = nil,
        onStop: @escaping () -> Void
    ) {
        self.audioLevel = audioLevel
        self.isListening = isListening
        self.barCount = max(5, barCount)
        self.isPaused = isPaused
        self.elapsedSeconds = max(0, elapsedSeconds)
        self.languageBadge = languageBadge
        self.languageOptions = languageOptions
        self.onSelectLanguage = onSelectLanguage
        self.canSend = canSend
        self.onTogglePause = onTogglePause
        self.onDiscard = onDiscard
        self.onSend = onSend
        self.onStop = onStop
    }

    private var isActivelyRecording: Bool {
        isListening && !isPaused
    }

    private var visibleLanguageBadge: String? {
        guard !languageOptions.isEmpty,
              let trimmed = languageBadge?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private var effectiveReduceMotion: Bool {
        ZDRMotion.effectiveReduceMotion(reduceMotion)
    }

    public var body: some View {
        let shouldAnimate = isActivelyRecording && !effectiveReduceMotion && scenePhase == .active

        Group {
            if dynamicTypeSize.isAccessibilitySize {
                let shape = RoundedRectangle(cornerRadius: ZDRRadius.card, style: .continuous)
                VStack(alignment: .leading, spacing: ZDRSpacing.xxs) {
                    HStack(spacing: ZDRSpacing.xs) {
                        statusIndicator
                        waveformCanvas(shouldAnimate: shouldAnimate)
                        languageMenuPill
                    }
                    .padding(.top, ZDRSpacing.xs)
                    .padding(.horizontal, ZDRSpacing.sm)

                    HStack(spacing: ZDRSpacing.xxs) {
                        if let onDiscard {
                            discardButton(onDiscard)
                        }
                        Spacer(minLength: 0)
                        if let onTogglePause {
                            pauseResumeButton(onTogglePause)
                        }
                        stopButton
                        if let onSend, canSend {
                            sendButton(onSend)
                        }
                    }
                    .padding(.horizontal, ZDRSpacing.xs)
                    .padding(.bottom, ZDRSpacing.xxs)
                }
                .background(ZDRColor.surfaceElevated, in: shape)
                .zdrHairlineBorder(in: shape)
            } else {
                HStack(spacing: ZDRSpacing.xs) {
                    statusIndicator
                    waveformCanvas(shouldAnimate: shouldAnimate)
                    languageMenuPill
                    HStack(spacing: 0) {
                        if let onDiscard {
                            discardButton(onDiscard)
                        }
                        if let onTogglePause {
                            pauseResumeButton(onTogglePause)
                        }
                        stopButton
                        if let onSend, canSend {
                            sendButton(onSend)
                        }
                    }
                }
                .padding(.leading, ZDRSpacing.sm)
                .padding(.trailing, ZDRSpacing.xxs)
                .frame(minHeight: ZDRSpacing.minTouchTarget)
                .background(ZDRColor.surfaceElevated, in: Capsule())
                .zdrHairlineBorder(in: Capsule())
            }
        }
        .onAppear {
            syncDotPulse(shouldAnimate: shouldAnimate)
        }
        .onChange(of: shouldAnimate) { _, active in
            syncDotPulse(shouldAnimate: active)
        }
        .onDisappear {
            syncDotPulse(shouldAnimate: false)
        }
        .zdrSensoryFeedback(.selection, trigger: actionTick, enabled: hapticsEnabled)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            Text(
                ZDRVoiceWaveformMath.accessibilityStatusLabel(
                    isListening: isListening,
                    isPaused: isPaused,
                    elapsedSeconds: elapsedSeconds
                )
            )
        )
    }

    private var statusIndicator: some View {
        HStack(spacing: ZDRSpacing.xs) {
            Circle()
                .fill(isActivelyRecording ? ZDRColor.danger : ZDRColor.warning)
                .frame(width: 7, height: 7)
                .opacity(effectiveReduceMotion ? 0.9 : (isActivelyRecording ? (isDotBright ? 1.0 : 0.35) : 0.85))
                .accessibilityHidden(true)

            Text(
                ZDRVoiceWaveformMath.statusText(
                    isListening: isListening,
                    isPaused: isPaused,
                    elapsedSeconds: elapsedSeconds
                )
            )
            .font(ZDRTypography.metadata.weight(.medium).monospacedDigit())
            .foregroundStyle(ZDRColor.inkPrimary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .contentTransition(.numericText())
        }
    }

    private func waveformCanvas(shouldAnimate: Bool) -> some View {
        TimelineView(
            .animation(
                minimumInterval: StreamingRevealTimeline.proMotionFrameInterval,
                paused: !shouldAnimate
            )
        ) { context in
            let time = shouldAnimate ? context.date.timeIntervalSinceReferenceDate : 0.0
            Canvas { graphics, size in
                drawWaveform(in: &graphics, size: size, time: time)
            }
            .frame(minWidth: 24, maxWidth: .infinity, minHeight: 24, maxHeight: 24)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    internal func languageMenuContent() -> some View {
        ForEach(languageOptions, id: \.id) { option in
            Button {
                performSelectLanguage(option.id)
            } label: {
                if option.isSelected {
                    Label(option.title, systemImage: "checkmark")
                } else {
                    Text(option.title)
                }
            }
        }
    }

    @ViewBuilder
    private var languageMenuPill: some View {
        if let badge = visibleLanguageBadge {
            Menu {
                languageMenuContent()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "globe")
                        .font(.caption2.weight(.medium))
                        .accessibilityHidden(true)
                    Text(badge)
                        .font(ZDRTypography.micro.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(ZDRColor.inkPrimary)
                .padding(.horizontal, ZDRSpacing.xs)
                .padding(.vertical, 5)
                .background(ZDRColor.surface, in: Capsule())
                .zdrHairlineBorder(in: Capsule(), color: ZDRColor.hairlineStrong, strongColor: ZDRColor.hairlineStrong)
                .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("voice.languageMenu")
            .accessibilityLabel(Text("Dictation language, \(badge)"))
            .accessibilityHint(Text("Double tap to switch dictation language."))
        }
    }

    private func discardButton(_ action: @escaping () -> Void) -> some View {
        Button(action: { triggerAction(action) }) {
            Image(systemName: "xmark")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(ZDRColor.inkSecondary)
                .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("voice.discardButton")
        .accessibilityLabel(Text("Discard dictation"))
    }

    private func pauseResumeButton(_ action: @escaping () -> Void) -> some View {
        Button(action: { triggerAction(action) }) {
            Image(systemName: isPaused ? "mic.fill" : "pause.fill")
                .font(.footnote.weight(.semibold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(isPaused ? ZDRColor.inkPrimary : ZDRColor.inkSecondary)
                .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("voice.pauseResumeButton")
        .accessibilityLabel(Text(isPaused ? "Resume dictation" : "Pause dictation"))
    }

    private var stopButton: some View {
        let usesCheckmark = onSend != nil
        let isSecondaryCheck = usesCheckmark && canSend
        return Button(action: performStop) {
            ZStack {
                if isSecondaryCheck {
                    Circle()
                        .fill(ZDRColor.surface)
                        .frame(width: 32, height: 32)
                        .zdrHairlineBorder(in: Circle(), color: ZDRColor.hairlineStrong, strongColor: ZDRColor.hairlineStrong)
                } else {
                    Circle()
                        .fill(ZDRColor.primaryActionFill)
                        .frame(width: 32, height: 32)
                }

                if usesCheckmark {
                    Image(systemName: "checkmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(isSecondaryCheck ? ZDRColor.inkPrimary : ZDRColor.primaryActionInk)
                } else {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(ZDRColor.primaryActionInk)
                }
            }
            .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("voice.stopButton")
        .accessibilityLabel(Text("Stop voice dictation"))
    }

    private func sendButton(_ action: @escaping () -> Void) -> some View {
        Button { triggerAction(action) } label: {
            ZStack {
                Circle()
                    .fill(ZDRColor.primaryActionFill)
                    .frame(width: 32, height: 32)
                Image(systemName: "arrow.up")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(ZDRColor.primaryActionInk)
            }
            .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("voice.sendButton")
        .accessibilityLabel(Text("Send dictated message"))
    }

    internal func triggerAction(_ action: () -> Void) {
        actionTick += 1
        action()
    }

    internal func performStop() {
        triggerAction(onStop)
    }

    internal func performSelectLanguage(_ id: String) {
        triggerAction { onSelectLanguage?(id) }
    }

    private func syncDotPulse(shouldAnimate: Bool) {
        if shouldAnimate {
            withAnimation(ZDRMotion.breathe) {
                isDotBright = true
            }
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                isDotBright = false
            }
        }
    }

    private func drawWaveform(in context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        guard size.width > 0 else { return }
        let barWidth: CGFloat = 2.5
        let minSpacing: CGFloat = 2.0
        let maxFittingBars = max(1, Int((size.width + minSpacing) / (barWidth + minSpacing)))
        let effectiveCount = min(barCount, maxFittingBars)
        let heights = ZDRVoiceWaveformMath.barHeights(
            count: effectiveCount,
            audioLevel: audioLevel,
            time: time,
            isListening: isActivelyRecording,
            reduceMotion: effectiveReduceMotion,
            minHeight: 3.0,
            maxHeight: max(6.0, size.height - 2.0)
        )
        let count = heights.count
        guard count > 0 else { return }

        let totalBarsWidth = CGFloat(count) * barWidth
        let spacing = count > 1 ? max(minSpacing, (size.width - totalBarsWidth) / CGFloat(count - 1)) : 0
        let occupiedWidth = totalBarsWidth + spacing * CGFloat(max(0, count - 1))
        let startX = max(0, (size.width - occupiedWidth) * 0.5)
        let midY = size.height * 0.5

        for (index, height) in heights.enumerated() {
            let x = startX + CGFloat(index) * (barWidth + spacing)
            let rect = CGRect(x: x, y: midY - height * 0.5, width: barWidth, height: height)
            let normalizedRatio = Double(height / max(size.height, 1.0))
            let opacity = isActivelyRecording ? (0.36 + 0.64 * normalizedRatio) : 0.30
            context.fill(
                Path(roundedRect: rect, cornerRadius: barWidth * 0.5),
                with: .color(ZDRColor.inkPrimary.opacity(opacity))
            )
        }
    }
}

// MARK: - Tactile Micro-Scale Press Button Style

/// Quiet, critically damped press-scale feedback for editorial cards and controls.
/// Automatically disables scale motion under `accessibilityReduceMotion` while keeping
/// subtle opacity acknowledgment.
public struct ZDRPressScaleButtonStyle: ButtonStyle {
    public let pressedScale: CGFloat
    public let pressedOpacity: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(pressedScale: CGFloat = 0.97, pressedOpacity: Double = 0.92) {
        self.pressedScale = max(0.80, min(1.0, pressedScale))
        self.pressedOpacity = max(0.50, min(1.0, pressedOpacity))
    }

    public nonisolated static func effectiveScale(
        isPressed: Bool,
        pressedScale: CGFloat = 0.97,
        reduceMotion: Bool
    ) -> CGFloat {
        guard isPressed, !reduceMotion else { return 1.0 }
        return max(0.80, min(1.0, pressedScale))
    }

    public nonisolated static func effectiveOpacity(
        isPressed: Bool,
        pressedOpacity: Double = 0.92,
        reduceMotion: Bool
    ) -> Double {
        guard isPressed else { return 1.0 }
        let safe = max(0.50, min(1.0, pressedOpacity))
        return reduceMotion ? max(0.85, safe) : safe
    }

    public func makeBody(configuration: Configuration) -> some View {
        let scale = Self.effectiveScale(
            isPressed: configuration.isPressed,
            pressedScale: pressedScale,
            reduceMotion: reduceMotion
        )
        let opacity = Self.effectiveOpacity(
            isPressed: configuration.isPressed,
            pressedOpacity: pressedOpacity,
            reduceMotion: reduceMotion
        )

        configuration.label
            .scaleEffect(scale)
            .opacity(opacity)
            .animation(ZDRMotion.snappy(reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

