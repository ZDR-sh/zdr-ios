import SwiftUI

// MARK: - Liquid Glass Floating Chrome Modifier

/// Applies authentic iOS 26+ Liquid Glass strictly to Layer 2 floating chrome
/// (top bar pills, floating composer capsules, scroll-to-bottom buttons, and
/// floating action controls). Never apply to Layer 1 reading content.
///
/// Automatically degrades to a solid, high-contrast elevated surface when
/// Reduce Transparency or Increase Contrast is active.
public struct ZDRGlassChromeModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let tint: Color?
    let interactive: Bool
    let borderColor: Color?

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale

    public init(
        shape: S,
        tint: Color? = nil,
        interactive: Bool = false,
        borderColor: Color? = nil
    ) {
        self.shape = shape
        self.tint = tint
        self.interactive = interactive
        self.borderColor = borderColor
    }

    public func body(content: Content) -> some View {
        if reduceTransparency || contrast == .increased {
            content
                .background(ZDRColor.surfaceElevated, in: shape)
                .overlay(
                    shape.strokeBorder(borderColor ?? ZDRColor.hairlineStrong, lineWidth: 1.0)
                )
        } else {
            let base: Glass = interactive ? .regular.interactive() : .regular
            let styled: Glass = tint.map { base.tint($0) } ?? base
            let strokeWidth: CGFloat = 1.0 / max(displayScale, 1.0)
            content
                .glassEffect(styled, in: shape)
                .overlay {
                    if let borderColor {
                        shape.strokeBorder(borderColor, lineWidth: strokeWidth)
                    }
                }
        }
    }
}

public extension View {
    /// Wraps floating navigation or control chrome in iOS 26+ Liquid Glass with
    /// automatic Reduce Transparency and Increase Contrast fallbacks.
    func zdrGlassChrome<S: InsettableShape>(
        in shape: S = Capsule(),
        tint: Color? = nil,
        interactive: Bool = false,
        borderColor: Color? = nil
    ) -> some View {
        modifier(
            ZDRGlassChromeModifier(
                shape: shape,
                tint: tint,
                interactive: interactive,
                borderColor: borderColor
            )
        )
    }

    /// Feathers scrolling Layer 1 content cleanly beneath floating Liquid Glass bars.
    func zdrSoftScrollEdge() -> some View {
        self.scrollEdgeEffectStyle(.soft, for: .vertical)
    }

    /// Respects Reduce Motion when applying a Liquid Glass container transition.
    func zdrGlassTransition(
        _ transition: GlassEffectTransition,
        reduceMotion: Bool
    ) -> some View {
        self.glassEffectTransition(reduceMotion ? .identity : transition)
    }
}

// MARK: - Concentric Geometry

/// Concentric shape honoring iOS 26 nested container corner geometry.
public struct ZDRConcentricShape: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        ConcentricRectangle(corners: .concentric, isUniform: true).path(in: rect)
    }
}

// MARK: - Native Glass Button Styles

public extension View {
    /// Secondary tactile Liquid Glass action (e.g. Deny, Cancel, Enter code manually).
    @ViewBuilder
    func zdrSecondaryGlassButton() -> some View {
        self.buttonStyle(.glass)
            .foregroundStyle(ZDRColor.inkPrimary)
    }

    /// Primary monochrome inverted Liquid Glass action (e.g. Allow once, Confirm and pair).
    @ViewBuilder
    func zdrPrimaryGlassButton() -> some View {
        self.buttonStyle(.glassProminent)
            .tint(ZDRColor.primaryActionFill)
            .foregroundStyle(ZDRColor.primaryActionInk)
    }
}

// MARK: - ZDR.sh Brand Wordmark

public enum ZDRWordmarkSize: Sendable {
    case large
    case regular
    case compact
}

/// Official lowercase `zdr.sh` typographic wordmark aligned with zdr-desktop and zdr-cli.
/// Uses surgical violet strictly on the period; zero decorative glyphs or gradients.
public struct ZDRWordmark: View {
    private let size: ZDRWordmarkSize
    private let forceDarkPalette: Bool

    public init(size: ZDRWordmarkSize = .regular, forceDarkPalette: Bool = false) {
        self.size = size
        self.forceDarkPalette = forceDarkPalette
    }

    private var font: Font {
        switch size {
        case .large: return ZDRTypography.wordmarkLarge
        case .regular: return ZDRTypography.wordmark
        case .compact: return ZDRTypography.wordmarkCompact
        }
    }

    private var tracking: CGFloat {
        switch size {
        case .large: return -0.9
        case .regular: return -0.6
        case .compact: return -0.4
        }
    }

    public var body: some View {
        let primary = forceDarkPalette
            ? Color(red: 237.0 / 255.0, green: 234.0 / 255.0, blue: 228.0 / 255.0)
            : ZDRColor.inkPrimary
        let secondary = forceDarkPalette
            ? Color(red: 179.0 / 255.0, green: 176.0 / 255.0, blue: 170.0 / 255.0)
            : ZDRColor.inkSecondary
        let period = forceDarkPalette
            ? Color(red: 201.0 / 255.0, green: 160.0 / 255.0, blue: 255.0 / 255.0)
            : ZDRColor.brandAccentText

        HStack(spacing: 0) {
            Text("zdr")
                .foregroundStyle(primary)
            Text(".")
                .foregroundStyle(period)
            Text("sh")
                .foregroundStyle(secondary)
        }
        .font(font)
        .tracking(tracking)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("zdr.sh"))
    }
}

// MARK: - App Switcher Privacy Veil

/// Opaque deep-obsidian cover presented whenever `scenePhase != .active` so
/// transcripts, commands, and diffs never leak into iOS app-switcher snapshots.
public struct ZDRPrivacyVeil: View {
    public init() {}

    public var body: some View {
        ZStack {
            ZDRColor.privacyObsidian
                .ignoresSafeArea()

            VStack(spacing: ZDRSpacing.xs) {
                ZDRWordmark(size: .regular, forceDarkPalette: true)
                Text("Private session")
                    .font(ZDRTypography.metadata)
                    .foregroundStyle(
                        Color(red: 179.0 / 255.0, green: 176.0 / 255.0, blue: 170.0 / 255.0)
                    )
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("zdr.sh private session hidden"))
    }
}
