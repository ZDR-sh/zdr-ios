import os
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Color Tokens

/// Semantic adaptive color tokens for ZDR.sh iOS.
///
/// Loads from the app Asset Catalog when present (supporting Any, Dark,
/// High Contrast Light, and High Contrast Dark variants) and provides an
/// exact dynamic fallback so SwiftUI previews and package tests never fail.
public enum ZDRColor: Sendable {
    // Surfaces
    public static let canvas = adaptive(
        "zdrCanvas",
        light: 0xF8F7F4, lightHC: 0xFFFFFF,
        dark: 0x08080B, darkHC: 0x000000
    )
    public static let rail = adaptive(
        "zdrRail",
        light: 0xF2F1EC, lightHC: 0xECEAE3,
        dark: 0x0B0C0F, darkHC: 0x050507
    )
    public static let surface = adaptive(
        "zdrSurface",
        light: 0xFFFFFF, lightHC: 0xFFFFFF,
        dark: 0x0F1013, darkHC: 0x121317
    )
    public static let surfaceElevated = adaptive(
        "zdrSurfaceElevated",
        light: 0xEAE8E1, lightHC: 0xDFDDD5,
        dark: 0x17181C, darkHC: 0x222328
    )
    public static let codeWell = adaptive(
        "zdrCodeWell",
        light: 0xF1F0EB, lightHC: 0xE8E6DF,
        dark: 0x060608, darkHC: 0x030304
    )

    // Ink
    public static let inkPrimary = adaptive(
        "zdrInkPrimary",
        light: 0x141416, lightHC: 0x000000,
        dark: 0xEDEAE4, darkHC: 0xFFFFFF
    )
    public static let inkSecondary = adaptive(
        "zdrInkSecondary",
        light: 0x575652, lightHC: 0x383734,
        dark: 0xB3B0AA, darkHC: 0xD1CEC8
    )
    public static let inkTertiary = adaptive(
        "zdrInkTertiary",
        light: 0x72706B, lightHC: 0x52504C,
        dark: 0x8A8882, darkHC: 0xACA9A2
    )

    // Hairlines
    public static let hairline = adaptive(
        "zdrHairline",
        light: 0xE2E0D8, lightHC: 0xB8B5AC,
        dark: 0x24252A, darkHC: 0x3D3E46
    )
    public static let hairlineStrong = adaptive(
        "zdrHairlineStrong",
        light: 0x87857E, lightHC: 0x5E5C56,
        dark: 0x6B6C76, darkHC: 0x8C8D98
    )

    // Monochrome inverted primary actions
    public static let primaryActionFill = adaptive(
        "zdrPrimaryActionFill",
        light: 0x141416, lightHC: 0x000000,
        dark: 0xEDEAE4, darkHC: 0xFFFFFF
    )
    public static let primaryActionInk = adaptive(
        "zdrPrimaryActionInk",
        light: 0xF8F7F4, lightHC: 0xFFFFFF,
        dark: 0x08080B, darkHC: 0x000000
    )

    // Emerald brand accent (canonical ZDR.sh wordmark `.sh`, focus ring, Plan-mode 1px cue)
    public static let brandAccent = adaptive(
        "zdrBrandAccent",
        light: 0x059669, lightHC: 0x047857,
        dark: 0x10B981, darkHC: 0x34D399
    )
    public static let brandAccentText = adaptive(
        "zdrBrandAccentText",
        light: 0x059669, lightHC: 0x047857,
        dark: 0x10B981, darkHC: 0x34D399
    )

