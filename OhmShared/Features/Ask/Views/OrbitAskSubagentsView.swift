import SwiftUI

/// One quiet line below a chat's last turn on Mac, iPhone and iPad, matching T3 Code's waiting row:
/// `◌ Waiting · <title>  5m 13s  Details  Stop`.
/// Shows beside `Working for …` and `Thinking` while a turn runs too.
struct OrbitAskWaitingForBackgroundRow: View {
    // MARK: - Types

    /// What the bar tells of, taken once for each time it is drawn.
    @MainActor
    private struct Waiting {
        let subagents: [AskSessionStore.AskSubagentItem]
        let tasks: [AskPendingBackgroundTask]
        let isWorking: Bool

        var count: Int { subagents.count + tasks.count }
        var isSingle: Bool { count == 1 }
        var onlySubagent: AskSessionStore.AskSubagentItem? { isSingle ? subagents.first : nil }
        var onlyTask: AskPendingBackgroundTask? { isSingle ? tasks.first : nil }

        /// The one subagent the title is about, if it is about one.
        var subject: AskSessionStore.AskSubagentItem? {
            let asking = subagents.filter(\.needsApproval)
            return asking.count == 1 ? asking[0] : asking.isEmpty && count == 1 ? subagents.first : nil
        }

        /// Earliest start across everything shown, driving the live clock on the line itself.
        var earliestStart: Date? {
            (subagents.compactMap(\.startedAt) + tasks.map(\.startedAt)).min()
        }

        /// Whether Details would show anything beyond what the single line already says.
        var hasDetails: Bool {
            if count > 1 { return true }
            if onlySubagent != nil { return true }
            if let onlyTask {
                return Self.hasText(onlyTask.command) || Self.hasText(onlyTask.output)
            }
            return false
        }

        /// The agent works on meanwhile, so nothing waits for these.
        private var runningTitle: String {
            if count == 1 {
                return String(localized: "Running · \(onlySubagent?.displayTitle ?? onlyTask?.title ?? "")")
            }
            return tasks.allSatisfy { $0.source == .backgroundTask } && subagents.isEmpty
                ? String(localized: "Running \(count) commands") : String(localized: "Running \(count) tasks")
        }

        /// What is waited on by name, after a multi-item count label.
        var names: String { (subagents.map(\.displayTitle) + tasks.map(\.title)).joined(separator: ", ") }

        var title: String {
            let asking = subagents.count(where: \.needsApproval)
            if asking > 0 {
                return AgentTerminology.approval(asking, clankerMode: AgentTerminology.shared.clankerMode)
            }
            // A paired Mac may say that a chat waits without saying what for.
            guard count > 0 else { return BrowserAskLifecycleState.waiting.title }
            if isWorking { return runningTitle }
            if let onlySubagent {
                return String(localized: "Waiting · \(onlySubagent.displayTitle)")
            }
            if let onlyTask {
                return String(localized: "Waiting · \(onlyTask.title)")
            }
            if tasks.isEmpty {
                return AgentTerminology.waiting(on: count, clankerMode: AgentTerminology.shared.clankerMode)
            }
            let source = tasks[0].source
            guard subagents.isEmpty, tasks.allSatisfy({ $0.source == source }) else {
                return String(localized: "Waiting on \(count) tasks")
            }
            return source.waitingTitle(count: count)
        }

