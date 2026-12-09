import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Pure state & timing math for `HoldToConfirmCapsule`.
public enum ZDRHoldToConfirmMath: Sendable {
    public static let cancelDistancePoints: CGFloat = 52.0

    public static func effectiveDurationSeconds(holdDurationMs: Int, clockHeadroomMs: Int) -> Double {
        let clampedHold = max(holdDurationMs, 0)
        let clampedHeadroom = max(clockHeadroomMs, 0)
        let totalMs = clampedHold > 0 ? clampedHold + clampedHeadroom : 0
        return Double(totalMs) / 1000.0
    }

    public static func progress(elapsedSeconds: Double, targetSeconds: Double) -> Double {
        guard targetSeconds > 0 else { return 1.0 }
        return min(max(elapsedSeconds / targetSeconds, 0.0), 1.0)
    }

    public static func remainingSeconds(progress: Double, targetSeconds: Double) -> Double {
        max(0.0, targetSeconds * (1.0 - min(max(progress, 0.0), 1.0)))
    }

    public static func isDragCancelled(translation: CGSize) -> Bool {
        hypot(translation.width, translation.height) > cancelDistancePoints
    }

    public static func shouldShowEarlyReleaseHint(progress: Double) -> Bool {
        progress > 0.08 && progress < 1.0
    }
}

/// Main-actor controller managing monotonic hold progress, milestone haptics,
/// early-release hints, and VoiceOver confirmation delays for `HoldToConfirmCapsule`.
@Observable
@MainActor
public final class ZDRHoldToConfirmController {
    public var isHolding = false
    public var progress: Double = 0
    public var isCompleted = false
    public var showEarlyReleaseHint = false
    public var showAccessibleConfirm = false

    public private(set) var pressTickCount = 0
    public private(set) var milestoneTickCount = 0
    public private(set) var successTickCount = 0
    public private(set) var didCancelCurrentDrag = false

    private var holdTask: Task<Void, Never>?
    private var hintTask: Task<Void, Never>?

    public init() {}

    public func handleTap(
        isDisabled: Bool,
        voiceOverEnabled: Bool,
        holdDurationMs: Int,
        reduceMotion: Bool,
        hintDurationSeconds: TimeInterval = 1.8,
        onComplete: @escaping @MainActor () -> Void
    ) {
        guard !isDisabled, !isCompleted else { return }
        if voiceOverEnabled || holdDurationMs == 0 {
            if holdDurationMs == 0 {
                commitImmediately(reduceMotion: reduceMotion, onComplete: onComplete)
            } else {
                showAccessibleConfirm = true
            }
        } else {
            triggerEarlyReleaseHint(reduceMotion: reduceMotion, duration: hintDurationSeconds)
        }
    }

    public func handleAccessibleAction(
        isDisabled: Bool,
        holdDurationMs: Int,
        reduceMotion: Bool,
        onComplete: @escaping @MainActor () -> Void
    ) {
        guard !isDisabled, !isCompleted else { return }
        if holdDurationMs <= 0 {
            commitImmediately(reduceMotion: reduceMotion, onComplete: onComplete)
        } else {
            showAccessibleConfirm = true
        }
    }

    public func handleDragChanged(
        translation: CGSize,
        isDisabled: Bool,
        holdDurationMs: Int,
        clockHeadroomMs: Int,
        reduceMotion: Bool,
        onComplete: @escaping @MainActor () -> Void
    ) {
        guard !isDisabled, !isCompleted, !didCancelCurrentDrag else { return }
        if ZDRHoldToConfirmMath.isDragCancelled(translation: translation) {
            didCancelCurrentDrag = true
            if isHolding {
                cancelHold(showHint: false, reduceMotion: reduceMotion)
            }
            return
        }
        if !isHolding {
            startHold(
                holdDurationMs: holdDurationMs,
                clockHeadroomMs: clockHeadroomMs,
                reduceMotion: reduceMotion,
                onComplete: onComplete
            )
        }
    }