    // Semantic statuses (always paired with SF Symbol + text, never color alone)
    public static let positive = adaptive(
        "zdrPositive",
        light: 0x16794B, lightHC: 0x0E603A,
        dark: 0x3DDC97, darkHC: 0x5EEAA9
    )
    public static let positiveTint = adaptive(
        "zdrPositiveTint",
        light: 0x16794B, lightAlpha: 0.10,
        lightHC: 0x16794B, lightHCAlpha: 0.18,
        dark: 0x3DDC97, darkAlpha: 0.12,
        darkHC: 0x3DDC97, darkHCAlpha: 0.18
    )
    public static let warning = adaptive(
        "zdrWarning",
        light: 0x9A6008, lightHC: 0x7A4B04,
        dark: 0xD8A968, darkHC: 0xEAC084
    )
    public static let warningTint = adaptive(
        "zdrWarningTint",
        light: 0x9A6008, lightAlpha: 0.10,
        lightHC: 0x9A6008, lightHCAlpha: 0.18,
        dark: 0xD8A968, darkAlpha: 0.13,
        darkHC: 0xD8A968, darkHCAlpha: 0.18
    )
    public static let danger = adaptive(
        "zdrDanger",
        light: 0xB83823, lightHC: 0x962816,
        dark: 0xD96C55, darkHC: 0xEC8671
    )
    public static let dangerText = adaptive(
        "zdrDangerText",
        light: 0x9E2B19, lightHC: 0x7E1F10,
        dark: 0xF0A28F, darkHC: 0xFFB8A8
    )
    public static let dangerTint = adaptive(
        "zdrDangerTint",
        light: 0xB83823, lightAlpha: 0.10,
        lightHC: 0xB83823, lightHCAlpha: 0.20,
        dark: 0xD96C55, darkAlpha: 0.14,
        darkHC: 0xD96C55, darkHCAlpha: 0.20
    )

    // Calm monochrome-first syntax highlighting tokens (zero neon rainbow slop)
    public static let codeKeyword = adaptive(
        "zdrCodeKeyword",
        light: 0x047857, lightHC: 0x065F46,
        dark: 0x34D399, darkHC: 0x6EE7B7
    )
    public static let codeString = adaptive(
        "zdrCodeString",
        light: 0x1D6F47, lightHC: 0x115233,
        dark: 0x7CC99C, darkHC: 0x9BE0B6
    )
    public static let codeNumber = adaptive(
        "zdrCodeNumber",
        light: 0x9A6008, lightHC: 0x7A4B04,
        dark: 0xD8A968, darkHC: 0xEAC084
    )
    public static let codeType = adaptive(
        "zdrCodeType",
        light: 0x1E5F74, lightHC: 0x104354,
        dark: 0x89C4D8, darkHC: 0xABDDF0
    )
    public static let codeAttribute = adaptive(
        "zdrCodeAttribute",
        light: 0x9D4432, lightHC: 0x7C2D1E,
        dark: 0xDFA08E, darkHC: 0xF0BFB0
    )
    public static let codeFunction = adaptive(
        "zdrCodeFunction",
        light: 0x2F528F, lightHC: 0x1D3A6D,
        dark: 0x9BB8E8, darkHC: 0xB8D0F5
    )
    public static let codeComment = inkTertiary

    /// Fixed deep obsidian surface used for app-switcher privacy redaction.
    public static let privacyObsidian = Color(red: 8.0 / 255.0, green: 8.0 / 255.0, blue: 11.0 / 255.0)

    private static func adaptive(
        _ assetName: String,
        light: UInt32, lightAlpha: CGFloat = 1.0,
        lightHC: UInt32, lightHCAlpha: CGFloat = 1.0,
        dark: UInt32, darkAlpha: CGFloat = 1.0,
        darkHC: UInt32, darkHCAlpha: CGFloat = 1.0
    ) -> Color {
        #if canImport(UIKit)
        if let assetColor = UIColor(named: assetName, in: .main, compatibleWith: nil) {
            return Color(uiColor: assetColor)
        }
        let dynamic = UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let isHighContrast = traits.accessibilityContrast == .high
            switch (isDark, isHighContrast) {
            case (false, false): return uiColor(hex: light, alpha: lightAlpha)
            case (false, true): return uiColor(hex: lightHC, alpha: lightHCAlpha)
            case (true, false): return uiColor(hex: dark, alpha: darkAlpha)
            case (true, true): return uiColor(hex: darkHC, alpha: darkHCAlpha)
            }
        }
        return Color(uiColor: dynamic)
        #else
        return Color(
            red: Double((dark >> 16) & 0xFF) / 255.0,
            green: Double((dark >> 8) & 0xFF) / 255.0,
            blue: Double(dark & 0xFF) / 255.0,
            opacity: Double(darkAlpha)
        )
        #endif
    }

    #if canImport(UIKit)
    private static func uiColor(hex: UInt32, alpha: CGFloat) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: alpha
        )
    }
    #endif
}

