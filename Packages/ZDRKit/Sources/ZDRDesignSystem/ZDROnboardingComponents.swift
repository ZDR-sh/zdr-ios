import SwiftUI

// MARK: - Onboarding Architectural Constellation Math

/// Deterministic dot specification for `ZDROnboardingHeroView`.
public struct ZDROnboardingConstellationDot: Equatable, Sendable {
    public let x: CGFloat
    public let y: CGFloat
    public let radius: CGFloat
    public let opacity: Double
    public let positiveMix: Double

    public init(
        x: CGFloat,
        y: CGFloat,
        radius: CGFloat,
        opacity: Double,
        positiveMix: Double = 0.0
    ) {
        self.x = x
        self.y = y
        self.radius = radius
        self.opacity = opacity
        self.positiveMix = min(1.0, max(0.0, positiveMix))
    }

    public var boundingRect: CGRect {
        CGRect(x: x - radius, y: y - radius, width: radius * 2.0, height: radius * 2.0)
    }
}

/// Pure, deterministic dot-matrix constellation geometry and harmonic wave math
/// for `ZDROnboardingHeroView` across all three setup stages.
public enum ZDROnboardingConstellationMath: Sendable {
    public static let defaultColumns: Int = 11
    public static let defaultRows: Int = 7
    public static let maxStep: Int = 2

    /// Clamps an arbitrary step index into `0...2`.
    public static func clampedStep(_ step: Int) -> Int {
        min(maxStep, max(0, step))
    }

    /// Clamps a continuous interpolated step progress into `0.0...2.0`.
    public static func clampedStepProgress(_ progress: Double) -> Double {
        guard progress.isFinite else { return 0.0 }
        return min(Double(maxStep), max(0.0, progress))
    }

    /// Smoothly clears dots directly behind the centered `ZDR.sh` wordmark so the
    /// typography always sits in quiet, legible negative space.
    public static func opticalClearingFactor(nx: Double, ny: Double) -> Double {
        let clearDistance = hypot(nx / 0.44, ny / 0.42)
        if clearDistance <= 0.65 {
            return 0.0
        }
        if clearDistance >= 1.15 {
            return 1.0
        }
        let t = (clearDistance - 0.65) / 0.50
        return t * t * (3.0 - 2.0 * t)
    }

    /// Computes architectural constellation dots for a discrete onboarding step (`0`, `1`, or `2`).
    public static func computeDots(
        size: CGSize,
        time: TimeInterval,
        step: Int,
        isDark: Bool,
        isHighContrast: Bool = false,
        reduceMotion: Bool = false,
        columns: Int = defaultColumns,
        rows: Int = defaultRows
    ) -> [ZDROnboardingConstellationDot] {
        computeDots(
            size: size,
            time: time,
            stepProgress: Double(clampedStep(step)),
            isDark: isDark,
            isHighContrast: isHighContrast,
            reduceMotion: reduceMotion,
            columns: columns,
            rows: rows
        )
    }

