import SwiftUI

/// How the lead stands in a word, or while it is at work how long it has been. How many more there are is a touch away.
struct AgentActivityCompactTrailing: View {
    let state: AgentActivity.ContentState
    let isStale: Bool

    var body: some View {
        let phase = AgentActivityPhase.of(state.lead, isStale: isStale)
        Group {
            if let brief = phase.brief {
                Text(brief).foregroundStyle(phase.tint).minimumScaleFactor(0.8)
            } else {
                AgentActivityTime(state: state, isStale: isStale).frame(maxWidth: 56)
            }
        }
        .font(.caption.weight(.semibold))
        .lineLimit(1)
    }
}