    public func handleDragEnded(reduceMotion: Bool, hintDurationSeconds: TimeInterval = 1.8) {
        let wasCancelled = didCancelCurrentDrag
        didCancelCurrentDrag = false
        guard !isCompleted, !wasCancelled else { return }
        if isHolding {
            cancelHold(
                showHint: ZDRHoldToConfirmMath.shouldShowEarlyReleaseHint(progress: progress),
                reduceMotion: reduceMotion,
                hintDurationSeconds: hintDurationSeconds
            )
        }
    }

    public func startHold(
        holdDurationMs: Int,
        clockHeadroomMs: Int,
        reduceMotion: Bool,
        pollMilliseconds: Int = 16,
        onComplete: @escaping @MainActor () -> Void
    ) {
        guard !isHolding, !isCompleted else { return }
        didCancelCurrentDrag = false
        if holdDurationMs <= 0 {
            commitImmediately(reduceMotion: reduceMotion, onComplete: onComplete)
            return
        }

        isHolding = true
        showEarlyReleaseHint = false
        hintTask?.cancel()
        hintTask = nil
        pressTickCount += 1

        let targetSeconds = ZDRHoldToConfirmMath.effectiveDurationSeconds(
            holdDurationMs: holdDurationMs,
            clockHeadroomMs: clockHeadroomMs
        )
        holdTask?.cancel()
        holdTask = Task { @MainActor [weak self] in
            let clock = ContinuousClock()
            let start = clock.now
            var hit33 = false
            var hit66 = false

            while !Task.isCancelled, let self {
                let elapsed = start.duration(to: clock.now)
                let seconds = Double(elapsed.components.seconds)
                    + Double(elapsed.components.attoseconds) / 1e18
                let fraction = ZDRHoldToConfirmMath.progress(
                    elapsedSeconds: seconds,
                    targetSeconds: targetSeconds
                )
                self.progress = fraction

                if !hit33 && fraction >= 0.33 {
                    hit33 = true
                    self.milestoneTickCount += 1
                }
                if !hit66 && fraction >= 0.66 {
                    hit66 = true
                    self.milestoneTickCount += 1
                }

                if fraction >= 1.0 {
                    self.finishHold(reduceMotion: reduceMotion, onComplete: onComplete)
                    return
                }
                try? await Task.sleep(for: .milliseconds(max(4, pollMilliseconds)))
            }
        }
    }

    public func cancelHold(
        showHint: Bool,
        reduceMotion: Bool,
        hintDurationSeconds: TimeInterval = 1.8
    ) {
        holdTask?.cancel()
        holdTask = nil
        isHolding = false
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            progress = 0
        }
        if showHint {
            triggerEarlyReleaseHint(reduceMotion: reduceMotion, duration: hintDurationSeconds)
        }
    }

    public func triggerEarlyReleaseHint(reduceMotion: Bool, duration: TimeInterval = 1.8) {
        hintTask?.cancel()
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            showEarlyReleaseHint = true
        }
        hintTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0.01, duration)))
            guard !Task.isCancelled, let self else { return }
            withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                self.showEarlyReleaseHint = false
            }
        }
    }

    public func finishHold(reduceMotion: Bool, onComplete: @escaping @MainActor () -> Void) {
        holdTask?.cancel()
        holdTask = nil
        hintTask?.cancel()
        hintTask = nil
        isHolding = false
        didCancelCurrentDrag = false
        showEarlyReleaseHint = false
        showAccessibleConfirm = false
        withAnimation(ZDRMotion.morph(reduceMotion: reduceMotion)) {
            progress = 1.0
            isCompleted = true
        }
        successTickCount += 1
        onComplete()
    }

    public func commitImmediately(reduceMotion: Bool, onComplete: @escaping @MainActor () -> Void) {
        holdTask?.cancel()
        holdTask = nil
        hintTask?.cancel()
        hintTask = nil
        isHolding = false
        didCancelCurrentDrag = false
        showEarlyReleaseHint = false
        showAccessibleConfirm = false
        withAnimation(ZDRMotion.morph(reduceMotion: reduceMotion)) {
            progress = 1.0
            isCompleted = true
        }
        successTickCount += 1
        onComplete()
    }

    public func runAccessibleDelayedCommit(
        holdDurationMs: Int,
        clockHeadroomMs: Int,
        reduceMotion: Bool,
        pollMilliseconds: Int = 25,
        onComplete: @escaping @MainActor () -> Void
    ) {
        guard !isCompleted else { return }
        let targetSeconds = ZDRHoldToConfirmMath.effectiveDurationSeconds(
            holdDurationMs: holdDurationMs,
            clockHeadroomMs: clockHeadroomMs
        )
        guard targetSeconds > 0 else {
            commitImmediately(reduceMotion: reduceMotion, onComplete: onComplete)
            return
        }
        isHolding = true
        holdTask?.cancel()
        holdTask = Task { @MainActor [weak self] in
            let clock = ContinuousClock()
            let start = clock.now
            while !Task.isCancelled, let self {
                let elapsed = start.duration(to: clock.now)
                let seconds = Double(elapsed.components.seconds)
                    + Double(elapsed.components.attoseconds) / 1e18
                self.progress = ZDRHoldToConfirmMath.progress(
                    elapsedSeconds: seconds,
                    targetSeconds: targetSeconds
                )
                if self.progress >= 1.0 {
                    self.finishHold(reduceMotion: reduceMotion, onComplete: onComplete)
                    return
                }
                try? await Task.sleep(for: .milliseconds(max(4, pollMilliseconds)))
            }
        }
    }

    public func reset() {
        holdTask?.cancel()
        holdTask = nil
        hintTask?.cancel()
        hintTask = nil
        isHolding = false
        isCompleted = false
        progress = 0
        showEarlyReleaseHint = false
        showAccessibleConfirm = false
        didCancelCurrentDrag = false
    }

    public func cancelTasks() {
        holdTask?.cancel()
        holdTask = nil
        hintTask?.cancel()
        hintTask = nil
        didCancelCurrentDrag = false
        if isHolding && !isCompleted {
            isHolding = false
            progress = 0
        }
    }
}

