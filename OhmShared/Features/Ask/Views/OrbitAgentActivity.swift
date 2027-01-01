import SwiftUI

/// The live line of a chat. It holds only values, so words streaming into one chat never draw another's again.
struct OrbitAgentActivity: View {
    // MARK: - Variables

    let thread: BrowserAskThread
    let state: BrowserAskLifecycleState
    let agentCount: Int
    let job: String?
    /// The folder or Mac it works on, named where the line has room to spare.
    let place: String?

    // MARK: - Body

    var body: some View {
        let insight = OrbitAgentInsight(
            of: thread, state: state, agentCount: agentCount, job: job, clankerMode: AgentTerminology.shared.clankerMode
        )
        let detail = insight.isAction ? place ?? insight.step.map { String(localized: "Step \($0)") } : nil
        HStack(spacing: 5) {
            if let symbol = insight.symbol {
                Image(systemName: symbol).imageScale(.small).frame(width: 14).accessibilityHidden(true)
            } else if state != .unreadDone {
                OrbitAskStatusMark(state: state).imageScale(.small).frame(width: 14).accessibilityHidden(true)
            }
            ViewThatFits(in: .horizontal) {
                if let detail {
                    HStack(spacing: 0) {
                        Text(verbatim: insight.text)
                        Text(verbatim: " · \(detail)")
                    }
                }
                Text(verbatim: insight.text)
            }
            .truncationMode(.tail)
        }
        .lineLimit(1)
        .foregroundStyle(.secondary)
    }
}

extension EnvironmentValues {
    /// Whether the window the timers are in shows on screen. They stand still while it doesn't.
    @Entry var orbitAgentTimersRun = true
}

/// How long a chat has worked or waited, or worked in the end.
struct OrbitAgentTimer: View {
    // MARK: - Variables

    var turn: BrowserAskTurn?
    /// When it began to wait, or an agent began to work.
    var since: Date?

    @Environment(\.orbitAgentTimersRun) private var isRunning

    // MARK: - Body

    var body: some View {
        Group {
            if let since {
                ticking { label($0.timeIntervalSince(since)) }
            } else if let turn, turn.state.isRunning {
                ticking { label(turn.worked(until: $0)) }
            } else if let turn, let end = turn.finishedAt {
                label(turn.worked(until: end))
            }
        }
        .monospacedDigit()
        .foregroundStyle(.tertiary)
        .fixedSize()
    }

    @ViewBuilder
    private func ticking(_ label: @escaping (Date) -> Text) -> some View {
        if isRunning {
            TimelineView(.periodic(from: .now, by: 1)) { label($0.date) }
        } else {
            label(.now)
        }
    }

    // MARK: - Actions

    private func label(_ duration: TimeInterval) -> Text {
        Text(
            Duration.seconds(max(1, duration.rounded())),
            format: .units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2))
    }
}
