import SwiftUI

/// A chat an agent started, wrote to or gave a task, in one line that opens it: who answers in it, what it is about and
/// how it stands. A turn's timeline and the panel below the last turn both show it so.
struct OrbitAskChatRow: View {
    // MARK: - Static Variables

    /// How far the highlight reaches past the words, which stay in line with the other steps'.
    static let margin: CGFloat = 6

    // MARK: - Variables

    /// The task the agent gave the chat, if it gave one.
    private let delegated: BrowserAskStep.DelegatedSummary?
    private let chatID: UUID?
    /// What the agent did to a chat it gave no task.
    private let label: String?
    private let isStepActive: Bool
    private let startedAt: Date?
    private let finishedAt: Date?
    private let actions: OrbitAskStepActions

    @AppStorage(AskChatRowStyle.storageKey) private var chatRowStyle = AskChatRowStyle.standard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    // MARK: - Initializers

    init(_ step: BrowserAskStep, actions: OrbitAskStepActions) {
        delegated = step.delegated
        chatID = step.delegated?.childThreadID ?? step.chatID
        label = step.delegated == nil ? OrbitAskWorkSummary.label(of: step, isNamed: false) : nil
        isStepActive = step.isActive
        (startedAt, finishedAt) = (step.startedAt, step.finishedAt)
        self.actions = actions
    }

    init(_ subagent: AskSessionStore.AskSubagentItem, actions: OrbitAskStepActions) {
        delegated = subagent.delegated
        chatID = subagent.childThreadID
        label = nil
        isStepActive = subagent.isActive
        (startedAt, finishedAt) = (subagent.startedAt, subagent.finishedAt)
        self.actions = actions
    }

    // MARK: - Body

    var body: some View {
        let task = delegated.map { actions.ask?.latest($0) ?? $0 }
        let chat = chatID.flatMap { actions.ask?.namedChat($0) }
        let open = actions.opening(chatID)
        Button {
            open?()
        } label: {
            // Drop the host name and clock before truncating the subagent's own title on narrow screens.
            ViewThatFits(in: .horizontal) {
                line(task: task, chat: chat, opens: open != nil, showsHost: true, showsClock: true)
                line(task: task, chat: chat, opens: open != nil, showsHost: false, showsClock: true)
                line(
                    task: task, chat: chat, opens: open != nil, showsHost: false,
                    showsClock: task?.state != .needsInput)
            }
        }
        .buttonStyle(.plain)
        .background(isHovered ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
        .padding(.horizontal, -Self.margin)
        .onHover { isHovered = $0 && open != nil }
        .help(moment(of: task))
        .accessibilityElement(children: .combine)
        .contextMenu {
            Group {
                if let open { Button("Open Chat", systemImage: "arrow.up.right", action: open) }
                if let task, task.state.hasEnded {
                    Button("Copy Summary", systemImage: "doc.on.doc") {
                        OrbitAskMarkdownView.copyString(task.summary)
                    }
                }
                if let task, !task.state.hasEnded, let ask = actions.ask, let chat {
                    Button(AgentTerminology.shared.stopSubagent, systemImage: "stop.circle") {
                        ask.cancelSubagent(childThreadID: chat.id)
                    }
                }
            }
            .labelStyle(.titleAndIcon)
        }
    }

    // MARK: - Actions

    /// When it started, or ended if it has.
    private func time(of task: BrowserAskStep.DelegatedSummary?) -> Date? {
        task?.state.hasEnded == false ? startedAt : finishedAt ?? startedAt
    }

    private func moment(of task: BrowserAskStep.DelegatedSummary?) -> String {
        time(of: task)?.formatted(date: .abbreviated, time: .standard) ?? ""
    }

    // MARK: - Actions - Subviews

    private func line(
        task: BrowserAskStep.DelegatedSummary?, chat: BrowserAskThread?, opens: Bool,
        showsHost: Bool = true, showsClock: Bool = true
    ) -> some View {
        let isActive = task.map { $0.state == .running } ?? isStepActive
        return HStack(spacing: 6) {
            OrbitProviderIcon(
                providerID: chat?.providerID ?? task?.providerID, fallbackSymbol: "person.2", size: 14,
                muted: !isActive, monochrome: chatRowStyle.usesMonochromeIcons
            )
            .frame(width: OrbitAskStepMetrics.iconWidth)
            HStack(spacing: 5) {
                if let label {
                    Text(verbatim: label)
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
            trailing(task: task, chat: chat, opens: opens, showsHost: showsHost, showsClock: showsClock)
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

    private func trailing(
        task: BrowserAskStep.DelegatedSummary?, chat: BrowserAskThread?, opens: Bool,
        showsHost: Bool, showsClock: Bool
    ) -> some View {
        let host = chat.flatMap { chat in actions.ask?.hosts.first { $0.id == chat.hostDeviceID && !$0.isLocal } }
        let parentHostID = chat?.parentThreadID.flatMap { actions.ask?.threadMetadata($0)?.hostDeviceID }
        let differsFromParent = chat == nil || chat?.hostDeviceID != parentHostID
        return HStack(spacing: 8) {
            if showsHost, differsFromParent, let mac = host?.name ?? task?.macName {
                HStack(spacing: 3) {
                    Image(systemName: host?.symbol ?? "desktopcomputer").imageScale(.small)
                    Text(verbatim: mac)
                }
            }
            if let state = task?.state {
                // How long it has been at it says that it runs.
                if state != .running || startedAt == nil {
                    Group {
                        if state == .needsInput, opens {
                            Text(chat?.asksQuestion == true ? "Open question" : "Open approval")
                        } else {
                            Text(verbatim: state.title)
                        }
                    }
                    .foregroundStyle(
                        state.tone == .neutral ? AnyShapeStyle(.tertiary) : AnyShapeStyle(state.tone.color))
                }
                if showsClock, !state.hasEnded, let startedAt {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(verbatim: AskSessionStore.elapsedClock(since: startedAt, relativeTo: context.date))
                            .monospacedDigit()
                    }
                    .accessibilityLabel(Text(verbatim: state.title))
                }
            }
            // Its place is kept, so nothing moves under the pointer.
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
