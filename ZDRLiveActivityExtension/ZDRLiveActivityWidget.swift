import ActivityKit
import SwiftUI
import WidgetKit
import ZDRProtocol

/// Lock Screen, StandBy, and Dynamic Island presentation for active background ZDR.sh work.
///
/// Privacy invariant: reads strictly generic phase, target category, status verb, timer,
/// route, and task count from `ZDRAgentActivityAttributes.ContentState`. Never renders
/// prompts, replies, emails, hostnames, file paths, or shell commands.
struct ZDRLiveActivityWidget: Widget {
    // ZDR.sh Obsidian brand palette
    private static let obsidianBackground = Color(red: 0.043, green: 0.043, blue: 0.055)
    private static let violetAccent = Color(red: 0.56, green: 0.42, blue: 0.96)
    private static let emeraldAccent = Color(red: 0.22, green: 0.80, blue: 0.54)
    private static let amberAccent = Color(red: 0.96, green: 0.68, blue: 0.22)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ZDRAgentActivityAttributes.self) { context in
            lockScreenBanner(state: context.state)
                .activityBackgroundTint(Self.obsidianBackground.opacity(0.92))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(context.state.route.deepLinkURL)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 2) {
                        brandWordmark(font: .caption.weight(.semibold))
                        Text(state.targetLabel)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.66))
                            .lineLimit(1)
                    }
                    .padding(.leading, 4)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    expandedTrailingBadge(for: state)
                        .padding(.trailing, 4)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: state.phase.systemImage)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Self.accentColor(for: state.phase))
                                .accessibilityHidden(true)

                            Text(state.statusVerb)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.white)
                                .lineLimit(1)

                            if state.activeTaskCount > 1 {
                                extraTaskCountBadge(additionalCount: state.activeTaskCount - 1)
                            }

                            Spacer(minLength: 8)

                            Text("Zero retention")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.55))
                                .lineLimit(1)
                        }

                        progressRail(for: state.phase)
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
                }
            } compactLeading: {
                Image(systemName: state.phase.systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Self.compactLeadingColor(for: state.phase))
                    .accessibilityLabel(Text(state.statusVerb))
            } compactTrailing: {
                if let badge = state.phase.compactTrailingBadge {
                    Text(badge)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Self.accentColor(for: state.phase))
                        .lineLimit(1)
                } else {
                    Text(state.startedAt, style: .timer)
                        .monospacedDigit()
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.92))
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 44, alignment: .trailing)
                }
            } minimal: {
                Image(systemName: state.phase.systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Self.accentColor(for: state.phase))
                    .accessibilityLabel(Text(state.statusVerb))
            }
            .keylineTint(Self.accentColor(for: state.phase))
            .widgetURL(state.route.deepLinkURL)
        }
    }

    // MARK: - Lock Screen / StandBy Banner

    private func lockScreenBanner(state: ZDRAgentActivityAttributes.ContentState) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 6) {
                brandWordmark(font: .subheadline.weight(.semibold))

                Text("·")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.42))
                    .accessibilityHidden(true)

                Text(state.targetLabel)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.76))
                    .lineLimit(1)

                Spacer(minLength: 8)

                lockScreenTrailingIndicator(for: state)
            }

            HStack(alignment: .center, spacing: 6) {
                Image(systemName: state.phase.systemImage)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Self.accentColor(for: state.phase))
                    .accessibilityHidden(true)

                Text(state.statusVerb)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                if state.activeTaskCount > 1 {
                    extraTaskCountBadge(additionalCount: state.activeTaskCount - 1, suffix: " more")
                }

                Spacer(minLength: 8)

                Text("Zero retention")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.54))
                    .lineLimit(1)
            }

            progressRail(for: state.phase)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Shared Components

    private func brandWordmark(font: Font) -> some View {
        Text("ZDR\(Text(".").foregroundStyle(Self.violetAccent))sh")
            .font(font)
            .foregroundStyle(.white)
            .lineLimit(1)
    }

    @ViewBuilder
    private func lockScreenTrailingIndicator(for state: ZDRAgentActivityAttributes.ContentState) -> some View {
        if Self.showsLiveTimer(for: state.phase) {
            Text(state.startedAt, style: .timer)
                .monospacedDigit()
                .font(.footnote.weight(.medium))
                .foregroundStyle(.white.opacity(0.88))
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 68, alignment: .trailing)
        } else {
            semanticPill(
                title: state.phase.compactTrailingBadge ?? state.statusVerb,
                color: Self.accentColor(for: state.phase)
            )
        }
    }

    @ViewBuilder
    private func expandedTrailingBadge(for state: ZDRAgentActivityAttributes.ContentState) -> some View {
        if Self.showsLiveTimer(for: state.phase) {
            Text(state.startedAt, style: .timer)
                .monospacedDigit()
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.92))
                .multilineTextAlignment(.trailing)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.white.opacity(0.10), in: Capsule())
                .frame(maxWidth: 74, alignment: .trailing)
        } else {
            semanticPill(
                title: Self.expandedTrailingLabel(for: state.phase),
                color: Self.accentColor(for: state.phase)
            )
        }
    }

    private func semanticPill(title: String, color: Color) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.16), in: Capsule())
    }

    private func extraTaskCountBadge(additionalCount: Int, suffix: String = "") -> some View {
        Text("+\(additionalCount)\(suffix)")
            .font(.caption2.weight(.medium))
            .foregroundStyle(.white.opacity(0.78))
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.white.opacity(0.12), in: Capsule())
    }

    private func progressRail(for phase: ZDRLiveActivityPhase) -> some View {
        let color = Self.railColor(for: phase)
        let fillFraction = Self.railFillFraction(for: phase)
        return GeometryReader { proxy in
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

    // MARK: - Semantic Styling Helpers

    private static func showsLiveTimer(for phase: ZDRLiveActivityPhase) -> Bool {
        phase.isActiveWork && phase != .waitingApproval
    }

    private static func expandedTrailingLabel(for phase: ZDRLiveActivityPhase) -> String {
        switch phase {
        case .waitingApproval:
            return "Review"
        case .completed:
            return "Done"
        case .failed:
            return "Alert"
        case .thinking, .runningTools, .streaming, .generatingImage, .agentWorking:
            return phase.defaultStatusVerb
        }
    }

    private static func accentColor(for phase: ZDRLiveActivityPhase) -> Color {
        switch phase {
        case .completed:
            return emeraldAccent
        case .waitingApproval, .failed:
            return amberAccent
        case .thinking, .runningTools, .streaming, .generatingImage, .agentWorking:
            return violetAccent
        }
    }

    private static func compactLeadingColor(for phase: ZDRLiveActivityPhase) -> Color {
        switch phase {
        case .completed:
            return emeraldAccent
        case .waitingApproval, .failed:
            return amberAccent
        case .thinking, .runningTools, .streaming, .generatingImage, .agentWorking:
            return violetAccent
        }
    }

    private static func railColor(for phase: ZDRLiveActivityPhase) -> Color {
        switch phase {
        case .completed:
            return emeraldAccent
        case .waitingApproval, .failed:
            return amberAccent
        case .thinking, .runningTools, .streaming, .generatingImage, .agentWorking:
            return violetAccent.opacity(0.92)
        }
    }

    private static func railFillFraction(for phase: ZDRLiveActivityPhase) -> CGFloat {
        switch phase {
        case .thinking:
            return 0.34
        case .runningTools:
            return 0.56
        case .agentWorking:
            return 0.58
        case .generatingImage:
            return 0.64
        case .streaming:
            return 0.78
        case .waitingApproval:
            return 0.72
        case .completed:
            return 1.0
        case .failed:
            return 1.0
        }
    }
}
