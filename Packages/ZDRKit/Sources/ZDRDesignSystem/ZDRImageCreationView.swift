import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Format-Aware Transferable Image Wrapper for Native ShareLink

public struct ZDRTransferableImage: Transferable, Sendable {
    public enum ImageFormat: Sendable, Equatable {
        case png
        case jpeg
    }

    public enum ExportError: Error, Sendable, Equatable {
        case formatMismatch
    }

    public let pngData: Data
    public let caption: String
    public let format: ImageFormat

    public init(pngData: Data, caption: String, format: ImageFormat = .png) {
        self.pngData = pngData
        self.caption = caption
        self.format = format
    }

    public var contentType: UTType {
        format == .jpeg ? .jpeg : .png
    }

    public static func detectFormat(from data: Data) -> ImageFormat {
        if data.count >= 3 {
            let b0 = data[data.startIndex]
            let b1 = data[data.index(after: data.startIndex)]
            let b2 = data[data.index(data.startIndex, offsetBy: 2)]
            if b0 == 0xFF && b1 == 0xD8 && b2 == 0xFF {
                return .jpeg
            }
        }
        return .png
    }

    public static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { item in
            guard item.format == .png else { throw ExportError.formatMismatch }
            return item.pngData
        }
        .exportingCondition { item in
            item.format == .png
        }

        DataRepresentation(exportedContentType: .jpeg) { item in
            guard item.format == .jpeg else { throw ExportError.formatMismatch }
            return item.pngData
        }
        .exportingCondition { item in
            item.format == .jpeg
        }
    }
}

// MARK: - Honest Async Image Save Controller

/// Coordinates async image saves so positive confirmation feedback and haptics only
/// appear after the caller confirms the Photos write succeeded.
@Observable
@MainActor
internal final class ZDRImageSaveController {
    var isSaving: Bool = false
    internal private(set) var saveTask: Task<Void, Never>?

    init(isSaving: Bool = false) {
        self.isSaving = isSaving
    }

    func performSave(
        onSaveAsync: (@MainActor () async -> Bool)?,
        onSave: (() -> Void)?,
        feedback: ZDRTransientFeedbackState,
        feedbackDuration: TimeInterval = 1.8
    ) {
        guard !isSaving else { return }
        if let onSaveAsync {
            isSaving = true
            saveTask?.cancel()
            saveTask = Task { @MainActor [weak self] in
                let succeeded = await onSaveAsync()
                guard let self, !Task.isCancelled else { return }
                self.isSaving = false
                self.saveTask = nil
                if succeeded {
                    feedback.trigger(duration: feedbackDuration)
                }
            }
        } else if let onSave {
            feedback.trigger(duration: feedbackDuration) {
                onSave()
            }
        }
    }

