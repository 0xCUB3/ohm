import SwiftUI

/// One quiet line below a chat's last turn on Mac, iPhone and iPad, for everything the chat waits on: subagents,
/// commands, pull requests and schedules alike. Details lists them. The turn's own timeline tells of the rest.
struct OrbitAskWaitingForBackgroundRow: View {
    // MARK: - Types

    /// What the bar tells of, taken once for each time it is drawn.
    private struct Waiting {
        let subagents: [AskSessionStore.AskSubagentItem]
        let tasks: [AskPendingBackgroundTask]

        var count: Int { subagents.count + tasks.count }
        /// The one subagent the title is about, if it is about one.
        var subject: AskSessionStore.AskSubagentItem? {
            let asking = subagents.filter(\.needsApproval)
            return asking.count == 1 ? asking[0] : asking.isEmpty && count == 1 ? subagents.first : nil
        }
        /// What is waited on by name, after the label that counts it.
        var names: String { (subagents.map(\.displayTitle) + tasks.map(\.title)).joined(separator: ", ") }

        var title: String {
            let asking = subagents.count(where: \.needsApproval)
            if asking > 0 {
                return asking == 1
                    ? String(localized: "Subagent needs approval")
                    : String(localized: "\(asking) subagents need approval")
            }
            // A paired Mac may say that a chat waits without saying what for.
            guard count > 0 else { return BrowserAskLifecycleState.waiting.title }
            if tasks.isEmpty {
                return count == 1
                    ? String(localized: "Waiting on 1 subagent") : String(localized: "Waiting on \(count) subagents")
            }
            let source = tasks[0].source
            guard subagents.isEmpty, tasks.allSatisfy({ $0.source == source }) else {
                return String(localized: "Waiting on \(count) tasks")
            }
            return source.waitingTitle(count: count)
        }
    }

    // MARK: - Variables

    let thread: BrowserAskThread
    let ask: AskSessionStore
    var onOpenChat: ((UUID) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// What the person chose for a chat. Until then, only a subagent that needs approval opens the list.
    @State private var choice: (chatID: UUID, isExpanded: Bool)?

    private var actions: OrbitAskStepActions { OrbitAskStepActions(ask: ask, openChat: onOpenChat) }

    // MARK: - Body

    var body: some View {
        let summary = ask.subagentSummary(for: thread.id)
        if summary.showsPanel {
            // While the chat itself works, its timeline shows the subagents that need nothing.
            let waiting = Waiting(
                subagents: ask.subagents(of: thread.id).filter { thread.isRunning ? $0.needsApproval : $0.isActive },
                tasks: ask.awaitedBackgroundTasks(for: thread.id))
            let isExpanded =
                waiting.count > 0
                && (choice.flatMap { $0.chatID == thread.id ? $0.isExpanded : nil } ?? summary.hasChildPendingApproval)
            let stopsAll = summary.isWaitingForBackground && ask.canCancelPendingWork(in: thread)
            VStack(alignment: .leading, spacing: 0) {
                bar(waiting, needsApproval: summary.hasChildPendingApproval, isExpanded: isExpanded, stopsAll: stopsAll)
                if isExpanded {
                    // The bar's Stop is enough for a single row.
                    details(waiting, rowsStop: !stopsAll || waiting.count > 1)
                        .transition(OrbitAskWorkTimelineView.reveal(reduceMotion: reduceMotion))
                }
            }
            .onChange(of: summary.hasChildPendingApproval) { _, needsApproval in
                guard needsApproval else { return }
                withAnimation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion)) { choice = nil }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("orbit-ask-subagents-panel")
        }
    }

    // MARK: - Actions - Bar