// MARK: - Spatial Grid & Corner Scale

/// Strict 4 pt micro / 8 pt macro spacing grid.
public enum ZDRSpacing: Sendable {
    public static let xxs: CGFloat = 4
    public static let xs: CGFloat = 8
    public static let sm: CGFloat = 12
    public static let md: CGFloat = 16
    public static let lg: CGFloat = 20
    public static let xl: CGFloat = 24
    public static let xxl: CGFloat = 32

    public static let screenMargin: CGFloat = 16
    public static let turnGap: CGFloat = 24
    public static let proseMaxWidth: CGFloat = 640
    public static let minTouchTarget: CGFloat = 44
}

/// Concentric corner radius scale matching iOS 26 geometry.
public enum ZDRRadius: Sendable {
    public static let chip: CGFloat = 10
    public static let tool: CGFloat = 14
    public static let card: CGFloat = 16
    public static let bubble: CGFloat = 18
    public static let sheetCard: CGFloat = 20
    public static let composer: CGFloat = 24
}

// MARK: - Critically Damped Motion Tokens

/// Quiet, critically damped springs (bounce = 0) with Reduce Motion substitutes.
public enum ZDRMotion: Sendable {
    private static let testAnimationFreezeState = OSAllocatedUnfairLock(initialState: false)

    /// When `true` (set by UI test harnesses such as `--qa-scene`), pauses all infinite
    /// `TimelineView`, `CADisplayLink`, and `.repeatForever` animations across `ZDRDesignSystem`.
    public static var isAnimationsDisabledForTesting: Bool {
        get { testAnimationFreezeState.withLock { $0 } }
        set { testAnimationFreezeState.withLock { $0 = newValue } }
    }

    /// Resolves effective Reduce Motion by combining the system accessibility preference
    /// with `isAnimationsDisabledForTesting`.
    public static func effectiveReduceMotion(_ systemReduceMotion: Bool) -> Bool {
        systemReduceMotion || isAnimationsDisabledForTesting
    }

    /// Presses, toggles, disclosure rows, chip dismissal.
    public static let snappy: Animation = .spring(duration: 0.26, bounce: 0.0)

    /// Height growth, scroll-to-bottom reveal, banner transitions.
    public static let smooth: Animation = .spring(duration: 0.40, bounce: 0.0)

    /// Liquid Glass container morphs and pill width adaptations.
    public static let morph: Animation = .spring(duration: 0.42, bounce: 0.0)

    /// Calm thinking dot opacity breath.
    public static let breathe: Animation = .easeInOut(duration: 1.4).repeatForever(autoreverses: true)

    public static func snappy(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.14) : snappy
    }

    public static func smooth(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.18) : smooth
    }

    public static func morph(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.16) : morph
    }
}

// MARK: - Dynamic Type Typography Tokens