    func cancel() {
        saveTask?.cancel()
        saveTask = nil
        isSaving = false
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

/// 3 opacity-bucketed dot groups for batched `Canvas` rendering (3 fills vs 225).
public struct ZDRImageLatticeBuckets: Equatable, Sendable {
    public let lowOpacity: Double
    public let midOpacity: Double
    public let highOpacity: Double
    public let lowRects: [CGRect]
    public let midRects: [CGRect]
    public let highRects: [CGRect]

    public init(
        lowOpacity: Double,
        midOpacity: Double,
        highOpacity: Double,
        lowRects: [CGRect],
        midRects: [CGRect],
        highRects: [CGRect]
    ) {
        self.lowOpacity = lowOpacity
        self.midOpacity = midOpacity
        self.highOpacity = highOpacity
        self.lowRects = lowRects
        self.midRects = midRects
        self.highRects = highRects
    }
}

/// Pure harmonic lattice evaluator for `ZDRImageGeneratingCanvas`.
public enum ZDRImageLatticeMath: Sendable {
    /// Target refresh interval for the calm lattice animation (60 Hz).
    public static let latticeFrameInterval: TimeInterval = 1.0 / 60.0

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

    /// Groups lattice dots into 3 opacity buckets so `Canvas` executes at most 3 path fills per frame.
    public static func bucketDots(_ dots: [ZDRImageLatticeDot]) -> ZDRImageLatticeBuckets {
        guard let first = dots.first else {
            return ZDRImageLatticeBuckets(
                lowOpacity: 0,
                midOpacity: 0,
                highOpacity: 0,
                lowRects: [],
                midRects: [],
                highRects: []
            )
        }

        var minAlpha = first.opacity
        var maxAlpha = first.opacity
        for dot in dots {
            if dot.opacity < minAlpha { minAlpha = dot.opacity }
            if dot.opacity > maxAlpha { maxAlpha = dot.opacity }
        }

        let span = maxAlpha - minAlpha
        if span < 1e-6 {
            return ZDRImageLatticeBuckets(
                lowOpacity: 0,
                midOpacity: minAlpha,
                highOpacity: 0,
                lowRects: [],
                midRects: dots.map(\.boundingRect),
                highRects: []
            )
        }

        let t1 = minAlpha + span / 3.0
        let t2 = minAlpha + span * (2.0 / 3.0)

        var lowRects: [CGRect] = []
        var midRects: [CGRect] = []
        var highRects: [CGRect] = []
        lowRects.reserveCapacity(dots.count / 3)
        midRects.reserveCapacity(dots.count / 3)
        highRects.reserveCapacity(dots.count / 3)

        var lowSum = 0.0
        var midSum = 0.0
        var highSum = 0.0

        for dot in dots {
            if dot.opacity < t1 {
                lowRects.append(dot.boundingRect)
                lowSum += dot.opacity
            } else if dot.opacity < t2 {
                midRects.append(dot.boundingRect)
                midSum += dot.opacity
            } else {
                highRects.append(dot.boundingRect)
                highSum += dot.opacity
            }
        }

        return ZDRImageLatticeBuckets(
            lowOpacity: lowRects.isEmpty ? 0 : lowSum / Double(lowRects.count),
            midOpacity: midRects.isEmpty ? 0 : midSum / Double(midRects.count),
            highOpacity: highRects.isEmpty ? 0 : highSum / Double(highRects.count),
            lowRects: lowRects,
            midRects: midRects,
            highRects: highRects
        )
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
    @Environment(\.scenePhase) private var scenePhase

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

    private var effectiveReduceMotion: Bool {
        ZDRMotion.effectiveReduceMotion(reduceMotion)
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: ZDRRadius.sheetCard, style: .continuous)
        let isSceneActive = scenePhase == .active
        let shouldAnimate = isGenerating && !effectiveReduceMotion && isSceneActive

        VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
            ZStack {
                ZDRColor.codeWell

                TimelineView(
                    .animation(
                        minimumInterval: ZDRImageLatticeMath.latticeFrameInterval,
                        paused: !shouldAnimate
                    )
                ) { timeline in
                    let time = shouldAnimate ? timeline.date.timeIntervalSince(createdAt) : 0.0
                    Canvas { context, size in
                        drawLiquidLattice(in: &context, size: size, time: time)
                    }
                    .accessibilityHidden(true)
                }

                // Centered frosted Liquid Glass status pill (Layer 2 overlay control)
                if shouldAnimate {
                    TimelineView(.periodic(from: createdAt, by: 1.0)) { tick in
                        let elapsed = max(0, Int(tick.date.timeIntervalSince(createdAt)))
                        statusPill(elapsed: elapsed)
                    }
                } else {
                    statusPill(elapsed: isGenerating ? max(0, Int(Date().timeIntervalSince(createdAt))) : 0)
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
                .opacity((!isGenerating || effectiveReduceMotion) ? 0.85 : (isDotBright ? 1.0 : 0.32))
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
            reduceMotion: effectiveReduceMotion
        )
        let buckets = ZDRImageLatticeMath.bucketDots(dots)

        if !buckets.lowRects.isEmpty {
            var path = Path()
            for rect in buckets.lowRects { path.addEllipse(in: rect) }
            context.fill(path, with: .color(ink.opacity(buckets.lowOpacity)))
        }
        if !buckets.midRects.isEmpty {
            var path = Path()
            for rect in buckets.midRects { path.addEllipse(in: rect) }
            context.fill(path, with: .color(ink.opacity(buckets.midOpacity)))
        }
        if !buckets.highRects.isEmpty {
            var path = Path()
            for rect in buckets.highRects { path.addEllipse(in: rect) }
            context.fill(path, with: .color(ink.opacity(buckets.highOpacity)))
        }
    }
}

// MARK: - Iris Blur-to-Sharp Generated Image Card

/// Displays an in-chat generated image with an iris blur-to-sharp reveal when
/// creation completes, quiet 1-line caption, and understated Save/Copy/Share/Regenerate controls.
public struct ZDRGeneratedImageCard: View {
    public let imageID: String?
    public let prompt: String
    public let styleLabel: String
    public let pngData: Data?
    public let isGenerating: Bool
    public let errorMessage: String?
    public let createdAt: Date
    public let onTapImage: (() -> Void)?
    public let onSave: (() -> Void)?
    public let onSaveAsync: (@MainActor () async -> Bool)?
    public let onCopy: (() -> Void)?
    public let onRegenerate: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @State private var isRevealed: Bool
    @State private var saveFeedback: ZDRTransientFeedbackState
    @State private var copyFeedback: ZDRTransientFeedbackState
    @State private var saveController: ZDRImageSaveController
    @State private var revealSuccessTick = 0
    #if canImport(UIKit)
    @State private var decodedImage: UIImage?
    #endif
    @State private var decodeFailed = false

    public init(
        imageID: String? = nil,
        prompt: String,
        styleLabel: String,
        pngData: Data?,
        isGenerating: Bool,
        errorMessage: String? = nil,
        createdAt: Date = Date(),
        onTapImage: (() -> Void)? = nil,
        onSave: (() -> Void)? = nil,
        onSaveAsync: (@MainActor () async -> Bool)? = nil,
        onCopy: (() -> Void)? = nil,
        onRegenerate: (() -> Void)? = nil
    ) {
        self.init(
            imageID: imageID,
            prompt: prompt,
            styleLabel: styleLabel,
            pngData: pngData,
            isGenerating: isGenerating,
            errorMessage: errorMessage,
            createdAt: createdAt,
            saveFeedback: ZDRTransientFeedbackState(),
            copyFeedback: ZDRTransientFeedbackState(),
            saveController: ZDRImageSaveController(),
            onTapImage: onTapImage,
            onSave: onSave,
            onSaveAsync: onSaveAsync,
            onCopy: onCopy,
            onRegenerate: onRegenerate
        )
    }

    internal init(
        imageID: String? = nil,
        prompt: String,
        styleLabel: String,
        pngData: Data?,
        isGenerating: Bool,
        errorMessage: String? = nil,
        createdAt: Date = Date(),
        saveFeedback: ZDRTransientFeedbackState,
        copyFeedback: ZDRTransientFeedbackState = ZDRTransientFeedbackState(),
        saveController: ZDRImageSaveController = ZDRImageSaveController(),
        onTapImage: (() -> Void)? = nil,
        onSave: (() -> Void)? = nil,
        onSaveAsync: (@MainActor () async -> Bool)? = nil,
        onCopy: (() -> Void)? = nil,
        onRegenerate: (() -> Void)? = nil
    ) {
        self.imageID = imageID
        self.prompt = prompt
        self.styleLabel = styleLabel
        self.pngData = pngData
        self.isGenerating = isGenerating
        self.errorMessage = errorMessage
        self.createdAt = createdAt
        self._saveFeedback = State(initialValue: saveFeedback)
        self._copyFeedback = State(initialValue: copyFeedback)
        self._saveController = State(initialValue: saveController)
        self.onTapImage = onTapImage
        self.onSave = onSave
        self.onSaveAsync = onSaveAsync
        self.onCopy = onCopy
        self.onRegenerate = onRegenerate

        // Existing images from saved sessions render crisp immediately;
        // newly generated images animate from iris blur to full sharpness.
        let isFreshlyFinished = pngData != nil && !isGenerating && Date().timeIntervalSince(createdAt) < 4.0
        self._isRevealed = State(initialValue: pngData != nil && !isGenerating && !isFreshlyFinished)
    }

    private var hasSaveAction: Bool {
        onSaveAsync != nil || onSave != nil
    }

    private var decodeTaskID: String {
        guard let pngData, !isGenerating else { return "idle" }
        return "\(imageID ?? ""):\(pngData.count):\(pngData.prefix(16).base64EncodedString())"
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
            } else if let pngData, let renderedImage = resolvedPlatformImage(from: pngData) {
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
            } else if pngData != nil && decodeFailed {
                ZDRSectionNotice(
                    systemImage: "photo.badge.exclamationmark",
                    message: "Could not display this image.",
                    tone: .warning,
                    actionTitle: onRegenerate != nil ? "Regenerate" : nil,
                    onAction: onRegenerate
                )
                .frame(maxWidth: 320, alignment: .leading)
                .accessibilityIdentifier("generatedImage.decodeFallbackNotice")
            } else if pngData != nil {
                RoundedRectangle(cornerRadius: ZDRRadius.card, style: .continuous)
                    .fill(ZDRColor.surface)
                    .aspectRatio(1.0, contentMode: .fit)
                    .frame(maxWidth: 320)
                    .zdrHairlineBorder(in: RoundedRectangle(cornerRadius: ZDRRadius.card, style: .continuous))
                    .accessibilityHidden(true)
            }
        }
        .task(id: decodeTaskID) {
            await decodeImageOffMainIfNeeded()
        }
        .onAppear {
            if !isGenerating, let pngData, resolvedPlatformImage(from: pngData) != nil, !isRevealed {
                triggerIrisReveal()
            }
        }
        .onChange(of: isGenerating) { wasGenerating, nowGenerating in
            if nowGenerating {
                isRevealed = false
                decodeFailed = false
                #if canImport(UIKit)
                decodedImage = nil
                #endif
            } else if wasGenerating, let pngData, resolvedPlatformImage(from: pngData) != nil {
                triggerIrisReveal()
            }
        }
        .zdrSensoryFeedback(.success, trigger: revealSuccessTick, enabled: hapticsEnabled)
        .sensoryFeedback(trigger: saveFeedback.isActive) {
            (hapticsEnabled && saveFeedback.isActive) ? .selection : nil
        }
        .sensoryFeedback(trigger: copyFeedback.isActive) {
            (hapticsEnabled && copyFeedback.isActive) ? .selection : nil
        }
        .onDisappear {
            saveController.cancel()
            saveFeedback.cancel()
            copyFeedback.cancel()
        }
    }

    private func completedCard(pngData: Data, image: Image) -> some View {
        let shape = RoundedRectangle(cornerRadius: ZDRRadius.sheetCard, style: .continuous)
        let revealBlur: CGFloat = (isRevealed || reduceMotion) ? 0 : 22
        let revealScale: CGFloat = (isRevealed || reduceMotion) ? 1.0 : 0.96
        let revealOpacity: Double = isRevealed ? 1.0 : 0.15

        return VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
            Button(action: performTapImage) {
                ZStack {
                    ZDRColor.codeWell
                    image
                        .resizable()
                        .scaledToFill()
                        .modifier(ZDRConditionalBlurModifier(radius: revealBlur))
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

            VStack(alignment: .leading, spacing: 2) {
                if !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(prompt)
                        .font(ZDRTypography.metadata)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 300, alignment: .leading)
                }

                actionControls(pngData: pngData, image: image)
                    .frame(maxWidth: 300, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private func actionControls(pngData: Data, image: Image) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 0) {
                saveActionButton
                copyActionButton
                shareActionButton(pngData: pngData, image: image)
                regenerateActionButton
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: ZDRSpacing.sm) {
                    saveActionButton
                    copyActionButton
                    shareActionButton(pngData: pngData, image: image)
                    regenerateActionButton
                    Spacer(minLength: 0)
                }

                VStack(alignment: .leading, spacing: 0) {
                    if hasSaveAction || onCopy != nil {
                        HStack(spacing: ZDRSpacing.md) {
                            saveActionButton
                            copyActionButton
                            Spacer(minLength: 0)
                        }
                    }
                    HStack(spacing: ZDRSpacing.md) {
                        shareActionButton(pngData: pngData, image: image)
                        regenerateActionButton
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var saveActionButton: some View {
        if hasSaveAction {
            Button(action: performSaveAction) {
                HStack(spacing: 4) {
                    if saveController.isSaving {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(ZDRColor.inkSecondary)
                            .accessibilityHidden(true)
                    } else {
                        Image(systemName: saveFeedback.isActive ? "checkmark" : "square.and.arrow.down")
                            .font(.caption.weight(.medium))
                            .contentTransition(.symbolEffect(.replace))
                            .accessibilityHidden(true)
                    }
                    Text(saveController.isSaving ? "Saving" : (saveFeedback.isActive ? "Saved" : "Save"))
                        .font(ZDRTypography.micro.weight(.medium))
                        .lineLimit(1)
                }
                .foregroundStyle(
                    saveController.isSaving
                        ? ZDRColor.inkTertiary
                        : (saveFeedback.isActive ? ZDRColor.positive : ZDRColor.inkSecondary)
                )
                .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
                .padding(.horizontal, 4)
                .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(saveController.isSaving)
            .accessibilityIdentifier("generatedImage.saveButton")
            .accessibilityLabel(
                Text(saveController.isSaving ? "Saving image" : (saveFeedback.isActive ? "Saved image" : "Save image"))
            )
        }
    }

    @ViewBuilder
    private var copyActionButton: some View {
        if onCopy != nil {
            Button(action: performCopyAction) {
                HStack(spacing: 4) {
                    Image(systemName: copyFeedback.isActive ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.medium))
                        .contentTransition(.symbolEffect(.replace))
                        .accessibilityHidden(true)
                    Text(copyFeedback.isActive ? "Copied" : "Copy")
                        .font(ZDRTypography.micro.weight(.medium))
                        .lineLimit(1)
                }
                .foregroundStyle(copyFeedback.isActive ? ZDRColor.positive : ZDRColor.inkSecondary)
                .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
                .padding(.horizontal, 4)
                .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("generatedImage.copyButton")
            .accessibilityLabel(Text(copyFeedback.isActive ? "Copied image" : "Copy image"))
        }
    }

    private func shareActionButton(pngData: Data, image: Image) -> some View {
        let format = ZDRTransferableImage.detectFormat(from: pngData)
        return ShareLink(
            item: ZDRTransferableImage(pngData: pngData, caption: prompt, format: format),
            preview: SharePreview(prompt.isEmpty ? "Generated image" : prompt, image: image)
        ) {
            HStack(spacing: 4) {
                Image(systemName: "square.and.arrow.up")
                    .font(.caption.weight(.medium))
                    .accessibilityHidden(true)
                Text("Share")
                    .font(ZDRTypography.micro.weight(.medium))
                    .lineLimit(1)
            }
            .foregroundStyle(ZDRColor.inkSecondary)
            .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
            .padding(.horizontal, 4)
            .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("generatedImage.shareButton")
        .accessibilityLabel(Text("Share image"))
    }

    @ViewBuilder
    private var regenerateActionButton: some View {
        if let onRegenerate {
            Button(action: onRegenerate) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.medium))
                        .accessibilityHidden(true)
                    Text("Regenerate")
                        .font(ZDRTypography.micro.weight(.medium))
                        .lineLimit(1)
                }
                .foregroundStyle(ZDRColor.inkSecondary)
                .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
                .padding(.horizontal, 4)
                .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("generatedImage.regenerateButton")
            .accessibilityLabel(Text("Regenerate image"))
        }
    }

    internal func performTapImage() {
        onTapImage?()
    }

    internal func performSaveAction() {
        saveController.performSave(
            onSaveAsync: onSaveAsync,
            onSave: onSave,
            feedback: saveFeedback
        )
    }

    internal func performCopyAction() {
        guard let onCopy else { return }
        copyFeedback.trigger(duration: 1.8) { onCopy() }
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

    private func resolvedPlatformImage(from data: Data) -> Image? {
        #if canImport(UIKit)
        if let cached = ZDRDecodedImageCache.shared.cachedImage(
            forKey: imageID ?? "",
            data: data,
            bucket: .card768
        ) {
            return Image(uiImage: cached)
        }
        if let decodedImage {
            return Image(uiImage: decodedImage)
        }
        return nil
        #else
        return nil
        #endif
    }

    private func decodeImageOffMainIfNeeded() async {
        decodeFailed = false
        guard !isGenerating, let pngData else {
            #if canImport(UIKit)
            decodedImage = nil
            #endif
            return
        }
        #if canImport(UIKit)
        if let cached = ZDRDecodedImageCache.shared.cachedImage(
            forKey: imageID ?? "",
            data: pngData,
            bucket: .card768
        ) {
            decodedImage = cached
            if !isRevealed {
                triggerIrisReveal()
            }
            return
        }
        decodedImage = nil
        let loaded = await ZDRDecodedImageCache.shared.loadImageAsync(
            forKey: imageID ?? "",
            data: pngData,
            bucket: .card768
        )
        guard !Task.isCancelled else { return }
        if let loaded {
            decodedImage = loaded
            if !isRevealed {
                triggerIrisReveal()
            }
        } else {
            decodeFailed = true
        }
        #else
        decodeFailed = true
        #endif
    }
}
