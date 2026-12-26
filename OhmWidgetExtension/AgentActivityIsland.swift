import SwiftUI

/// The time an agent has been at it, or in a word what it came to, with how many more there are.
struct AgentActivityCompactTrailing: View {
    let state: AgentActivity.ContentState
    let isStale: Bool

    var body: some View {
        let phase = AgentActivityPhase.of(state.lead)
        Group {
            if state.others > 0 {
                Text("+\(state.others)").monospacedDigit().contentTransition(.numericText()).foregroundStyle(phase.tint)
            } else if let brief = phase.brief {
                Text(brief).foregroundStyle(phase.tint)
            } else {
                AgentActivityTime(state: state, isStale: isStale).frame(maxWidth: 56)
            }
        }
        .font(.caption.weight(.semibold))
        .lineLimit(1)
    }
}

struct AgentActivityMinimal: View {
    let state: AgentActivity.ContentState

    var body: some View {
        let phase = AgentActivityPhase.of(state.lead)
        AgentActivityMark(phase: phase)
            .overlay(alignment: .topTrailing) {
                if state.others > 0 {
                    Text(state.others < 10 ? "+\(state.others)" : "•")
                        .font(.system(size: 8, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 2.5)
                        .background(phase.tint, in: Capsule())
                        .overlay(Capsule().stroke(.black, lineWidth: 1))
                        .fixedSize()
                        .offset(x: 7, y: -5)
                }
            }
    }
}
