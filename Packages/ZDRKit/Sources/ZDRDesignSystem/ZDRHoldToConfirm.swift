import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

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
    public let onComplete: @MainActor () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @State private var isHolding = false
    @State private var progress: Double = 0
    @State private var isCompleted = false
    @State private var showEarlyReleaseHint = false
    @State private var holdTask: Task<Void, Never>?
    @State private var hintTask: Task<Void, Never>?
    @State private var showAccessibleConfirm = false

    @State private var pressTickCount = 0
    @State private var milestoneTickCount = 0
    @State private var successTickCount = 0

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
        self.onComplete = onComplete
    }

    private var effectiveDurationSeconds: Double {
        let totalMs = holdDurationMs > 0 ? holdDurationMs + clockHeadroomMs : 0
        return Double(totalMs) / 1000.0
    }

    private var fillTint: Color {
        isDestructive ? ZDRColor.danger : ZDRColor.primaryActionFill
    }

    private var activeInk: Color {
        if isCompleted || progress > 0.52 {
            return isDestructive ? Color.white : ZDRColor.primaryActionInk
        }
        return isDestructive ? ZDRColor.dangerText : ZDRColor.inkPrimary
    }

    private var currentLabel: String {
        if isCompleted { return completedTitle }
        if isHolding { return holdingTitle }
        return title
    }

    public var body: some View {
        VStack(spacing: ZDRSpacing.xxs) {
            capsuleBody
                .contentShape(Capsule())
                .scaleEffect(isHolding && !reduceMotion ? 0.985 : 1.0)
                .animation(ZDRMotion.snappy(reduceMotion: reduceMotion), value: isHolding)
                .gesture(holdGesture, isEnabled: !isDisabled && !isCompleted && !voiceOverEnabled)
                .onTapGesture {
                    guard !isDisabled, !isCompleted else { return }
                    if voiceOverEnabled || holdDurationMs == 0 {
                        if holdDurationMs == 0 {
                            commitImmediately()
                        } else {
                            showAccessibleConfirm = true
                        }
                    } else {
                        triggerEarlyReleaseHint()
                    }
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
                    guard !isDisabled, !isCompleted else { return }
                    showAccessibleConfirm = true
                }
                .confirmationDialog(
                    title,
                    isPresented: $showAccessibleConfirm,
                    titleVisibility: .visible
                ) {
                    Button(
                        isDestructive ? "Confirm destructive action" : "Confirm",
                        role: isDestructive ? .destructive : nil
                    ) {
                        runAccessibleDelayedCommit()
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This action requires deliberate confirmation before running.")
                }

            if showEarlyReleaseHint && !isCompleted {
                Text("Keep holding to confirm")
                    .font(ZDRTypography.micro)
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .transition(.opacity)
            }
        }
        .opacity(isDisabled ? 0.45 : 1.0)
        .sensoryFeedback(trigger: pressTickCount) {
            hapticsEnabled ? .impact(weight: .light, intensity: 0.65) : nil
        }
        .sensoryFeedback(trigger: milestoneTickCount) {
            hapticsEnabled ? .impact(flexibility: .rigid, intensity: 0.45) : nil
        }
        .sensoryFeedback(trigger: successTickCount) {
            hapticsEnabled ? .success : nil
        }
        .onChange(of: resetTrigger) { _, _ in
            holdTask?.cancel()
            holdTask = nil
            isHolding = false
            isCompleted = false
            progress = 0
            showEarlyReleaseHint = false
        }
        .onDisappear {
            holdTask?.cancel()
            hintTask?.cancel()
        }
    }

    private var capsuleBody: some View {
        HStack(spacing: ZDRSpacing.xs) {
            if isCompleted {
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

            if holdDurationMs > 0 && !isCompleted {
                let remaining = max(0, effectiveDurationSeconds * (1.0 - progress))
                Text(String(format: "%.1fs", remaining))
                    .font(ZDRTypography.micro.monospacedDigit())
                    .opacity(isHolding ? 0.96 : 0.86)
            }
        }
        .foregroundStyle(activeInk)
        .padding(.horizontal, ZDRSpacing.md)
        .frame(maxWidth: .infinity, minHeight: 52)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            GeometryReader { proxy in
                Rectangle()
                    .fill(isCompleted ? (isDestructive ? ZDRColor.danger : ZDRColor.positive) : fillTint)
                    .frame(width: max(0, proxy.size.width * progress))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .clipShape(Capsule())
            .allowsHitTesting(false)
        }
        .zdrGlassChrome(
            in: Capsule(),
            tint: isDestructive ? ZDRColor.dangerTint : nil,
            interactive: !isDisabled && !isCompleted,
            borderColor: isDestructive ? ZDRColor.danger.opacity(reduceTransparency ? 0.9 : 0.45) : nil
        )
    }

    private var holdGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard !isDisabled, !isCompleted else { return }
                let movedFar = hypot(value.translation.width, value.translation.height) > 52
                if movedFar {
                    cancelHold(showHint: false)
                    return
                }
                if !isHolding {
                    startHold()
                }
            }
            .onEnded { _ in
                guard !isCompleted else { return }
                if isHolding {
                    cancelHold(showHint: progress > 0.08 && progress < 1.0)
                }
            }
    }

    private func startHold() {
        guard !isHolding, !isCompleted else { return }
        if holdDurationMs == 0 {
            commitImmediately()
            return
        }

        isHolding = true
        showEarlyReleaseHint = false
        hintTask?.cancel()
        pressTickCount += 1

        let targetSeconds = effectiveDurationSeconds
        holdTask?.cancel()
        holdTask = Task { @MainActor in
            let clock = ContinuousClock()
            let start = clock.now
            var hit33 = false
            var hit66 = false

            while !Task.isCancelled {
                let elapsed = start.duration(to: clock.now)
                let seconds = Double(elapsed.components.seconds)
                    + Double(elapsed.components.attoseconds) / 1e18
                let fraction = min(max(seconds / targetSeconds, 0), 1)
                progress = fraction

                if !hit33 && fraction >= 0.33 {
                    hit33 = true
                    milestoneTickCount += 1
                }
                if !hit66 && fraction >= 0.66 {
                    hit66 = true
                    milestoneTickCount += 1
                }

                if fraction >= 1.0 {
                    finishHold()
                    return
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private func cancelHold(showHint: Bool) {
        holdTask?.cancel()
        holdTask = nil
        isHolding = false
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            progress = 0
        }
        if showHint {
            triggerEarlyReleaseHint()
        }
    }

    private func triggerEarlyReleaseHint() {
        hintTask?.cancel()
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            showEarlyReleaseHint = true
        }
        hintTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                showEarlyReleaseHint = false
            }
        }
    }

    private func finishHold() {
        holdTask = nil
        isHolding = false
        withAnimation(ZDRMotion.morph(reduceMotion: reduceMotion)) {
            progress = 1.0
            isCompleted = true
        }
        successTickCount += 1
        onComplete()
    }

    private func commitImmediately() {
        withAnimation(ZDRMotion.morph(reduceMotion: reduceMotion)) {
            progress = 1.0
            isCompleted = true
        }
        successTickCount += 1
        onComplete()
    }

    private func runAccessibleDelayedCommit() {
        guard !isCompleted else { return }
        let targetSeconds = effectiveDurationSeconds
        guard targetSeconds > 0 else {
            commitImmediately()
            return
        }
        isHolding = true
        holdTask?.cancel()
        holdTask = Task { @MainActor in
            let clock = ContinuousClock()
            let start = clock.now
            while !Task.isCancelled {
                let elapsed = start.duration(to: clock.now)
                let seconds = Double(elapsed.components.seconds)
                    + Double(elapsed.components.attoseconds) / 1e18
                progress = min(max(seconds / targetSeconds, 0), 1)
                if progress >= 1.0 {
                    finishHold()
                    return
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
    }
}
