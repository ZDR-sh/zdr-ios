import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Transferable PNG Wrapper for Native ShareLink

public struct ZDRTransferableImage: Transferable, Sendable {
    public let pngData: Data
    public let caption: String

    public init(pngData: Data, caption: String) {
        self.pngData = pngData
        self.caption = caption
    }

    public static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { item in
            item.pngData
        }
    }
}

// MARK: - Pure Monochrome Liquid-Lattice Geometry Math

/// Deterministic dot specification for `ZDRImageGeneratingCanvas`.
public struct ZDRImageLatticeDot: Equatable, Sendable {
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

/// Pure harmonic lattice evaluator for `ZDRImageGeneratingCanvas`.
public enum ZDRImageLatticeMath: Sendable {
    public static func computeDots(
        size: CGSize,
        time: TimeInterval,
        isDark: Bool,
        reduceMotion: Bool,
        columns: Int = 15,
        rows: Int = 15,
        inset: CGFloat = 18
    ) -> [ZDRImageLatticeDot] {
        let safeCols = max(2, columns)
        let safeRows = max(2, rows)
        let usableWidth = max(1, size.width - inset * 2)
        let usableHeight = max(1, size.height - inset * 2)
        let stepX = usableWidth / CGFloat(safeCols - 1)
        let stepY = usableHeight / CGFloat(safeRows - 1)

        let baseOpacity: Double = isDark ? 0.11 : 0.13
        let peakOpacity: Double = isDark ? 0.44 : 0.40

        var dots: [ZDRImageLatticeDot] = []
        dots.reserveCapacity(safeCols * safeRows)

        for row in 0..<safeRows {
            let ny = (Double(row) / Double(safeRows - 1)) * 2.0 - 1.0
            for col in 0..<safeCols {
                let nx = (Double(col) / Double(safeCols - 1)) * 2.0 - 1.0
                let radiusFromCenter = hypot(nx, ny)

                let radialWave = sin(radiusFromCenter * 4.35 - time * 1.85)
                let diagonalWave = cos((nx * 2.15 - ny * 1.95) + time * 1.25)
                let energy = (radialWave * 0.62 + diagonalWave * 0.38 + 1.0) * 0.5

                let vignette = max(0.16, 1.0 - pow(min(1.0, radiusFromCenter / 1.32), 2.1) * 0.72)
                let dotRadius = CGFloat(1.15 + energy * 2.35) * CGFloat(0.75 + 0.25 * vignette)
                let driftX = reduceMotion ? 0 : CGFloat(cos(time * 1.05 + ny * 2.8) * 1.35 * vignette)
                let driftY = reduceMotion ? 0 : CGFloat(sin(time * 1.05 + nx * 2.8) * 1.35 * vignette)

                let cx = inset + CGFloat(col) * stepX + driftX
                let cy = inset + CGFloat(row) * stepY + driftY
                let alpha = (baseOpacity + energy * peakOpacity) * vignette

                dots.append(ZDRImageLatticeDot(x: cx, y: cy, radius: dotRadius, opacity: alpha))
            }
        }
        return dots
    }
}

// MARK: - Hypnotic Monochrome Liquid-Lattice Generating Canvas

/// Exact 1:1 square image generation stage featuring a calm monochrome
/// liquid-lattice harmonic dot field and a centered frosted Liquid Glass status pill.
/// Under `accessibilityReduceMotion`, displays a tranquil static lattice and timer.
public struct ZDRImageGeneratingCanvas: View {
    public let createdAt: Date
    public let prompt: String
    public let styleLabel: String?
    public let isGenerating: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    @State private var isDotBright = false

    public init(
        createdAt: Date = Date(),
        prompt: String = "",
        styleLabel: String? = nil,
        isGenerating: Bool = true
    ) {
        self.createdAt = createdAt
        self.prompt = prompt
        self.styleLabel = styleLabel
        self.isGenerating = isGenerating
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: ZDRRadius.sheetCard, style: .continuous)
        let shouldAnimate = isGenerating && !reduceMotion

        VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
            ZStack {
                ZDRColor.codeWell

                TimelineView(.animation(minimumInterval: nil, paused: !shouldAnimate)) { timeline in
                    let time = shouldAnimate ? timeline.date.timeIntervalSince(createdAt) : 0.0
                    Canvas { context, size in
                        drawLiquidLattice(in: &context, size: size, time: time)
                    }
                    .accessibilityHidden(true)
                }

                // Centered frosted Liquid Glass status pill (Layer 2 overlay control)
                if isGenerating {
                    TimelineView(.periodic(from: createdAt, by: 1.0)) { tick in
                        let elapsed = max(0, Int(tick.date.timeIntervalSince(createdAt)))
                        statusPill(elapsed: elapsed)
                    }
                } else {
                    statusPill(elapsed: 0)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 300)
            .clipShape(shape)
            .zdrHairlineBorder(in: shape)

            if !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                HStack(spacing: 6) {
                    if let styleLabel, !styleLabel.isEmpty {
                        Text(styleLabel)
                            .font(ZDRTypography.micro.weight(.medium))
                            .foregroundStyle(ZDRColor.inkTertiary)
                        Text("·")
                            .font(ZDRTypography.micro)
                            .foregroundStyle(ZDRColor.inkTertiary)
                            .accessibilityHidden(true)
                    }
                    Text(prompt)
                        .font(ZDRTypography.metadata)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: 300, alignment: .leading)
            }
        }
        .onAppear {
            syncBreathingDot(shouldAnimate: shouldAnimate)
        }
        .onChange(of: shouldAnimate) { _, active in
            syncBreathingDot(shouldAnimate: active)
        }
        .onDisappear {
            syncBreathingDot(shouldAnimate: false)
        }
    }

    private func statusPill(elapsed: Int) -> some View {
        HStack(spacing: ZDRSpacing.xs) {
            Circle()
                .fill(ZDRColor.positive.opacity(0.9))
                .frame(width: 6, height: 6)
                .opacity((!isGenerating || reduceMotion) ? 0.85 : (isDotBright ? 1.0 : 0.32))
                .accessibilityHidden(true)

            Text(elapsed > 0 ? "Creating image · \(elapsed)s" : "Creating image")
                .font(ZDRTypography.metadata.weight(.medium).monospacedDigit())
                .foregroundStyle(ZDRColor.inkPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .zdrGlassChrome(in: Capsule(), interactive: false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(elapsed > 0 ? "Creating image, \(elapsed) seconds elapsed" : "Creating image"))
    }

    private func syncBreathingDot(shouldAnimate: Bool) {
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

    private func drawLiquidLattice(in context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let ink = ZDRColor.inkPrimary
        let dots = ZDRImageLatticeMath.computeDots(
            size: size,
            time: time,
            isDark: colorScheme == .dark,
            reduceMotion: reduceMotion
        )
        for dot in dots {
            context.fill(Path(ellipseIn: dot.boundingRect), with: .color(ink.opacity(dot.opacity)))
        }
    }
}

// MARK: - Iris Blur-to-Sharp Generated Image Card

/// Displays an in-chat generated image with an iris blur-to-sharp reveal when
/// creation completes, quiet 1-line caption, and understated Save/Share/Regenerate controls.
public struct ZDRGeneratedImageCard: View {
    public let prompt: String
    public let styleLabel: String
    public let pngData: Data?
    public let isGenerating: Bool
    public let errorMessage: String?
    public let createdAt: Date
    public let onTapImage: (() -> Void)?
    public let onSave: (() -> Void)?
    public let onRegenerate: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @State private var isRevealed: Bool
    @State private var saveFeedback: ZDRTransientFeedbackState
    @State private var revealSuccessTick = 0

    public init(
        prompt: String,
        styleLabel: String,
        pngData: Data?,
        isGenerating: Bool,
        errorMessage: String? = nil,
        createdAt: Date = Date(),
        onTapImage: (() -> Void)? = nil,
        onSave: (() -> Void)? = nil,
        onRegenerate: (() -> Void)? = nil
    ) {
        self.init(
            prompt: prompt,
            styleLabel: styleLabel,
            pngData: pngData,
            isGenerating: isGenerating,
            errorMessage: errorMessage,
            createdAt: createdAt,
            saveFeedback: ZDRTransientFeedbackState(),
            onTapImage: onTapImage,
            onSave: onSave,
            onRegenerate: onRegenerate
        )
    }

    internal init(
        prompt: String,
        styleLabel: String,
        pngData: Data?,
        isGenerating: Bool,
        errorMessage: String? = nil,
        createdAt: Date = Date(),
        saveFeedback: ZDRTransientFeedbackState,
        onTapImage: (() -> Void)? = nil,
        onSave: (() -> Void)? = nil,
        onRegenerate: (() -> Void)? = nil
    ) {
        self.prompt = prompt
        self.styleLabel = styleLabel
        self.pngData = pngData
        self.isGenerating = isGenerating
        self.errorMessage = errorMessage
        self.createdAt = createdAt
        self._saveFeedback = State(initialValue: saveFeedback)
        self.onTapImage = onTapImage
        self.onSave = onSave
        self.onRegenerate = onRegenerate

        // Existing images from saved sessions render crisp immediately;
        // newly generated images animate from iris blur to full sharpness.
        let isFreshlyFinished = pngData != nil && !isGenerating && Date().timeIntervalSince(createdAt) < 4.0
        self._isRevealed = State(initialValue: pngData != nil && !isGenerating && !isFreshlyFinished)
    }

    public var body: some View {
        Group {
            if isGenerating {
                ZDRImageGeneratingCanvas(
                    createdAt: createdAt,
                    prompt: prompt,
                    styleLabel: styleLabel
                )
                .transition(.opacity)
            } else if let pngData, let renderedImage = makePlatformImage(from: pngData) {
                completedCard(pngData: pngData, image: renderedImage)
            } else if let errorMessage, !errorMessage.isEmpty {
                ZDRSectionNotice(
                    systemImage: "photo.badge.exclamationmark",
                    message: errorMessage,
                    tone: .warning,
                    actionTitle: onRegenerate != nil ? "Try again" : nil,
                    onAction: onRegenerate
                )
                .frame(maxWidth: 320, alignment: .leading)
            }
        }
        .onAppear {
            if !isGenerating && pngData != nil && !isRevealed {
                triggerIrisReveal()
            }
        }
        .onChange(of: isGenerating) { wasGenerating, nowGenerating in
            if nowGenerating {
                isRevealed = false
            } else if wasGenerating && pngData != nil {
                triggerIrisReveal()
            }
        }
        .onChange(of: pngData != nil) { hadData, hasData in
            if !hadData && hasData && !isGenerating {
                triggerIrisReveal()
            }
        }
        .sensoryFeedback(trigger: revealSuccessTick) {
            hapticsEnabled ? .success : nil
        }
        .sensoryFeedback(trigger: saveFeedback.isActive) {
            (hapticsEnabled && saveFeedback.isActive) ? .selection : nil
        }
        .onDisappear {
            saveFeedback.cancel()
        }
    }

    private func completedCard(pngData: Data, image: Image) -> some View {
        let shape = RoundedRectangle(cornerRadius: ZDRRadius.sheetCard, style: .continuous)
        let revealBlur: CGFloat = (isRevealed || reduceMotion) ? 0 : 22
        let revealScale: CGFloat = (isRevealed || reduceMotion) ? 1.0 : 0.96
        let revealOpacity: Double = isRevealed ? 1.0 : 0.15

        return VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
            Button {
                onTapImage?()
            } label: {
                ZStack {
                    ZDRColor.codeWell
                    image
                        .resizable()
                        .scaledToFill()
                        .blur(radius: revealBlur)
                        .scaleEffect(revealScale)
                        .opacity(revealOpacity)
                }
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 300)
                .clipShape(shape)
                .zdrHairlineBorder(in: shape)
                .contentShape(shape)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Generated \(styleLabel.lowercased()) image: \(prompt)"))
            .accessibilityHint(Text("Double tap to inspect full screen and zoom."))

            VStack(alignment: .leading, spacing: 4) {
                if !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(prompt)
                        .font(ZDRTypography.metadata)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 300, alignment: .leading)
                }

                HStack(spacing: ZDRSpacing.md) {
                    if onSave != nil {
                        Button {
                            saveFeedback.trigger(duration: 1.8) { onSave?() }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: saveFeedback.isActive ? "checkmark" : "square.and.arrow.down")
                                    .font(.caption.weight(.medium))
                                    .contentTransition(.symbolEffect(.replace))
                                Text(saveFeedback.isActive ? "Saved" : "Save")
                                    .font(ZDRTypography.micro.weight(.medium))
                            }
                            .foregroundStyle(saveFeedback.isActive ? ZDRColor.positive : ZDRColor.inkSecondary)
                            .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: 28, alignment: .leading)
                            .contentShape(Rectangle().inset(by: -8))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(saveFeedback.isActive ? "Saved image" : "Save image"))
                    }

                    ShareLink(
                        item: ZDRTransferableImage(pngData: pngData, caption: prompt),
                        preview: SharePreview(prompt.isEmpty ? "Generated image" : prompt, image: image)
                    ) {
                        HStack(spacing: 4) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.caption.weight(.medium))
                            Text("Share")
                                .font(ZDRTypography.micro.weight(.medium))
                        }
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: 28, alignment: .leading)
                        .contentShape(Rectangle().inset(by: -8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Share image"))

                    if let onRegenerate {
                        Button {
                            onRegenerate()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.caption.weight(.medium))
                                Text("Regenerate")
                                    .font(ZDRTypography.micro.weight(.medium))
                            }
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: 28, alignment: .leading)
                            .contentShape(Rectangle().inset(by: -8))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Regenerate image"))
                    }

                    Spacer(minLength: 0)
                }
                .frame(maxWidth: 300, alignment: .leading)
            }
        }
    }

    private func triggerIrisReveal() {
        let animation: Animation = reduceMotion
            ? .easeOut(duration: 0.18)
            : .spring(duration: 0.55, bounce: 0.0)
        revealSuccessTick += 1
        withAnimation(animation) {
            isRevealed = true
        }
    }

    private func makePlatformImage(from data: Data) -> Image? {
        #if canImport(UIKit)
        guard let uiImage = ZDRDecodedImageCache.shared.image(for: data) else { return nil }
        return Image(uiImage: uiImage)
        #else
        return nil
        #endif
    }
}