    /// Computes architectural constellation dots for a continuous `stepProgress` in `0.0...2.0`:
    /// - `0.0`: wide welcoming horizon wave
    /// - `1.0`: focused converging rings for account setup
    /// - `2.0`: calm settled emerald-tinted completion pulse
    public static func computeDots(
        size: CGSize,
        time: TimeInterval,
        stepProgress: Double,
        isDark: Bool,
        isHighContrast: Bool = false,
        reduceMotion: Bool = false,
        columns: Int = defaultColumns,
        rows: Int = defaultRows
    ) -> [ZDROnboardingConstellationDot] {
        guard size.width > 1.0, size.height > 1.0 else { return [] }

        let safeCols = max(3, columns)
        let safeRows = max(3, rows)
        let clamped = clampedStepProgress(stepProgress)
        let safeTime = time.isFinite ? time : 0.0

        // Continuous partition-of-unity step weights (w0 + w1 + w2 == 1.0)
        let w0 = max(0.0, 1.0 - clamped)
        let w1 = max(0.0, 1.0 - abs(clamped - 1.0))
        let w2 = max(0.0, clamped - 1.0)

        let horizontalInset = min(18.0, size.width * 0.06)
        let verticalInset = min(14.0, size.height * 0.10)
        let halfWidth = max(1.0, (size.width - horizontalInset * 2.0) * 0.5)
        let halfHeight = max(1.0, (size.height - verticalInset * 2.0) * 0.5)
        let centerX = size.width * 0.5
        let centerY = size.height * 0.5

        // Step 0: expansive horizon; Step 1: focused inward rings; Step 2: poised settled cadence
        let radialScaleX = w0 * 1.00 + w1 * 0.84 + w2 * 0.90
        let radialScaleY = w0 * 1.00 + w1 * 0.86 + w2 * 0.90

        let baseOpacity = (isDark ? 0.10 : 0.12) + (isHighContrast ? 0.08 : 0.0)
        let peakOpacity = (isDark ? 0.42 : 0.36) + (isHighContrast ? 0.10 : 0.0)

        var dots: [ZDROnboardingConstellationDot] = []
        dots.reserveCapacity(safeCols * safeRows)

        for row in 0..<safeRows {
            let ny = (Double(row) / Double(safeRows - 1)) * 2.0 - 1.0
            for col in 0..<safeCols {
                let nx = (Double(col) / Double(safeCols - 1)) * 2.0 - 1.0
                let ellipDist = hypot(nx, ny)
                guard ellipDist <= 1.05 else { continue }

                let clearing = opticalClearingFactor(nx: nx, ny: ny)
                guard clearing >= 0.08 else { continue }

                let outerFade = max(0.18, 1.0 - pow(min(1.0, ellipDist / 1.08), 2.2) * 0.78)

                // Step 0: wide welcoming horizon wave
                let wave0 = (sin(nx * 2.9 - safeTime * 1.15) * 0.65
                    + cos(ny * 2.2 + safeTime * 0.72) * 0.35 + 1.0) * 0.5
                // Step 1: focused converging concentric rings
                let wave1 = (sin(ellipDist * 5.2 + safeTime * 1.65) * 0.78
                    + cos((nx + ny) * 1.8 - safeTime * 0.90) * 0.22 + 1.0) * 0.5
                // Step 2: serene, slower settled completion pulse
                let wave2 = (cos(ellipDist * 3.1 - safeTime * 0.90) + 1.0) * 0.36 + 0.24

                let energy = w0 * wave0 + w1 * wave1 + w2 * wave2

                let driftX: Double
                let driftY: Double
                if reduceMotion {
                    driftX = 0.0
                    driftY = 0.0
                } else {
                    let horizonX = cos(safeTime * 0.90 + ny * 2.4) * 1.60
                    let horizonY = sin(safeTime * 0.75 + nx * 2.2) * 1.10

                    let radialBreath = sin(safeTime * 1.40 - ellipDist * 2.6) * 2.0
                    let convergeX = -nx * radialBreath
                    let convergeY = -ny * radialBreath

                    let settleBreath = sin(safeTime * 0.85) * 0.90
                    let settledX = nx * settleBreath
                    let settledY = ny * settleBreath

                    let envelope = clearing * outerFade
                    driftX = (w0 * horizonX + w1 * convergeX + w2 * settledX) * envelope
                    driftY = (w0 * horizonY + w1 * convergeY + w2 * settledY) * envelope
                }

                let px = centerX + CGFloat(nx * radialScaleX) * halfWidth + CGFloat(driftX)
                let py = centerY + CGFloat(ny * radialScaleY) * halfHeight + CGFloat(driftY)

                let radius = CGFloat(1.05 + energy * 1.65)
                    * CGFloat(0.72 + 0.28 * outerFade)
                    * CGFloat(0.75 + 0.25 * clearing)
                let opacity = min(0.75, (baseOpacity + energy * peakOpacity) * outerFade * clearing)

                let ringAffinity = max(0.0, 1.0 - abs(ellipDist - 0.58) / 0.46)
                let positiveMix = min(0.88, w2 * (0.28 + 0.60 * ringAffinity))

                dots.append(
                    ZDROnboardingConstellationDot(
                        x: px,
                        y: py,
                        radius: radius,
                        opacity: opacity,
                        positiveMix: positiveMix
                    )
                )
            }
        }
        return dots
    }
}

