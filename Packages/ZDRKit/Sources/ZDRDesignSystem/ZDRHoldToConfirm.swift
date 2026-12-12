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
    public var isCompleted = false
    public var showEarlyReleaseHint = false
    public var showAccessibleConfirm = false

    public private(set) var pressTickCount = 0
    public private(set) var milestoneTickCount = 0
    public private(set) var successTickCount = 0
    public private(set) var didCancelCurrentDrag = false
    public private(set) var hasPassedMidpoint = false

    private var storedProgress: Double = 0
    @ObservationIgnored private var holdStartInstant: ContinuousClock.Instant?
    @ObservationIgnored private var holdTargetSeconds: Double = 0
    @ObservationIgnored private var holdTask: Task<Void, Never>?
    @ObservationIgnored private var hintTask: Task<Void, Never>?

    public init() {}

    /// Live hold fraction computed on demand from the monotonic `ContinuousClock`
    /// while holding (avoiding 60 Hz `@MainActor` mutations), or the explicit stored
    /// value when idle, completed, or manually configured in previews/tests.
    public var progress: Double {
        get {
            if let start = holdStartInstant, isHolding, !isCompleted, holdTargetSeconds > 0 {
                let elapsed = start.duration(to: ContinuousClock().now)
                let seconds = Double(elapsed.components.seconds)
                    + Double(elapsed.components.attoseconds) / 1e18
                return ZDRHoldToConfirmMath.progress(
                    elapsedSeconds: seconds,
                    targetSeconds: holdTargetSeconds
                )
            }
            return storedProgress
        }
        set {
            holdStartInstant = nil
            holdTargetSeconds = 0
            storedProgress = newValue
        }
    }

    internal var isActivelyTimingHold: Bool {
        holdStartInstant != nil && isHolding && !isCompleted && holdTargetSeconds > 0
    }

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
            let currentProgress = progress
            // Handle both quick taps and early releases cleanly inside DragGesture.onEnded
            // without a conflicting tap gesture alongside DragGesture(minimumDistance: 0).
            cancelHold(
                showHint: currentProgress < 1.0,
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
        _ = pollMilliseconds
        guard !isHolding, !isCompleted else { return }
        didCancelCurrentDrag = false
        if holdDurationMs <= 0 {
            commitImmediately(reduceMotion: reduceMotion, onComplete: onComplete)
            return
        }

        let targetSeconds = ZDRHoldToConfirmMath.effectiveDurationSeconds(
            holdDurationMs: holdDurationMs,
            clockHeadroomMs: clockHeadroomMs
        )
        let clock = ContinuousClock()
        let start = clock.now

        holdStartInstant = start
        holdTargetSeconds = targetSeconds
        storedProgress = 0
        hasPassedMidpoint = false
        isHolding = true
        showEarlyReleaseHint = false
        hintTask?.cancel()
        hintTask = nil
        pressTickCount += 1

        holdTask?.cancel()
        holdTask = Task { @MainActor [weak self] in
            let milestone33 = start.advanced(by: .seconds(targetSeconds * 0.33))
            let milestone66 = start.advanced(by: .seconds(targetSeconds * 0.66))
            let completionInstant = start.advanced(by: .seconds(targetSeconds))

            if clock.now < milestone33 {
                try? await clock.sleep(until: milestone33)
            }
            guard !Task.isCancelled else { return }
            self?.milestoneTickCount += 1

            if clock.now < milestone66 {
                try? await clock.sleep(until: milestone66)
            }
            guard !Task.isCancelled else { return }
            self?.hasPassedMidpoint = true
            self?.milestoneTickCount += 1

            if clock.now < completionInstant {
                try? await clock.sleep(until: completionInstant)
            }
            guard !Task.isCancelled, let controller = self else { return }
            controller.finishHold(reduceMotion: reduceMotion, onComplete: onComplete)
        }
    }

    public func cancelHold(
        showHint: Bool,
        reduceMotion: Bool,
        hintDurationSeconds: TimeInterval = 1.8
    ) {
        holdTask?.cancel()
        holdTask = nil
        holdStartInstant = nil
        holdTargetSeconds = 0
        hasPassedMidpoint = false
        isHolding = false
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            storedProgress = 0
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
        holdStartInstant = nil
        holdTargetSeconds = 0
        hasPassedMidpoint = true
        isHolding = false
        didCancelCurrentDrag = false
        showEarlyReleaseHint = false
        showAccessibleConfirm = false
        withAnimation(ZDRMotion.morph(reduceMotion: reduceMotion)) {
            storedProgress = 1.0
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
        holdStartInstant = nil
        holdTargetSeconds = 0
        hasPassedMidpoint = true
        isHolding = false
        didCancelCurrentDrag = false
        showEarlyReleaseHint = false
        showAccessibleConfirm = false
        withAnimation(ZDRMotion.morph(reduceMotion: reduceMotion)) {
            storedProgress = 1.0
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
        _ = pollMilliseconds
        guard !isCompleted else { return }
        let targetSeconds = ZDRHoldToConfirmMath.effectiveDurationSeconds(
            holdDurationMs: holdDurationMs,
            clockHeadroomMs: clockHeadroomMs
        )
        guard targetSeconds > 0 else {
            commitImmediately(reduceMotion: reduceMotion, onComplete: onComplete)
            return
        }
        let clock = ContinuousClock()
        let start = clock.now
        holdStartInstant = start
        holdTargetSeconds = targetSeconds
        storedProgress = 0
        hasPassedMidpoint = false
        isHolding = true
        holdTask?.cancel()
        holdTask = Task { @MainActor [weak self] in
            try? await clock.sleep(until: start.advanced(by: .seconds(targetSeconds)))
            guard !Task.isCancelled, let self else { return }
            self.finishHold(reduceMotion: reduceMotion, onComplete: onComplete)
        }
    }

    public func reset() {
        holdTask?.cancel()
        holdTask = nil
        hintTask?.cancel()
        hintTask = nil
        holdStartInstant = nil
        holdTargetSeconds = 0
        hasPassedMidpoint = false
        isHolding = false
        isCompleted = false
        storedProgress = 0
        showEarlyReleaseHint = false
        showAccessibleConfirm = false
        didCancelCurrentDrag = false
    }

    public func cancelTasks() {
        holdTask?.cancel()
        holdTask = nil
        hintTask?.cancel()
        hintTask = nil
        holdStartInstant = nil
        holdTargetSeconds = 0
        hasPassedMidpoint = false
        didCancelCurrentDrag = false
        if isHolding && !isCompleted {
            isHolding = false
            storedProgress = 0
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

    private var fillFraction: Double {
        if controller.isCompleted { return 1.0 }
        if controller.isActivelyTimingHold { return 1.0 }
        return controller.progress
    }

    private var activeInk: Color {
        if controller.isCompleted
            || controller.hasPassedMidpoint
            || (!controller.isActivelyTimingHold && controller.progress > 0.52)
        {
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
                .accessibilityAction {
                    performAccessibleConfirmAction()
                }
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
                        .frame(width: max(0, proxy.size.width * fillFraction))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .animation(
                            controller.isActivelyTimingHold
                                ? (reduceMotion ? .easeOut(duration: 0.14) : .linear(duration: effectiveDurationSeconds))
                                : ZDRMotion.snappy(reduceMotion: reduceMotion),
                            value: fillFraction
                        )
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
