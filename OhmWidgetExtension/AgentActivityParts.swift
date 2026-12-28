import AppIntents
import SwiftUI

struct AgentActivityMark: View {
    let phase: AgentActivityPhase

    var body: some View {
        Image(systemName: phase.symbol)
            .foregroundStyle(phase.tint)
            .accessibilityLabel(Text(phase.title))
    }
}

struct AgentActivityTitle: View {
    let run: AgentRun

    var body: some View {
        Text(verbatim: run.title.isEmpty ? String(localized: "Agents") : run.title).lineLimit(1)
    }
}

/// How long the lead has been at it, which counts on by itself while Ohm is suspended, and how long it took in the end.
/// One that is open but not known to be at work says how it stands instead, so no clock runs for it.
struct AgentActivityTime: View {
    // MARK: - Variables

    let state: AgentActivity.ContentState
    let isStale: Bool

    private var phase: AgentActivityPhase { .of(state.lead, isStale: isStale) }

    // MARK: - Body

    var body: some View {
        Group {
            if !state.lead.isOpen {
                let elapsed = state.lead.worked
                Text(
                    Duration.seconds(elapsed),
                    format: .time(pattern: elapsed >= 3600 ? .hourMinuteSecond : .minuteSecond))
            } else if let brief = phase.brief {
                Text(brief).foregroundStyle(phase.tint)
            } else {
                // It stops by itself where the last word of the run is too old, however late the card is drawn again.
                let start = state.lead.workedSince
                Text(timerInterval: start...max(start, state.staleAt ?? .distantFuture), countsDown: false)
            }
        }
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
        .minimumScaleFactor(0.8)
        // A running time would otherwise take all the room an hours-long one could need.
        .frame(maxWidth: 72, alignment: .trailing)
        .lineLimit(1)
    }
}

/// What the agent does now, asks or came to. Where that is old, its mark and its metadata say so.
struct AgentActivityWords: View {
    // MARK: - Variables

    let run: AgentRun
    let isStale: Bool

    private var words: String {
        if run.state == .unreachable, !run.macName.isEmpty { return String(localized: "\(run.macName) is offline") }
        let isTold = !run.words.isEmpty && run.state != .unreachable
        return isTold ? run.words : String(localized: AgentActivityPhase.of(run, isStale: isStale).sentence)
    }

    // MARK: - Body

    var body: some View {
        Text(verbatim: words).foregroundStyle(run.state == .needsYou ? .primary : .secondary)
    }
}

/// How old the card is once it isn't new, then where the lead works and how far it is.
struct AgentActivityMetadata: View {
    // MARK: - Variables

    let state: AgentActivity.ContentState
    let isStale: Bool
    let showsPlace: Bool
    /// How many runs have no line of their own.
    let unnamed: Int

    private var parts: [String] {
        let run = state.lead
        var parts = [showsPlace ? run.workspaceName ?? "" : ""]
        if state.namesMac, run.state != .unreachable { parts.append(run.macName) }
        if unnamed > 0 { parts.append(inflected("^[\(unnamed) more agent](inflect: true)")) }
        if let steps = run.stepCount, steps > 0 {
            parts.append(inflected("^[\(steps) step](inflect: true)"))
        }
        parts.append(run.providerTitle ?? "")
        parts.removeAll(where: \.isEmpty)
        if isStale || run.state == .unreachable {
            parts.insert(
                String(localized: "As of \(state.updatedAt.formatted(date: .omitted, time: .shortened))"), at: 0)
        }
        return parts
    }

    // MARK: - Body

    var body: some View {
        Text(verbatim: parts.joined(separator: " · "))
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .lineLimit(1)
    }

    // MARK: - Actions

    /// Only an attributed string agrees a word with its number.
    private func inflected(_ text: String.LocalizationValue) -> String {
        String(AttributedString(localized: text).characters)
    }
}

/// A run beside the lead, which opens its own chat.
struct AgentActivityRow: View {
    let run: AgentRun
    let isStale: Bool
    /// How many more there are below the last row.
    let unnamed: Int

    var body: some View {
        Link(destination: run.link) {
            HStack(spacing: 6) {
                AgentActivityMark(phase: .of(run, isStale: isStale)).font(.caption2)
                AgentActivityTitle(run: run).fontWeight(.medium).layoutPriority(1)
                AgentActivityWords(run: run, isStale: isStale)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if unnamed > 0 {
                    Text("+\(unnamed) more").foregroundStyle(.secondary).monospacedDigit().lineLimit(1).fixedSize()
                }
            }
            .font(.caption)
        }
        .buttonStyle(.plain)
    }
}

struct AgentActivityOpenButton: View {
    let run: AgentRun

    var body: some View {
        Link(destination: run.link) {
            Label("Open", systemImage: "arrow.up.right").font(.caption.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .tint(run.state == .needsYou ? .orange : Color("AccentColor"))
    }
}

struct AgentActivityStopButton: View {
    let run: AgentRun

    var body: some View {
        Button(intent: AgentStopIntent(run)) {
            Label("Stop", systemImage: "stop.fill").font(.caption.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .tint(.secondary)
    }
}

/// A yes or no, for a question that takes one. Every other question is a tap away in its chat.
struct AgentActivityAnswers: View {
    let run: AgentRun

    var body: some View {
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
