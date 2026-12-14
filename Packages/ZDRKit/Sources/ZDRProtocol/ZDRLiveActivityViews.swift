#if canImport(SwiftUI)
import SwiftUI

// MARK: - Live Activity Shared Palette & Views

/// Obsidian brand palette shared by the Lock Screen, StandBy, and Dynamic Island surfaces.
public enum ZDRLiveActivityPalette {
    public static let obsidianBackground = Color(red: 0.043, green: 0.043, blue: 0.055)
    public static let violetAccent = Color(red: 0.56, green: 0.42, blue: 0.96)
    public static let emeraldAccent = Color(red: 0.22, green: 0.80, blue: 0.54)
    public static let amberAccent = Color(red: 0.96, green: 0.68, blue: 0.22)

    public static func accentColor(for phase: ZDRLiveActivityPhase) -> Color {
        switch ZDRLiveActivityPresentationSpec.accentTone(for: phase) {
        case .emerald:
            return emeraldAccent
        case .amber:
            return amberAccent
        case .violet:
            return violetAccent
        }
    }

    public static func railColor(for phase: ZDRLiveActivityPhase) -> Color {
        switch ZDRLiveActivityPresentationSpec.accentTone(for: phase) {
        case .emerald:
            return emeraldAccent
        case .amber:
            return amberAccent
        case .violet:
            return violetAccent.opacity(0.92)
        }
    }
}

/// Lock Screen and StandBy banner for active ZDR.sh background work.
/// Reads strictly generic phase, target category, status verb, timer, and task count.
public struct ZDRLiveActivityLockScreenBanner: View {
    public let state: ZDRAgentActivityAttributes.ContentState

    public init(state: ZDRAgentActivityAttributes.ContentState) {
        self.state = state
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 6) {
                ZDRLiveActivityWordmark(font: .subheadline.weight(.semibold))

                Text("·")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.42))
                    .accessibilityHidden(true)

                Text(state.targetLabel)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.76))
                    .lineLimit(1)

                Spacer(minLength: 8)

                trailingIndicator
            }

            HStack(alignment: .center, spacing: 6) {
                Image(systemName: state.phase.systemImage)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(ZDRLiveActivityPalette.accentColor(for: state.phase))
                    .accessibilityHidden(true)

                Text(state.statusVerb)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                if let extraText = ZDRLiveActivityPresentationSpec.extraTaskBadgeText(
                    activeTaskCount: state.activeTaskCount,
                    suffix: " more"
                ) {
                    ZDRLiveActivityExtraTaskBadge(text: extraText)
                }

                Spacer(minLength: 8)

                Text("Zero retention")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.54))
                    .lineLimit(1)
            }

            ZDRLiveActivityProgressRail(phase: state.phase)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var trailingIndicator: some View {
        if ZDRLiveActivityPresentationSpec.showsLiveTimer(for: state.phase) {
            Text(state.startedAt, style: .timer)
                .monospacedDigit()
                .font(.footnote.weight(.medium))
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: ZDRLiveActivityPresentationSpec.lockScreenTimerMaxWidth, alignment: .trailing)
        } else {
            ZDRLiveActivitySemanticPill(
                title: ZDRLiveActivityPresentationSpec.expandedTrailingLabel(for: state.phase),
                color: ZDRLiveActivityPalette.accentColor(for: state.phase)
            )
        }
    }
}

public struct ZDRLiveActivityExpandedLeading: View {
    public let state: ZDRAgentActivityAttributes.ContentState

    public init(state: ZDRAgentActivityAttributes.ContentState) {
        self.state = state
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ZDRLiveActivityWordmark(font: .caption.weight(.semibold))
            Text(state.targetLabel)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.66))
                .lineLimit(1)
        }
        .padding(.leading, 4)
    }
}

public struct ZDRLiveActivityExpandedTrailing: View {
    public let state: ZDRAgentActivityAttributes.ContentState

    public init(state: ZDRAgentActivityAttributes.ContentState) {
        self.state = state
    }