/// Tactile Liquid Glass hold-to-confirm capsule synchronized with server-enforced
/// hold durations (e.g. 900 ms for high risk, 1400 ms for critical risk).
///
/// Features:
/// - Smooth monotonic clock fill with configurable server clock headroom (+50 ms default).
/// - Critically damped spring-back on early release with a calm inline hint.
/// - Tactile milestone haptics at press start, 33%, 66%, and completion.
/// - Full VoiceOver / Switch Control accessibility path so users who cannot
///   sustain a continuous hold can still authorize deliberately.
public struct HoldToConfirmCapsule: View {
    public let title: String
    public let holdingTitle: String
    public let completedTitle: String
    public let holdDurationMs: Int
    public let clockHeadroomMs: Int
    public let isDestructive: Bool
    public let isDisabled: Bool
    public let systemImage: String?
    public let resetTrigger: Int
    public let useLayer1OpaqueSurface: Bool
    public let onComplete: @MainActor () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @State private var controller: ZDRHoldToConfirmController

    public init(
        title: String = "Hold to allow",
        holdingTitle: String = "Keep holding",
        completedTitle: String = "Allowed",
        holdDurationMs: Int = 900,
        clockHeadroomMs: Int = 50,
        isDestructive: Bool = true,
        isDisabled: Bool = false,
        systemImage: String? = nil,
        resetTrigger: Int = 0,
        useLayer1OpaqueSurface: Bool = false,
        onComplete: @escaping @MainActor () -> Void
    ) {
        self.init(
            title: title,
            holdingTitle: holdingTitle,
            completedTitle: completedTitle,
            holdDurationMs: holdDurationMs,
            clockHeadroomMs: clockHeadroomMs,
            isDestructive: isDestructive,
            isDisabled: isDisabled,
            systemImage: systemImage,
            resetTrigger: resetTrigger,
            useLayer1OpaqueSurface: useLayer1OpaqueSurface,
            controller: ZDRHoldToConfirmController(),
            onComplete: onComplete
        )
    }

