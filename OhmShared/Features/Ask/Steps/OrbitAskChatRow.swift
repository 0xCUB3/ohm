import SwiftUI

/// A chat an agent started, wrote to or gave a task, in one line that opens it: who answers in it, what it is about and
/// how it stands.
struct OrbitAskChatRow: View {
    // MARK: - Static Variables

    /// How far the highlight reaches past the words, which stay in line with the other steps'.
    static let margin: CGFloat = 6

    // MARK: - Variables

    let step: BrowserAskStep
    let actions: OrbitAskStepActions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    // MARK: - Body

    var body: some View {
        let task = step.delegated.map { actions.ask?.latest($0) ?? $0 }
        let chat = (task?.childThreadID ?? step.chatID).flatMap { actions.ask?.namedChat($0) }
        let open = chat.flatMap { chat in actions.openChat.map { open in { open(chat.id) } } }
        Button {
            open?()
        } label: {
            line(task: task, chat: chat, opens: open != nil)
        }
        .buttonStyle(.plain)
        .background(isHovered ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
        .padding(.horizontal, -Self.margin)
        .onHover { isHovered = $0 && open != nil }
        .accessibilityElement(children: .combine)
        .contextMenu {
            Group {
                if let open { Button("Open Chat", systemImage: "arrow.up.right", action: open) }
                if let task, task.state.hasEnded {
                    Button("Copy Summary", systemImage: "doc.on.doc") {
                        OrbitAskMarkdownView.copyString(task.summary)
                    }
                }
                #if os(macOS)
                    if let task, !task.state.hasEnded, let ask = actions.ask, chat != nil {
                        Button("Cancel Subagent", systemImage: "stop.circle") {
                            // One from before Ohm was last opened is no longer a task, only a chat.
                            if (try? ask.cancelDelegatedTask(taskID: task.taskID)) == nil {
                                ask.stop(task.childThreadID)
                            }
                        }
                    }
                #endif
            }
            .labelStyle(.titleAndIcon)
        }
    }

    // MARK: - Actions - Subviews

    private func line(task: BrowserAskStep.DelegatedSummary?, chat: BrowserAskThread?, opens: Bool) -> some View {
        let isActive = task.map { $0.state == .running } ?? step.isActive
        return HStack(spacing: 6) {
            OrbitProviderIcon(
                providerID: chat?.providerID ?? task?.providerID, fallbackSymbol: "person.2", size: 14,
                muted: !isActive
            )
            .frame(width: OrbitAskStepMetrics.iconWidth)
            HStack(spacing: 5) {
                if task == nil {
                    Text(verbatim: OrbitAskWorkSummary.label(of: step, isNamed: false))
                        .foregroundStyle(OrbitAskStepMetrics.quiet)
                        .fixedSize()
                }
                if let title = task?.title ?? chat?.title {
                    if isActive {
                        OrbitActivityShimmer(reduceMotion: reduceMotion) { Text(verbatim: title) }
                    } else {
                        Text(verbatim: title)
                    }
                }
            }
            .layoutPriority(1)
            summary(of: task)
            trailing(task: task, chat: chat, opens: opens)
        }
        .font(OrbitAskStepMetrics.font)
        .lineLimit(1)
        .padding(.horizontal, Self.margin)
        .frame(minHeight: OrbitAskStepMetrics.rowHeight)
        .contentShape(Rectangle())
    }

    /// What it came to or asks for, where there is room for more than a word of it.
    @ViewBuilder
    private func summary(of task: BrowserAskStep.DelegatedSummary?) -> some View {
        if let task, task.state.showsSummary, let line = BrowserAskThread.line(task.summary) {
            ViewThatFits(in: .horizontal) {
                Text(verbatim: line)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 72, idealWidth: 72, maxWidth: .infinity, alignment: .leading)
                Color.clear.frame(height: 1)
            }
        } else {
            Spacer(minLength: 0)
        }
    }

    private func trailing(task: BrowserAskStep.DelegatedSummary?, chat: BrowserAskThread?, opens: Bool) -> some View {
        let host = chat.flatMap { chat in actions.ask?.hosts.first { $0.id == chat.hostDeviceID && !$0.isLocal } }
        return HStack(spacing: 8) {
            if let mac = host?.name ?? task?.macName {
                HStack(spacing: 3) {
                    Image(systemName: host?.symbol ?? "desktopcomputer").imageScale(.small)
                    Text(verbatim: mac)
                }
            }
            if let state = task?.state {
                Text(verbatim: state.title)
                    .foregroundStyle(
                        state.tone == .neutral ? AnyShapeStyle(.tertiary) : AnyShapeStyle(state.tone.color))
            }
            if let time = task?.state.hasEnded == false ? step.startedAt : step.finishedAt ?? step.startedAt {
                Text(verbatim: time.formatted(date: .omitted, time: .shortened)).monospacedDigit()
            }
            // Its place is kept, so the times line up and nothing moves under the pointer.
            Image(systemName: "arrow.up.right")
                .font(.orbitAsk(10, weight: .semibold, iOS: .caption2))
                .frame(width: 7)
                #if os(macOS)
                    .opacity(isHovered ? 1 : 0)
                #else
                    .opacity(opens ? 1 : 0)
                #endif
                .accessibilityHidden(true)
        }
        .font(.orbitAsk(11.5, iOS: .caption))
        .foregroundStyle(.tertiary)
        .fixedSize()
        .padding(.leading, 2)
    }
}