// MARK: - 120 Hz Onboarding Hero Constellation View

private struct ZDROnboardingConstellationCanvas: View, Animatable {
    var stepProgress: Double
    let time: TimeInterval
    let isDark: Bool
    let isHighContrast: Bool
    let reduceMotion: Bool

    nonisolated var animatableData: Double {
        get { stepProgress }
        set { stepProgress = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let dots = ZDROnboardingConstellationMath.computeDots(
                size: size,
                time: time,
                stepProgress: stepProgress,
                isDark: isDark,
                isHighContrast: isHighContrast,
                reduceMotion: reduceMotion
            )
            let monochrome = ZDRColor.inkPrimary
            let emerald = ZDRColor.positive

            for dot in dots {
                let path = Path(ellipseIn: dot.boundingRect)
                let monoOpacity = dot.opacity * (1.0 - dot.positiveMix)
                if monoOpacity > 0.004 {
                    context.fill(path, with: .color(monochrome.opacity(monoOpacity)))
                }
                let positiveOpacity = dot.opacity * dot.positiveMix
                if positiveOpacity > 0.004 {
                    context.fill(path, with: .color(emerald.opacity(positiveOpacity)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Serene 120 Hz architectural monochrome dot-matrix constellation framing
/// the centered `ZDR.sh` wordmark across onboarding steps (`0`, `1`, `2`).
/// Pauses its timeline and display driver completely when inactive or under Reduce Motion.
public struct ZDROnboardingHeroView: View {
    public let step: Int
    public let isActive: Bool
    public let compact: Bool
    public let wordmarkSize: ZDRWordmarkSize

    private let reduceMotionOverride: Bool?

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var displayDriver = ZDRProMotionDisplayDriver()

    public init(
        step: Int,
        isActive: Bool = true,
        compact: Bool = false,
        wordmarkSize: ZDRWordmarkSize = .large
    ) {
        self.init(
            step: step,
            isActive: isActive,
            compact: compact,
            wordmarkSize: wordmarkSize,
            reduceMotionOverride: nil
        )
    }

    internal init(
        step: Int,
        isActive: Bool = true,
        compact: Bool = false,
        wordmarkSize: ZDRWordmarkSize = .large,
        reduceMotionOverride: Bool?
    ) {
        self.step = ZDROnboardingConstellationMath.clampedStep(step)
        self.isActive = isActive
        self.compact = compact
        self.wordmarkSize = wordmarkSize
        self.reduceMotionOverride = reduceMotionOverride
    }

    private var effectiveReduceMotion: Bool {
        reduceMotionOverride ?? systemReduceMotion
    }

    public var body: some View {
        let shouldAnimate = isActive && !effectiveReduceMotion
        let heroHeight: CGFloat = compact ? 116 : 164

        ZStack {
            TimelineView(
                .animation(
                    minimumInterval: StreamingRevealTimeline.proMotionFrameInterval,
                    paused: !shouldAnimate
                )
            ) { context in
                let time = shouldAnimate ? context.date.timeIntervalSinceReferenceDate : 0.0
                ZDROnboardingConstellationCanvas(
                    stepProgress: Double(step),
                    time: time,
                    isDark: colorScheme == .dark,
                    isHighContrast: contrast == .increased,
                    reduceMotion: effectiveReduceMotion
                )
                .animation(ZDRMotion.morph(reduceMotion: effectiveReduceMotion), value: step)
            }

            ZDRWordmark(size: wordmarkSize)
                .padding(.horizontal, ZDRSpacing.md)
                .padding(.vertical, ZDRSpacing.xs)
        }
        .frame(
            maxWidth: .infinity,
            minHeight: heroHeight,
            maxHeight: dynamicTypeSize.isAccessibilitySize ? nil : heroHeight
        )
        .onAppear {
            displayDriver.setActive(shouldAnimate)
        }
        .onChange(of: shouldAnimate) { _, active in
            displayDriver.setActive(active)
        }
        .onDisappear {
            displayDriver.stop()
        }
    }
}

// MARK: - Onboarding Horizontal Capsule Step Indicator

/// Quiet horizontal capsule progress indicator where the active step elongates
/// smoothly (`22pt` pill vs `6pt` dot) using critically damped motion.
public struct ZDROnboardingStepIndicator: View {
    public nonisolated static let activeWidth: CGFloat = 22
    public nonisolated static let inactiveWidth: CGFloat = 6
    public nonisolated static let dotHeight: CGFloat = 6

    public let currentStep: Int
    public let totalSteps: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    public init(currentStep: Int, totalSteps: Int = 3) {
        let safeTotal = max(1, totalSteps)
        self.totalSteps = safeTotal
        self.currentStep = min(max(0, currentStep), safeTotal - 1)
    }

    public nonisolated static func pillWidth(for index: Int, currentStep: Int) -> CGFloat {
        index == currentStep ? activeWidth : inactiveWidth
    }

    public nonisolated static func accessibilityDescription(currentStep: Int, totalSteps: Int) -> String {
        let safeTotal = max(1, totalSteps)
        let safeCurrent = min(max(0, currentStep), safeTotal - 1)
        return "Step \(safeCurrent + 1) of \(safeTotal)"
    }

    public var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<totalSteps, id: \.self) { index in
                Capsule(style: .continuous)
                    .fill(dotFill(for: index))
                    .frame(
                        width: Self.pillWidth(for: index, currentStep: currentStep),
                        height: Self.dotHeight
                    )
            }
        }
        .animation(ZDRMotion.snappy(reduceMotion: reduceMotion), value: currentStep)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            Text(Self.accessibilityDescription(currentStep: currentStep, totalSteps: totalSteps))
        )
    }

    private func dotFill(for index: Int) -> Color {
        if index == currentStep {
            return ZDRColor.inkPrimary
        }
        if index < currentStep {
            return contrast == .increased ? ZDRColor.inkSecondary : ZDRColor.inkTertiary
        }
        return contrast == .increased ? ZDRColor.hairlineStrong : ZDRColor.hairlineStrong.opacity(0.55)
    }
}

// MARK: - Composer Slash Commands

/// Descriptor for a single composer slash command.
public struct ZDRSlashCommandItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let command: String
    public let title: String
    public let subtitle: String
    public let systemImage: String

    public init(
        id: String,
        command: String,
        title: String,
        subtitle: String = "",
        systemImage: String
    ) {
        self.id = id
        self.command = command
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
    }
}

/// Pure, deterministic matcher filtering composer slash commands exclusively while
/// `draft` begins with `"/"` and contains no whitespace yet.
public enum ZDRSlashCommandMatcher: Sendable {
    public static func normalizedCommand(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "/" }
        return trimmed.hasPrefix("/") ? trimmed : "/\(trimmed)"
    }

    public static func filter(
        draft: String,
        commands: [ZDRSlashCommandItem]
    ) -> [ZDRSlashCommandItem] {
        guard draft.hasPrefix("/") else { return [] }
        guard !draft.contains(where: { $0.isWhitespace || $0.isNewline }) else { return [] }

        let query = draft.lowercased()
        if query == "/" {
            return commands
        }

        let token = String(query.dropFirst())
        var prefixMatches: [ZDRSlashCommandItem] = []
        var substringMatches: [ZDRSlashCommandItem] = []

        for item in commands {
            let candidate = normalizedCommand(item.command).lowercased()
            if candidate.hasPrefix(query) {
                prefixMatches.append(item)
            } else if candidate.dropFirst().contains(token) {
                substringMatches.append(item)
            }
        }
        return prefixMatches + substringMatches
    }
}

/// Compact opaque elevated command list appearing directly above the composer
/// capsule while typing a slash command. Shows up to 4 rows with 44pt touch targets
/// and crisp hairline dividers.
public struct ZDRSlashCommandBar: View {
    public nonisolated static let defaultMaxVisibleRows: Int = 4