    internal init(
        title: String = "Hold to allow",
        holdingTitle: String = "Keep holding",
        completedTitle: String = "Allowed",
        holdDurationMs: Int = 900,
        clockHeadroomMs: Int = 50,
        isDestructive: Bool = true,
        isDisabled: Bool = false,
        systemImage: String? = nil,
        resetTrigger: Int = 0,
        useLayer1OpaqueSurface: Bool = false,
        controller: ZDRHoldToConfirmController,
        onComplete: @escaping @MainActor () -> Void
    ) {
        self.title = title
        self.holdingTitle = holdingTitle
        self.completedTitle = completedTitle
        self.holdDurationMs = max(holdDurationMs, 0)
        self.clockHeadroomMs = max(clockHeadroomMs, 0)
        self.isDestructive = isDestructive
        self.isDisabled = isDisabled
        self.systemImage = systemImage
        self.resetTrigger = resetTrigger
        self.useLayer1OpaqueSurface = useLayer1OpaqueSurface
        self._controller = State(initialValue: controller)
        self.onComplete = onComplete
    }

    private var effectiveDurationSeconds: Double {
        ZDRHoldToConfirmMath.effectiveDurationSeconds(
            holdDurationMs: holdDurationMs,
            clockHeadroomMs: clockHeadroomMs
        )
    }

    private var fillTint: Color {
        isDestructive ? ZDRColor.danger : ZDRColor.primaryActionFill
    }

    private var activeInk: Color {
        if controller.isCompleted || controller.progress > 0.52 {
            return isDestructive ? Color.white : ZDRColor.primaryActionInk
        }
        return isDestructive ? ZDRColor.dangerText : ZDRColor.inkPrimary
    }

    private var currentLabel: String {
        if controller.isCompleted { return completedTitle }
        if controller.isHolding { return holdingTitle }
        return title
    }

    public var body: some View {
        VStack(spacing: ZDRSpacing.xxs) {
            capsuleBody
                .contentShape(Capsule())
                .scaleEffect(controller.isHolding && !reduceMotion ? 0.985 : 1.0)
                .animation(ZDRMotion.snappy(reduceMotion: reduceMotion), value: controller.isHolding)
                .gesture(holdGesture, isEnabled: !isDisabled && !controller.isCompleted && !voiceOverEnabled)
                .onTapGesture {
                    performTap()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(Text(title))
                .accessibilityHint(
                    Text(
                        holdDurationMs > 0
                            ? "Press and hold to confirm, or activate with VoiceOver for confirmation."
                            : "Double tap to allow."
                    )
                )
                .accessibilityAction(named: Text("Confirm action")) {
                    performAccessibleConfirmAction()
                }
                .confirmationDialog(
                    title,
                    isPresented: $controller.showAccessibleConfirm,
                    titleVisibility: .visible
                ) {
                    Button(
                        isDestructive ? "Confirm destructive action" : "Confirm",
                        role: isDestructive ? .destructive : nil
                    ) {
                        performAccessibleDelayedCommit()
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This action requires deliberate confirmation before running.")
                }

            if controller.showEarlyReleaseHint && !controller.isCompleted {
                Text("Keep holding to confirm")
                    .font(ZDRTypography.micro)
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .transition(.opacity)
            }
        }
        .opacity(isDisabled ? 0.45 : 1.0)
        .sensoryFeedback(trigger: controller.pressTickCount) {
            hapticsEnabled ? .impact(weight: .light, intensity: 0.65) : nil
        }
        .sensoryFeedback(trigger: controller.milestoneTickCount) {
            hapticsEnabled ? .impact(flexibility: .rigid, intensity: 0.45) : nil
        }
        .sensoryFeedback(trigger: controller.successTickCount) {
            hapticsEnabled ? .success : nil
        }
        .onChange(of: resetTrigger) { _, _ in
            controller.reset()
        }
        .onDisappear {
            controller.cancelTasks()
        }
    }

    @ViewBuilder
    private var capsuleLabelContent: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 2) {
                HStack(spacing: ZDRSpacing.xs) {
                    if controller.isCompleted {
                        Image(systemName: "checkmark")
                            .font(ZDRTypography.control)
                            .transition(.opacity)
                    } else if let systemImage {
                        Image(systemName: systemImage)
                            .font(ZDRTypography.control)
                    }
                    Text(currentLabel)
                        .font(ZDRTypography.control)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
                if holdDurationMs > 0 && !controller.isCompleted {
                    let remaining = ZDRHoldToConfirmMath.remainingSeconds(
                        progress: controller.progress,
                        targetSeconds: effectiveDurationSeconds
                    )
                    Text(String(format: "%.1fs", remaining))
                        .font(ZDRTypography.micro.monospacedDigit())
                        .opacity(controller.isHolding ? 0.96 : 0.86)
                }
            }
            .padding(.vertical, ZDRSpacing.xs)
        } else {
            HStack(spacing: ZDRSpacing.xs) {
                if controller.isCompleted {
                    Image(systemName: "checkmark")
                        .font(ZDRTypography.control)
                        .transition(.opacity)
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(ZDRTypography.control)
                }

                Text(currentLabel)
                    .font(ZDRTypography.control)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                if holdDurationMs > 0 && !controller.isCompleted {
                    let remaining = ZDRHoldToConfirmMath.remainingSeconds(
                        progress: controller.progress,
                        targetSeconds: effectiveDurationSeconds
                    )
                    Text(String(format: "%.1fs", remaining))
                        .font(ZDRTypography.micro.monospacedDigit())
                        .opacity(controller.isHolding ? 0.96 : 0.86)
                }
            }
        }
    }

