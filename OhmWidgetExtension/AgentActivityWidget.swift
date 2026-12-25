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
                    HStack(spacing: 6) {
                        AgentActivityMark(state: state.lead.state).font(.title3)
                        if let workspace = state.lead.workspaceName, !workspace.isEmpty {
                            AgentActivityPill(text: workspace)
                        }
                    }
                    .padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    HStack(spacing: 6) {
                        if state.lead.state == .running, let steps = state.lead.stepCount, steps > 0 {
                            Text("^[\(steps) step](inflect: true)")
                                .font(.caption2.weight(.medium))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        AgentActivityTime(run: state.lead).font(.subheadline)
                    }
                    .padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        VStack(alignment: .leading, spacing: 2) {
                            AgentActivityTitle(run: state.lead).font(.headline)
                            AgentActivityWords(state: state, isStale: context.isStale, showsMetadata: false)
                        }
                        if let secondary = state.secondary {
                            AgentActivitySecondaryRow(secondary: secondary, moreCount: max(state.others - 1, 0))
                        }
                        AgentActivityActions(run: state.lead)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .tint(Color("AccentColor"))
                }
            } compactLeading: {
                AgentActivityMark(state: state.lead.state)
            } compactTrailing: {
                AgentActivityCompactTrailing(state: state)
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

    private var showsMetadataRow: Bool {
        !AgentActivityMetadata.parts(for: state, isStale: isStale).isEmpty || state.lead.state == .running
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                AgentActivityMark(state: state.lead.state).font(.title3).frame(width: 22).padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        AgentActivityTitle(run: state.lead).frame(maxWidth: .infinity, alignment: .leading)
                        AgentActivityTime(run: state.lead).font(.subheadline)
                    }
                    .font(.headline)
                    AgentActivityWords(state: state, isStale: isStale, showsMetadata: false)
                }
            }
            if showsMetadataRow {
                HStack(spacing: 8) {
                    AgentActivityMetadata(state: state, isStale: isStale)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if state.lead.state == .running { AgentActivityStopButton(run: state.lead) }
                }
            }
            AgentActivityAnswers(run: state.lead)
            if let secondary = state.secondary {
                Divider().opacity(0.45)
                AgentActivitySecondaryRow(secondary: secondary, moreCount: max(state.others - 1, 0))
            }
        }
        .padding(16)
    }
}

private struct AgentActivityCompactTrailing: View {
    let state: AgentActivity.ContentState

    var body: some View {
        if state.others > 0 {
            Text("+\(state.others)")
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Color("AccentColor"))
        } else if state.lead.state == .needsYou {
            Text("Input")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.orange)
        } else if state.lead.state == .finished {
            Text("Done")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.green)
        } else {
            AgentActivityTime(run: state.lead).frame(maxWidth: 48)
        }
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
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Done")
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).accessibilityLabel("Failed")
        case .unreachable: Image(systemName: "wifi.slash").foregroundStyle(.secondary).accessibilityLabel("Offline")
        }
    }
}

private struct AgentActivityPill: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.secondary.opacity(0.18), in: Capsule())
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
                let elapsed = max(0, run.changedAt.timeIntervalSince(run.startedAt))
                Text(
                    Duration.seconds(elapsed),
                    format: .time(pattern: elapsed >= 3600 ? .hourMinuteSecond : .minuteSecond))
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
    var showsMetadata = true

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
            if showsMetadata { AgentActivityMetadata(state: state, isStale: isStale) }
        }
    }
}

private struct AgentActivityMetadata: View {
    let state: AgentActivity.ContentState
    let isStale: Bool

    static func parts(for state: AgentActivity.ContentState, isStale: Bool) -> [String] {
        var items: [String] = []
        if let workspace = state.lead.workspaceName, !workspace.isEmpty { items.append(workspace) }
        if state.namesMac, state.lead.state != .unreachable, !state.lead.macName.isEmpty {
            items.append(state.lead.macName)
        }
        if let steps = state.lead.stepCount, steps > 0 {
            items.append(String(localized: "^[\(steps) step](inflect: true)"))
        }
        if state.secondary == nil, state.others > 0 {
            items.append(String(localized: "^[\(state.others) more agent](inflect: true)"))
        }
        if isStale {
            items.append(
                String(localized: "As of \(state.updatedAt.formatted(date: .omitted, time: .shortened))"))
        }
        return items
    }

    var body: some View {
        let items = Self.parts(for: state, isStale: isStale)
        if !items.isEmpty {
            Text(verbatim: items.joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(.tertiary)
                .monospacedDigit()
                .lineLimit(1)
        }
    }
}

private struct AgentActivitySecondaryRow: View {
    let secondary: AgentActivity.ContentState.SecondaryRun
    let moreCount: Int

    private var summary: String {
        if !secondary.words.isEmpty { return secondary.words }
        return switch secondary.state {
        case .needsYou: String(localized: "Needs input")
        case .running: String(localized: "Working")
        case .unreachable: String(localized: "Offline")
        case .failed: String(localized: "Failed")
        case .finished: String(localized: "Done")
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            AgentActivityMark(state: secondary.state).font(.caption2)
            HStack(spacing: 0) {
                Text(verbatim: secondary.title.isEmpty ? String(localized: "Ask") : secondary.title)
                    .fontWeight(.medium)
                Text(verbatim: " · \(summary)").foregroundStyle(.secondary)
            }
            .font(.caption)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            if moreCount > 0 {
                Text("+\(moreCount) more")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
    }
}

private struct AgentActivityActions: View {
    let run: AgentRun

    var body: some View {
        if run.state == .needsYou, run.question?.takesYesOrNo == true {
            AgentActivityAnswers(run: run)
        } else if run.state == .running {
            HStack {
                Spacer(minLength: 0)
                AgentActivityStopButton(run: run)
            }
        }
    }
}

private struct AgentActivityStopButton: View {
    let run: AgentRun

    var body: some View {
        Button(intent: AgentStopIntent(run)) {
            Label("Stop", systemImage: "stop.fill")
                .font(.caption.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .tint(.secondary)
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
