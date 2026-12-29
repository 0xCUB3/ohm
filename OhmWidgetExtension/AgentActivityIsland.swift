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
            } else if state.showsElapsed != false {
                AgentActivityTime(state: state, isStale: isStale).frame(maxWidth: 56)
            } else {
                Circle().fill(phase.tint).frame(width: 7, height: 7)
            }
        }
        .font(.caption.weight(.semibold))
        .lineLimit(1)
    }
}

/// The leading content shared by the expanded Dynamic Island and the Settings preview.
struct AgentActivityIslandLeading: View {
    let state: AgentActivity.ContentState
    let isStale: Bool

    var body: some View {
        HStack(spacing: 6) {
            AgentActivityMark(phase: .of(state.lead, isStale: isStale)).font(.title3)
            if let place = state.lead.workspaceName {
                Text(verbatim: place).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.leading, 6)
    }
}

/// The trailing content shared by the expanded Dynamic Island and the Settings preview.
struct AgentActivityIslandTrailing: View {
    let state: AgentActivity.ContentState
    let isStale: Bool

    var body: some View {
        if state.showsElapsed != false || AgentActivityPhase.of(state.lead, isStale: isStale).brief != nil {
            AgentActivityTime(state: state, isStale: isStale)
                .font(.subheadline)
                .padding(.trailing, 6)
        }
    }
}

/// The compact Dynamic Island pill chrome used by the Settings preview with the real leading and trailing views.
struct AgentActivityIslandCompactPreview: View {
    let state: AgentActivity.ContentState
    let isStale: Bool

    var body: some View {
        HStack(spacing: 12) {
            AgentActivityMark(phase: .of(state.lead, isStale: isStale))
            Color.clear
                .frame(width: 58, height: 18)
                .accessibilityHidden(true)
            AgentActivityCompactTrailing(state: state, isStale: isStale)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.black, in: .capsule)
        .overlay(Capsule().strokeBorder(.separator))
        .environment(\.colorScheme, .dark)
    }
}

/// The expanded Dynamic Island chrome used by the Settings preview with the real region views.
struct AgentActivityIslandExpandedPreview: View {
    let state: AgentActivity.ContentState
    let isStale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                AgentActivityIslandLeading(state: state, isStale: isStale)
                Spacer(minLength: 8)
                AgentActivityIslandTrailing(state: state, isStale: isStale)
            }
            AgentActivityDetail(state: state, isStale: isStale, isInIsland: true)
                .padding(.horizontal, 6)
        }
        .padding(14)
        .background(Color.black, in: .rect(cornerRadius: 34, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 34, style: .continuous).strokeBorder(.separator))
        .environment(\.colorScheme, .dark)
    }
}