    public var body: some View {
        Group {
            if ZDRLiveActivityPresentationSpec.showsLiveTimer(for: state.phase) {
                Text(state.startedAt, style: .timer)
                    .monospacedDigit()
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: ZDRLiveActivityPresentationSpec.expandedTimerMaxWidth, alignment: .trailing)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.white.opacity(0.10), in: Capsule())
            } else {
                ZDRLiveActivitySemanticPill(
                    title: ZDRLiveActivityPresentationSpec.expandedTrailingLabel(for: state.phase),
                    color: ZDRLiveActivityPalette.accentColor(for: state.phase)
                )
            }
        }
        .padding(.trailing, 4)
    }
}

public struct ZDRLiveActivityExpandedBottom: View {
    public let state: ZDRAgentActivityAttributes.ContentState

    public init(state: ZDRAgentActivityAttributes.ContentState) {
        self.state = state
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: state.phase.systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ZDRLiveActivityPalette.accentColor(for: state.phase))
                    .accessibilityHidden(true)

                Text(state.statusVerb)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                if let extraText = ZDRLiveActivityPresentationSpec.extraTaskBadgeText(
                    activeTaskCount: state.activeTaskCount
                ) {
                    ZDRLiveActivityExtraTaskBadge(text: extraText)
                }

                Spacer(minLength: 8)

                Text("Zero retention")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }

            ZDRLiveActivityProgressRail(phase: state.phase)
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }
}

public struct ZDRLiveActivityCompactLeading: View {
    public let state: ZDRAgentActivityAttributes.ContentState

    public init(state: ZDRAgentActivityAttributes.ContentState) {
        self.state = state
    }

    public var body: some View {
        Image(systemName: state.phase.systemImage)
            .font(.caption.weight(.semibold))
            .foregroundStyle(ZDRLiveActivityPalette.accentColor(for: state.phase))
            .accessibilityLabel(Text(state.statusVerb))
    }
}

public struct ZDRLiveActivityCompactTrailing: View {
    public let state: ZDRAgentActivityAttributes.ContentState

    public init(state: ZDRAgentActivityAttributes.ContentState) {
        self.state = state
    }

    public var body: some View {
        if let badge = state.phase.compactTrailingBadge {
            Text(badge)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(ZDRLiveActivityPalette.accentColor(for: state.phase))
                .lineLimit(1)
        } else {
            Text(state.startedAt, style: .timer)
                .monospacedDigit()
                .font(.caption2.weight(.medium))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: ZDRLiveActivityPresentationSpec.compactTimerMaxWidth, alignment: .trailing)
        }
    }
}

public struct ZDRLiveActivityMinimal: View {
    public let state: ZDRAgentActivityAttributes.ContentState

    public init(state: ZDRAgentActivityAttributes.ContentState) {
        self.state = state
    }

    public var body: some View {
        Image(systemName: state.phase.systemImage)
            .font(.caption.weight(.semibold))
            .foregroundStyle(ZDRLiveActivityPalette.accentColor(for: state.phase))
            .accessibilityLabel(Text(state.statusVerb))
    }
}

public struct ZDRLiveActivityWordmark: View {
    public let font: Font

    public init(font: Font) {
        self.font = font
    }

    public var body: some View {
        Text("ZDR\(Text(".").foregroundStyle(ZDRLiveActivityPalette.violetAccent))sh")
            .font(font)
            .foregroundStyle(.white)
            .lineLimit(1)
    }
}

public struct ZDRLiveActivitySemanticPill: View {
    public let title: String
    public let color: Color

    public init(title: String, color: Color) {
        self.title = title
        self.color = color
    }

    public var body: some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.16), in: Capsule())
    }
}

public struct ZDRLiveActivityExtraTaskBadge: View {
    public let text: String

    public init(text: String) {
        self.text = text
    }

    public var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.white.opacity(0.78))
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.white.opacity(0.12), in: Capsule())
    }
}

public struct ZDRLiveActivityProgressRail: View {
    public let phase: ZDRLiveActivityPhase

    public init(phase: ZDRLiveActivityPhase) {
        self.phase = phase
    }

    public var body: some View {
        let color = ZDRLiveActivityPalette.railColor(for: phase)
        let fillFraction = CGFloat(ZDRLiveActivityPresentationSpec.railFillFraction(for: phase))
        GeometryReader { proxy in
            let width = max(0, proxy.size.width)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.12))
                Capsule()
                    .fill(color)
                    .frame(width: max(6, width * fillFraction))
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}
#endif