    public let commands: [ZDRSlashCommandItem]
    public let maxVisibleRows: Int
    public let onSelect: (ZDRSlashCommandItem) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @State private var selectionTick = 0

    public init(
        commands: [ZDRSlashCommandItem],
        maxVisibleRows: Int = defaultMaxVisibleRows,
        onSelect: @escaping (ZDRSlashCommandItem) -> Void
    ) {
        self.commands = commands
        self.maxVisibleRows = max(1, maxVisibleRows)
        self.onSelect = onSelect
    }

    public nonisolated static func rowAccessibilityLabel(for item: ZDRSlashCommandItem) -> String {
        let cmd = ZDRSlashCommandMatcher.normalizedCommand(item.command)
        let trimmedSubtitle = item.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedSubtitle.isEmpty {
            return "\(cmd), \(item.title)"
        }
        return "\(cmd), \(item.title), \(trimmedSubtitle)"
    }

    public var body: some View {
        let visibleCommands = Array(commands.prefix(maxVisibleRows))
        let shape = RoundedRectangle(cornerRadius: ZDRRadius.card, style: .continuous)

        if !visibleCommands.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(visibleCommands.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        ZDRHairlineDivider(leadingInset: 44)
                    }
                    commandRow(for: item)
                }
            }
            .background(ZDRColor.surfaceElevated, in: shape)
            .clipShape(shape)
            .zdrHairlineBorder(in: shape)
            .sensoryFeedback(trigger: selectionTick) {
                hapticsEnabled ? .selection : nil
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("composer.slashCommandBar")
        }
    }

    private func commandRow(for item: ZDRSlashCommandItem) -> some View {
        let displayCommand = ZDRSlashCommandMatcher.normalizedCommand(item.command)
        let trimmedSubtitle = item.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)

        return Button {
            selectionTick += 1
            onSelect(item)
        } label: {
            HStack(spacing: ZDRSpacing.sm) {
                Image(systemName: item.systemImage)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .frame(width: 20, alignment: .center)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    if dynamicTypeSize.isAccessibilitySize {
                        Text(displayCommand)
                            .font(ZDRTypography.inlineCode.weight(.medium))
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .lineLimit(1)
                        Text(item.title)
                            .font(ZDRTypography.control)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .lineLimit(2)
                    } else {
                        HStack(spacing: ZDRSpacing.xs) {
                            Text(displayCommand)
                                .font(ZDRTypography.inlineCode.weight(.medium))
                                .foregroundStyle(ZDRColor.inkPrimary)
                                .lineLimit(1)
                            Text(item.title)
                                .font(ZDRTypography.control)
                                .foregroundStyle(ZDRColor.inkSecondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 0)
                        }
                    }

                    if !trimmedSubtitle.isEmpty {
                        Text(trimmedSubtitle)
                            .font(ZDRTypography.metadata)
                            .foregroundStyle(ZDRColor.inkTertiary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                            .truncationMode(.tail)
                    }
                }
            }
            .padding(.horizontal, ZDRSpacing.sm)
            .padding(.vertical, ZDRSpacing.xs)
            .frame(maxWidth: .infinity, minHeight: ZDRSpacing.minTouchTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(ZDRPressScaleButtonStyle(pressedScale: 0.99, pressedOpacity: 0.86))
        .accessibilityIdentifier("slashCommand.\(item.id)")
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(Self.rowAccessibilityLabel(for: item)))
        .accessibilityHint(Text("Double tap to select command."))
    }
}
