import ActivityKit
import SwiftUI
import WidgetKit
import ZDRProtocol

/// Lock Screen, StandBy, and Dynamic Island presentation for active background ZDR.sh work.
///
/// Privacy invariant: reads strictly generic phase, target category, status verb, timer,
/// route, and task count from `ZDRAgentActivityAttributes.ContentState`.
struct ZDRLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ZDRAgentActivityAttributes.self) { context in
            ZDRLiveActivityLockScreenBanner(state: context.state)
                .activityBackgroundTint(ZDRLiveActivityPalette.obsidianBackground.opacity(0.92))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(context.state.route.deepLinkURL)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ZDRLiveActivityExpandedLeading(state: state)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    ZDRLiveActivityExpandedTrailing(state: state)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    ZDRLiveActivityExpandedBottom(state: state)
                }
            } compactLeading: {
                ZDRLiveActivityCompactLeading(state: state)
            } compactTrailing: {
                ZDRLiveActivityCompactTrailing(state: state)
            } minimal: {
                ZDRLiveActivityMinimal(state: state)
            }
            .keylineTint(ZDRLiveActivityPalette.accentColor(for: state.phase))
            .widgetURL(state.route.deepLinkURL)
        }
    }
}
