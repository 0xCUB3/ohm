import ActivityKit
import SwiftUI
import WidgetKit

@main
struct OhmWidgets: WidgetBundle {
    var body: some Widget { AgentActivityWidget() }
}

/// What the agents on the person's Macs do, on the Lock Screen, in StandBy and in the Dynamic Island: one of them by
/// name, how long it has been at it, and the others below. A tap opens its chat.
struct AgentActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentActivity.self) { context in
            AgentActivityCard(state: context.state, isStale: context.isStale)
                .tint(Color("AccentColor"))
                .widgetURL(context.state.link)
        } dynamicIsland: { context in
            let state = context.state
            let phase = AgentActivityPhase.of(state.lead, isStale: context.isStale)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        AgentActivityMark(phase: phase).font(.title3)
                        if let place = state.lead.workspaceName {
                            Text(verbatim: place).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    AgentActivityTime(state: state, isStale: context.isStale)
                        .font(.subheadline)
                        .padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    AgentActivityDetail(state: state, isStale: context.isStale, isInIsland: true)
                        .padding(.horizontal, 6)
                        .tint(Color("AccentColor"))
                }
            } compactLeading: {
                AgentActivityMark(phase: phase)
            } compactTrailing: {
                AgentActivityCompactTrailing(state: state, isStale: context.isStale)
            } minimal: {
                AgentActivityMark(phase: phase)
            }
            .keylineTint(phase.tint)
            .widgetURL(state.link)
        }
        .supplementalActivityFamilies([.small])
    }
}
