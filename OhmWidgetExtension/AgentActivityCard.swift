import SwiftUI
import WidgetKit

/// The activity on the Lock Screen, and on the watch and in CarPlay, which have room for less.
struct AgentActivityCard: View {
    // MARK: - Variables

    @Environment(\.activityFamily) private var family

    let state: AgentActivity.ContentState
    let isStale: Bool

    // MARK: - Body

    var body: some View {
        if family == .small {
            VStack(alignment: .leading, spacing: 3) {
                header.font(.headline)
                AgentActivityWords(run: state.lead, isStale: isStale).font(.caption).lineLimit(2)
            }
            .padding(10)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                header.font(.headline)
                AgentActivityDetail(state: state, isStale: isStale)
            }
            .padding(16)
        }
    }

    // MARK: - Actions

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            AgentActivityMark(phase: .of(state.lead, isStale: isStale))
            AgentActivityTitle(run: state.lead).frame(maxWidth: .infinity, alignment: .leading)
            if state.showsElapsed != false || AgentActivityPhase.of(state.lead, isStale: isStale).brief != nil {
                AgentActivityTime(state: state, isStale: isStale).font(.subheadline)
            }
        }
    }
}

/// What the lead does and what can be done about it, and the runs beside it. The Lock Screen and the expanded Dynamic
/// Island both cut it off at the same height, so a question and its buttons have it to themselves, and the island's title
/// takes a line away.
struct AgentActivityDetail: View {
    // MARK: - Variables

    let state: AgentActivity.ContentState
    let isStale: Bool
    /// Whether it lies in the Dynamic Island, whose corner has the place already and which leaves the title to this.
    var isInIsland = false

    private var asks: Bool { state.lead.state == .needsYou && state.lead.question?.takesYesOrNo == true }
    private var rows: [AgentRun] {
        asks ? [] : Array((state.rows ?? []).prefix(isInIsland ? 1 : 2))
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: isInIsland ? 5 : 8) {
            VStack(alignment: .leading, spacing: 2) {
                if isInIsland { AgentActivityTitle(run: state.lead).font(.headline) }
                AgentActivityWords(run: state.lead, isStale: isStale)
                    .font(.subheadline)
                    .lineLimit(rows.isEmpty ? 2 : 1)
            }
            // In the island a question needs this line itself, so that nobody says yes to half of it.
            if !(asks && isInIsland) {
                HStack(spacing: 8) {
                    AgentActivityMetadata(
                        state: state, isStale: isStale, showsPlace: !isInIsland,
                        unnamed: rows.isEmpty ? state.others : 0
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // Only a turn known to be at work can be stopped, not what it waits for.
                    if state.lead.state == .running, !state.lead.isWaiting, !isStale {
                        AgentActivityStopButton(run: state.lead)
                    } else if !asks {
                        AgentActivityOpenButton(run: state.lead)
                    }
                }
            }
            if asks { AgentActivityAnswers(run: state.lead) }
            if !rows.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(rows) { run in
                        AgentActivityRow(
                            run: run, isStale: isStale,
                            unnamed: run.id == rows.last?.id ? state.others - rows.count : 0)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