/// Semantic SF Pro & SF Mono text styles. Maximum weight is `.semibold`.
public enum ZDRTypography: Sendable {
    public static let wordmarkLarge: Font = .largeTitle.weight(.semibold)
    public static let wordmark: Font = .title2.weight(.semibold)
    public static let wordmarkCompact: Font = .headline.weight(.semibold)
    public static let sheetTitle: Font = .title3.weight(.semibold)
    public static let assistantHeading1: Font = .headline.weight(.semibold)
    public static let assistantHeading2: Font = .subheadline.weight(.semibold)
    public static let prose: Font = .body
    public static let userMessage: Font = .body
    public static let control: Font = .subheadline.weight(.medium)
    public static let listTitle: Font = .body.weight(.medium)
    public static let metadata: Font = .footnote
    public static let micro: Font = .caption2
    public static let inlineCode: Font = .callout.monospaced()
    public static let codeBlock: Font = .footnote.monospaced()
    public static let verificationCode: Font = .title2.weight(.semibold).monospaced()
}

// MARK: - Environment Keys & Hairline Modifiers

private struct ZDRHapticsEnabledKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

public extension EnvironmentValues {
    var zdrHapticsEnabled: Bool {
        get { self[ZDRHapticsEnabledKey.self] }
        set { self[ZDRHapticsEnabledKey.self] = newValue }
    }
}

/// Crisp 1-pixel hairline stroke that strengthens to 1 pt under Increase Contrast.
public struct ZDRHairlineBorderModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let color: Color
    let strongColor: Color

    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast

    public init(shape: S, color: Color = ZDRColor.hairline, strongColor: Color = ZDRColor.hairlineStrong) {
        self.shape = shape
        self.color = color
        self.strongColor = strongColor
    }

    public func body(content: Content) -> some View {
        let width: CGFloat = contrast == .increased ? 1.0 : (1.0 / max(displayScale, 1.0))
        content.overlay(
            shape.strokeBorder(contrast == .increased ? strongColor : color, lineWidth: width)
        )
    }
}

public extension View {
    func zdrHairlineBorder<S: InsettableShape>(
        in shape: S,
        color: Color = ZDRColor.hairline,
        strongColor: Color = ZDRColor.hairlineStrong
    ) -> some View {
        modifier(ZDRHairlineBorderModifier(shape: shape, color: color, strongColor: strongColor))
    }
}

/// True 1-pixel horizontal hairline divider (strengthens to 1 pt under Increase Contrast).
public struct ZDRHairlineDivider: View {
    private let leadingInset: CGFloat
    private let color: Color
    private let strongColor: Color

    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast

    public init(
        leadingInset: CGFloat = 0,
        color: Color = ZDRColor.hairline,
        strongColor: Color = ZDRColor.hairlineStrong
    ) {
        self.leadingInset = leadingInset
        self.color = color
        self.strongColor = strongColor
    }

    public var body: some View {
        let height: CGFloat = contrast == .increased ? 1.0 : (1.0 / max(displayScale, 1.0))
        Rectangle()
            .fill(contrast == .increased ? strongColor : color)
            .frame(height: height)
            .padding(.leading, leadingInset)
            .accessibilityHidden(true)
    }
}

// MARK: - Shared Transient Feedback State (Copy / Save Confirmation)

/// Reusable main-actor transient confirmation state (e.g. Copy -> Copied or Save -> Saved)
/// with automatic cancellation on rapid re-triggers or view disappearance.
@Observable
@MainActor
internal final class ZDRTransientFeedbackState {
    var isActive: Bool = false
    private var resetTask: Task<Void, Never>?

    init() {}

    func trigger(duration: TimeInterval = 1.5, action: (() -> Void)? = nil) {
        action?()
        isActive = true
        resetTask?.cancel()
        resetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0.01, duration)))
            guard !Task.isCancelled else { return }
            self?.isActive = false
            self?.resetTask = nil
        }
    }

    func cancel() {
        resetTask?.cancel()
        resetTask = nil
    }
}

// MARK: - Unified Haptics Modifier

public extension View {
    /// Emits `feedback` on `trigger` changes only when app haptics are enabled.
    func zdrSensoryFeedback<T: Equatable>(
        _ feedback: SensoryFeedback,
        trigger: T,
        enabled: Bool
    ) -> some View {
        sensoryFeedback(feedback, trigger: trigger) { _, _ in enabled }
    }
}