    @ViewBuilder
    private var capsuleBody: some View {
        let base = capsuleLabelContent
            .foregroundStyle(activeInk)
            .padding(.horizontal, ZDRSpacing.md)
            .frame(maxWidth: .infinity, minHeight: 52)
            .fixedSize(horizontal: false, vertical: true)
            .background {
                GeometryReader { proxy in
                    Rectangle()
                        .fill(controller.isCompleted ? (isDestructive ? ZDRColor.danger : ZDRColor.positive) : fillTint)
                        .frame(width: max(0, proxy.size.width * controller.progress))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .clipShape(Capsule())
                .allowsHitTesting(false)
            }

        if useLayer1OpaqueSurface {
            base
                .background(
                    isDestructive ? ZDRColor.dangerTint : ZDRColor.surface,
                    in: Capsule()
                )
                .zdrHairlineBorder(
                    in: Capsule(),
                    color: isDestructive
                        ? ZDRColor.danger.opacity(reduceTransparency ? 0.9 : 0.45)
                        : ZDRColor.hairline
                )
        } else {
            base
                .zdrGlassChrome(
                    in: Capsule(),
                    tint: isDestructive ? ZDRColor.dangerTint : nil,
                    interactive: !isDisabled && !controller.isCompleted,
                    borderColor: isDestructive ? ZDRColor.danger.opacity(reduceTransparency ? 0.9 : 0.45) : nil
                )
        }
    }

    internal func performTap(voiceOverOverride: Bool? = nil, reduceMotionOverride: Bool? = nil) {
        controller.handleTap(
            isDisabled: isDisabled,
            voiceOverEnabled: voiceOverOverride ?? voiceOverEnabled,
            holdDurationMs: holdDurationMs,
            reduceMotion: reduceMotionOverride ?? reduceMotion,
            onComplete: onComplete
        )
    }

    internal func performAccessibleConfirmAction(reduceMotionOverride: Bool? = nil) {
        controller.handleAccessibleAction(
            isDisabled: isDisabled,
            holdDurationMs: holdDurationMs,
            reduceMotion: reduceMotionOverride ?? reduceMotion,
            onComplete: onComplete
        )
    }

    internal func performAccessibleDelayedCommit(reduceMotionOverride: Bool? = nil) {
        controller.runAccessibleDelayedCommit(
            holdDurationMs: holdDurationMs,
            clockHeadroomMs: clockHeadroomMs,
            reduceMotion: reduceMotionOverride ?? reduceMotion,
            onComplete: onComplete
        )
    }

    internal func performDragChanged(translation: CGSize, reduceMotionOverride: Bool? = nil) {
        controller.handleDragChanged(
            translation: translation,
            isDisabled: isDisabled,
            holdDurationMs: holdDurationMs,
            clockHeadroomMs: clockHeadroomMs,
            reduceMotion: reduceMotionOverride ?? reduceMotion,
            onComplete: onComplete
        )
    }

    internal func performDragEnded(reduceMotionOverride: Bool? = nil) {
        controller.handleDragEnded(reduceMotion: reduceMotionOverride ?? reduceMotion)
    }

    private var holdGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in performDragChanged(translation: value.translation) }
            .onEnded { _ in performDragEnded() }
    }
}