        static func hasText(_ value: String?) -> Bool {
            guard let value else { return false }
            return value.contains(where: { !$0.isWhitespace })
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
        // While the agent works, its steps show the subagents already.
        let isWorking = thread.isRunning
        let subagents = ask.subagents(of: thread.id).filter { $0.isActive && !isWorking || $0.needsApproval }
        let tasks = ask.awaitedBackgroundTasks(for: thread.id)
        let waiting = Waiting(subagents: subagents, tasks: tasks, isWorking: isWorking)
        if summary.showsPanel && !isWorking || waiting.count > 0 {
            let isExpanded =
                waiting.hasDetails
                && (choice.flatMap { $0.chatID == thread.id ? $0.isExpanded : nil } ?? summary.hasChildPendingApproval)
            let stopsAll = ask.canCancelPendingWork(in: thread)
            VStack(alignment: .leading, spacing: 0) {
                bar(
                    waiting,
                    needsApproval: summary.hasChildPendingApproval,
                    fallbackStart: summary.waitingSince,
                    isExpanded: isExpanded,
                    stopsAll: stopsAll)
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

    /// `◌ Waiting · Profile Live Ohm Build 177 UI Lag on M4 MBP  5m 13s  Details  Stop`
    private func bar(
        _ waiting: Waiting,
        needsApproval: Bool,
        fallbackStart: Date?,
        isExpanded: Bool,
        stopsAll: Bool
    ) -> some View {
        let clockStart = waiting.earliestStart ?? fallbackStart
        func toggle() {
            withAnimation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion)) {
                choice = (thread.id, !isExpanded)
            }
        }
        func line(names: Bool, font: Font = OrbitAskStepMetrics.font, spacing: CGFloat = 12) -> some View {
            HStack(spacing: spacing) {
                // Single subagent opens its chat; single command with details toggles Details; multi toggles list.
                Button(action: actions.opening(waiting.subject?.childThreadID) ?? toggle) {
                    HStack(spacing: 6) {
                        OrbitAskStatusMark(state: needsApproval ? .needsInput : .waiting)
                            .foregroundStyle(needsApproval ? Color.primary : OrbitAskStepMetrics.quiet)
                            .frame(width: OrbitAskStepMetrics.iconWidth)
                            .accessibilityHidden(true)
                        Text(verbatim: waiting.title)
                            .foregroundStyle(OrbitAskStepMetrics.quiet)
                            .truncationMode(.tail)
                            .layoutPriority(waiting.isSingle ? 0 : 1)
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
                .allowsHitTesting(waiting.hasDetails || waiting.subject != nil)
                .accessibilityElement(children: .combine)
                if let clockStart {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(verbatim: AskSessionStore.elapsedClock(since: clockStart, relativeTo: context.date))
                            .monospacedDigit()
                    }
                    .font(.orbitAsk(12.5, iOS: .caption))
                    .foregroundStyle(.tertiary)
                    .fixedSize()
                }
                if waiting.hasDetails {
                    #if os(iOS)
                        let showsDetails = waiting.count > 1 || waiting.onlySubagent == nil
                    #else
                        let showsDetails = true
                    #endif
                    if showsDetails {
                        Button(isExpanded ? "Hide" : "Details", action: toggle)
                            .buttonStyle(OrbitAskWaitingActionStyle())
                            .accessibilityValue(Text(isExpanded ? "Expanded" : "Collapsed"))
                            .accessibilityIdentifier("orbit-ask-waiting-details")
                    }
                }
                if stopsAll {
                    Button("Stop") { ask.cancelAllPendingWork(in: thread.id) }
                        .buttonStyle(OrbitAskWaitingActionStyle())
                        .help(
                            AgentTerminology.shared.clankerMode
                                ? "Stop waiting mini-clankers and background work"
                                : "Stop waiting subagents and background work"
                        )
                        .accessibilityIdentifier("orbit-ask-cancel-background")
                }
            }
            .font(font)
            .lineLimit(1)
            .frame(minHeight: OrbitAskStepMetrics.rowHeight)
        }
        return ViewThatFits(in: .horizontal) {
            line(names: !isExpanded && waiting.count > 1)
            line(names: false)
            line(names: false, font: .orbitAsk(12, iOS: .footnote), spacing: 8)
        }
    }

    // MARK: - Actions - Details

    private func details(_ waiting: Waiting, rowsStop: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(waiting.subagents) { item in
                HStack(spacing: 12) {
                    OrbitAskChatRow(item, actions: actions)
                    if rowsStop {
                        stopButton(item.displayTitle) { ask.cancelSubagent(childThreadID: item.childThreadID) }
                    }
                }
            }
            ForEach(waiting.tasks) { task in
                VStack(alignment: .leading, spacing: 6) {
                    // For a single task, the bar above already names it and shows the clock.
                    if waiting.count > 1 {
                        HStack(spacing: 12) {
                            taskRow(task, alignsWithChats: !waiting.subagents.isEmpty)
                            if rowsStop, thread.hostDeviceID == nil {
                                stopButton(task.title) { ask.cancelBackgroundTask(id: task.id, in: thread.id) }
                            }
                        }
                    }
                    if Waiting.hasText(task.command) || Waiting.hasText(task.output) {
                        taskDetailCard(task)
                    }
                }
            }
        }
        .font(OrbitAskStepMetrics.font)
        // In line with the words above, past the mark.
        .padding(.leading, OrbitAskStepMetrics.iconWidth + 6)
        .padding(.top, 2)
        .padding(.bottom, 4)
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

    private func taskDetailCard(_ task: AskPendingBackgroundTask) -> some View {
        let size = OrbitAskStepMetrics.codeSize
        let command = task.command?.trimmingCharacters(in: .whitespacesAndNewlines)
        let output = task.output?.trimmingCharacters(in: .whitespacesAndNewlines)
        return OrbitAskTextCard {
            if let command, !command.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Text(verbatim: "$")
                        .font(.system(size: size, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .frame(height: (size * 1.5).rounded())
                        .accessibilityHidden(true)
                    OrbitAskFoldingText(
                        parts: OrbitCodeText.code(command, in: .named("sh"), size: size),
                        lineHeight: (size * 1.5).rounded())
                    OrbitCopyButton(text: command)
                }
                .padding(.leading, 12)
                .padding(.trailing, 6)
                .padding(.vertical, 6)
            } else {
                HStack(spacing: 6) {
                    Text(verbatim: task.title)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if let output, !output.isEmpty {
                        OrbitCopyButton(text: output)
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, 6)
                .padding(.vertical, 4)
            }
        } content: {
            if let output, !output.isEmpty {
                OrbitAskScrollingText(parts: OrbitCodeText.output(output, size: size), followsEnd: true)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Output")
            }
        }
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
