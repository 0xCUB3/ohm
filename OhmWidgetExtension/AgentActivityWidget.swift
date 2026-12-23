import ActivityKit
import SwiftUI
import WidgetKit

@main
struct OhmWidgets: WidgetBundle {
    var body: some Widget { AgentActivityWidget() }
}

/// What the agents on the person's Macs do, on the Lock Screen, in StandBy and in the Dynamic Island: one of them by
/// name, how long it has been at it, and how many more there are. A tap opens its chat.
struct AgentActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentActivity.self) { context in
            AgentActivityBanner(state: context.state, isStale: context.isStale)
                .tint(Color("AccentColor"))
                .widgetURL(context.state.link)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    AgentActivityMark(state: state.lead.state).font(.title3).padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    AgentActivityTime(run: state.lead).font(.subheadline)
                        .padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 3) {
                        AgentActivityTitle(run: state.lead).font(.headline)
                        AgentActivityWords(state: state, isStale: context.isStale)
                        AgentActivityAnswers(run: state.lead).padding(.top, 7)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .tint(Color("AccentColor"))
                }
            } compactLeading: {
                AgentActivityMark(state: state.lead.state)
            } compactTrailing: {
                if state.others > 0 {
                    Text(state.others + 1, format: .number).monospacedDigit()
                } else {
                    AgentActivityTime(run: state.lead).frame(maxWidth: 44)
                }
            } minimal: {
                AgentActivityMark(state: state.lead.state)
            }
            .widgetURL(state.link)
        }
    }
}

private struct AgentActivityBanner: View {
    // MARK: - Variables

    let state: AgentActivity.ContentState
    let isStale: Bool

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                AgentActivityMark(state: state.lead.state).frame(width: 22)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline) {
                        AgentActivityTitle(run: state.lead).frame(maxWidth: .infinity, alignment: .leading)
                        AgentActivityTime(run: state.lead).font(.subheadline)
                    }
                    .font(.headline)
                    AgentActivityWords(state: state, isStale: isStale)
                }
            }
            AgentActivityAnswers(run: state.lead)
        }
        .padding(16)
    }
}

/// How the run is, in the symbols and colors the chat list uses.
private struct AgentActivityMark: View {
    let state: AgentRun.State

    var body: some View {
        switch state {
        case .running: Image(systemName: "sparkles").foregroundStyle(Color("AccentColor")).accessibilityLabel("Working")
        case .needsYou:
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange).accessibilityLabel("Needs input")
        case .finished:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color("AccentColor")).accessibilityLabel("Done")
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).accessibilityLabel("Failed")
        case .unreachable: Image(systemName: "wifi.slash").foregroundStyle(.secondary).accessibilityLabel("Offline")
        }
    }
}

private struct AgentActivityTitle: View {
    let run: AgentRun

    var body: some View {
        Text(verbatim: run.title.isEmpty ? String(localized: "Ask") : run.title).lineLimit(1)
    }
}

/// How long the run has been at it, which counts on by itself, or how long it took.
private struct AgentActivityTime: View {
    let run: AgentRun

    var body: some View {
        Group {
            switch run.state {
            case .running, .needsYou, .unreachable:
                Text(timerInterval: run.startedAt...Date.distantFuture, countsDown: false)
            case .finished, .failed:
                Text(
                    Duration.seconds(run.changedAt.timeIntervalSince(run.startedAt)),
                    format: .time(pattern: .minuteSecond))
            }
        }
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
        // A running time would otherwise take all the room an hours-long one could need.
        .frame(maxWidth: 72, alignment: .trailing)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

/// What the agent does now, asks or came to. Once that is too old to call now, it says only what is still sure.
private struct AgentActivityWords: View {
    // MARK: - Variables

    let state: AgentActivity.ContentState
    let isStale: Bool

    private var words: String {
        switch state.lead.state {
        case .running where isStale || state.lead.words.isEmpty: String(localized: "Working")
        case .unreachable: String(localized: "\(state.lead.macName) is offline")
        case .needsYou where state.lead.words.isEmpty: String(localized: "Needs your answer to go on.")
        case .finished where state.lead.words.isEmpty: String(localized: "Done")
        case .failed where state.lead.words.isEmpty: String(localized: "Couldn’t finish.")
        default: state.lead.words
        }
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: words).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            if isStale || state.namesMac || state.others > 0 {
                HStack(spacing: 8) {
                    if state.namesMac, state.lead.state != .unreachable { Text(verbatim: state.lead.macName) }
                    if state.others > 0 { Text("^[\(state.others) more agent](inflect: true)") }
                    if isStale { Text("As of \(state.updatedAt, style: .time)") }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
    }
}

/// A yes or no, for a question that takes one. Every other question is a tap away in its chat.
private struct AgentActivityAnswers: View {
    let run: AgentRun

    var body: some View {
        if run.state == .needsYou, run.question?.takesYesOrNo == true {
            HStack(spacing: 10) {
                Button(intent: AgentAnswerIntent(run, isAllowed: false)) {
                    Text("Don’t Allow").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.primary)
                Button(intent: AgentAnswerIntent(run, isAllowed: true)) {
                    Text("Allow").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            .font(.subheadline.weight(.semibold))
        }
    }
}