    /// `◌ Waiting on 2 tasks  wBlock #1298, Local Swift tests …  Details  Stop`. A sidebar has no room for the names,
    /// and takes smaller words.
    private func bar(_ waiting: Waiting, needsApproval: Bool, isExpanded: Bool, stopsAll: Bool) -> some View {
        func toggle() {
            withAnimation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion)) {
                choice = (thread.id, !isExpanded)
            }
        }
        func line(names: Bool, font: Font = OrbitAskStepMetrics.font, spacing: CGFloat = 12) -> some View {
            HStack(spacing: spacing) {
                // The words go to the one subagent they are about, and otherwise list what they count.
                Button(action: actions.opening(waiting.subject?.childThreadID) ?? toggle) {
                    HStack(spacing: 6) {
                        OrbitAskStatusMark(state: needsApproval ? .needsInput : .waiting)
                            .frame(width: OrbitAskStepMetrics.iconWidth)
                            .accessibilityHidden(true)
                        Text(verbatim: waiting.title)
                            .foregroundStyle(OrbitAskStepMetrics.quiet)
                            .minimumScaleFactor(0.8)
                            .layoutPriority(1)
                        if names {
                            Text(verbatim: waiting.names)
                                .foregroundStyle(.secondary)
                                .truncationMode(.tail)
                                .frame(minWidth: 48, idealWidth: 48, maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: OrbitAskStepMetrics.rowHeight, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(OrbitAskWaitingActionStyle(isPrimary: true, isFixed: false))
                .allowsHitTesting(waiting.count > 0)
                .accessibilityElement(children: .combine)
                if waiting.count > 0 {
                    Button(isExpanded ? "Hide" : "Details", action: toggle)
                        .buttonStyle(OrbitAskWaitingActionStyle(isPrimary: true))
                        .accessibilityValue(Text(isExpanded ? "Expanded" : "Collapsed"))
                }
                if stopsAll {
                    Button("Stop") { ask.cancelAllPendingWork(in: thread.id) }
                        .buttonStyle(OrbitAskWaitingActionStyle())
                        .help("Stop waiting subagents and background work")
                        .accessibilityIdentifier("orbit-ask-cancel-background")
                }
            }
            .font(font)
            .lineLimit(1)
            .frame(minHeight: OrbitAskStepMetrics.rowHeight)
        }
        return ViewThatFits(in: .horizontal) {
            // The open list names them all.
            line(names: !isExpanded && waiting.count > 0)
            line(names: false)
            line(names: false, font: .orbitAsk(12, iOS: .footnote), spacing: 8)
        }
    }

    // MARK: - Actions - Details

    private func details(_ waiting: Waiting, rowsStop: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(waiting.subagents) { item in
                HStack(spacing: 12) {
                    OrbitAskChatRow(item, actions: actions)
                    if rowsStop {
                        stopButton(item.displayTitle) { ask.cancelSubagent(childThreadID: item.childThreadID) }
                    }
                }
            }
            ForEach(waiting.tasks) { task in
                HStack(spacing: 12) {
                    taskRow(task, alignsWithChats: !waiting.subagents.isEmpty)
                    if rowsStop, thread.hostDeviceID == nil {
                        stopButton(task.title) { ask.cancelBackgroundTask(id: task.id, in: thread.id) }
                    }
                }
            }
        }
        .font(OrbitAskStepMetrics.font)
        // In line with the words above, past the mark.
        .padding(.leading, OrbitAskStepMetrics.iconWidth + 6)
        .padding(.top, 2)
    }

    private func taskRow(_ task: AskPendingBackgroundTask, alignsWithChats: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: task.source.symbol)
                .foregroundStyle(OrbitAskStepMetrics.quiet)
                .frame(width: OrbitAskStepMetrics.iconWidth)
                .accessibilityHidden(true)
            Text(verbatim: task.title)
            Spacer(minLength: 6)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(verbatim: AskSessionStore.elapsedClock(since: task.startedAt, relativeTo: context.date))
                    .monospacedDigit()
            }
            .font(.orbitAsk(11.5, iOS: .caption))
            .foregroundStyle(.tertiary)
            .fixedSize()
            // A chat's clock leaves room for the arrow that opens it.
            .padding(.trailing, alignsWithChats ? 15 : 0)
        }
        .lineLimit(1)
        .frame(minHeight: OrbitAskStepMetrics.rowHeight)
        .accessibilityElement(children: .combine)
    }

    private func stopButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button("Stop", action: action)
            .buttonStyle(OrbitAskWaitingActionStyle())
            .help("Stop \(title)")
            .accessibilityLabel("Stop \(title)")
    }
}

/// The bar's plain words that act: no box, and the label color under the pointer.
struct OrbitAskWaitingActionStyle: ButtonStyle {
    // MARK: - Variables

    var isPrimary = false
    /// Whether it is as wide as its words, rather than as the room it gets.
    var isFixed = true
    @State private var isHovered = false

    // MARK: - Actions

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fixedSize(horizontal: isFixed, vertical: isFixed)
            .foregroundStyle(isPrimary || isHovered ? .primary : .secondary)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle().inset(by: OrbitAskStepMetrics.touchInset))
            .onHover { isHovered = $0 }
            .animation(OhmMotion.hoverFade, value: isHovered)
    }
}
