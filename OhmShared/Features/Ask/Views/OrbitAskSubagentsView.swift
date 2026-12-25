import SwiftUI

/// What an idle chat waits for, or which of its subagents asks for something, below its last turn on Mac, iPhone and
/// iPad. The turn's own timeline tells of the rest.
struct OrbitAskSubagentsPanel: View {
    // MARK: - Static Variables

    private static let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

    // MARK: - Variables

    let thread: BrowserAskThread
    let ask: AskSessionStore
    var onOpenChat: ((UUID) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpandedOverride: Bool?

    // MARK: - Body

    var body: some View {
        let summary = ask.subagentSummary(for: thread.id)
        if summary.showsPanel {
            // While the chat itself works, its timeline shows the subagents that need nothing.
            let items = ask.subagents(of: thread.id).filter { thread.isRunning ? $0.needsApproval : $0.isActive }
            let jobs = thread.isRunning ? [] : ask.awaitedBackgroundTasks(for: thread.id)
            let canExpand = !items.isEmpty || !jobs.isEmpty
            let isExpanded = canExpand && (isExpandedOverride ?? summary.hasChildPendingApproval)
            VStack(alignment: .leading, spacing: 0) {
                header(summary: summary, items: items, jobs: jobs, isExpanded: canExpand ? isExpanded : nil)
                if isExpanded {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(items) { subagentRow($0) }
                        ForEach(jobs) { backgroundJobRow($0) }
                    }
                    .padding(.bottom, 6)
                    .transition(OrbitAskWorkTimelineView.reveal(reduceMotion: reduceMotion))
                }
            }
            .padding(.horizontal, 12)
            .background(.fill.quaternary, in: Self.shape)
            .clipShape(Self.shape)
            .onChange(of: summary.hasChildPendingApproval) { _, needsApproval in
                guard needsApproval else { return }
                withAnimation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion)) {
                    isExpandedOverride = nil
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("orbit-ask-subagents-panel")
        }
    }

    // MARK: - Actions - Header

    /// `Waiting · <title>  <clock>  Stop  ›`, where all but Stop opens and closes the list.
    private func header(
        summary: AskSessionStore.AskSubagentSummary, items: [AskSessionStore.AskSubagentItem],
        jobs: [AskPendingBackgroundTask], isExpanded: Bool?
    ) -> some View {
        let toggle = {
            guard let isExpanded else { return }
            withAnimation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion)) {
                isExpandedOverride = !isExpanded
            }
        }
        return HStack(spacing: 8) {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    headerMark(summary: summary, items: items, jobs: jobs)
                        .frame(width: OrbitAskStepMetrics.iconWidth)
                    Text(verbatim: headerTitle(summary: summary, items: items)).fontWeight(.medium).fixedSize()
                    if !summary.hasChildPendingApproval {
                        Text(verbatim: "· \(waitedFor(items: items, jobs: jobs))").foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                }
                .font(OrbitAskStepMetrics.font)
                .lineLimit(1)
                .frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded.map { Text($0 ? "Expanded" : "Collapsed") } ?? Text(verbatim: ""))

            if let start = summary.waitingSince {
                clock(since: start)
            }
            if summary.isWaitingForBackground, ask.canCancelPendingWork(in: thread) {
                Button("Stop") { ask.cancelAllPendingWork(in: thread.id) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Stop waiting subagents and background work")
                    .accessibilityIdentifier("orbit-ask-cancel-background")
            }
            if let isExpanded {
                Button(action: toggle) {
                    OrbitAskChevron(isOpen: isExpanded)
                        .frame(width: 12, height: 24)
                        .contentShape(Rectangle().inset(by: OrbitAskStepMetrics.touchInset))
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
            }
        }
    }

    private func headerMark(
        summary: AskSessionStore.AskSubagentSummary, items: [AskSessionStore.AskSubagentItem],
        jobs: [AskPendingBackgroundTask]
    ) -> some View {
        let source = items.isEmpty ? jobs.first?.source ?? .backgroundTask : .delegatedTask
        let needsApproval = summary.hasChildPendingApproval
        return Image(systemName: needsApproval ? "exclamationmark.circle.fill" : source.symbol)
            .foregroundStyle(
                needsApproval
                    ? AnyShapeStyle(BrowserAskLifecycleState.Tone.warning.color)
                    : AnyShapeStyle(OrbitAskStepMetrics.quiet))
    }

    private func headerTitle(
        summary: AskSessionStore.AskSubagentSummary, items: [AskSessionStore.AskSubagentItem]
    ) -> String {
        guard summary.hasChildPendingApproval else { return String(localized: "Waiting") }
        let count = items.count(where: \.needsApproval)
        return count > 1
            ? String(localized: "\(count) subagents need approval") : String(localized: "Subagent needs approval")
    }

    private func waitedFor(items: [AskSessionStore.AskSubagentItem], jobs: [AskPendingBackgroundTask]) -> String {
        if items.count > 1 { return String(localized: "\(items.count) subagents") }
        if let only = items.first { return only.displayTitle }
        guard let first = jobs.first else { return String(localized: "background work") }
        return jobs.count > 1 ? "\(first.title) +\(jobs.count - 1)" : first.title
    }

    // MARK: - Actions - Rows

    private func subagentRow(_ item: AskSessionStore.AskSubagentItem) -> some View {
        HStack(spacing: 8) {
            OrbitAskChatRow(item, actions: OrbitAskStepActions(ask: ask, openChat: onOpenChat))
            if thread.hostDeviceID == nil || item.isLiveThread {
                stopButton("Stop Subagent") { ask.cancelSubagent(childThreadID: item.childThreadID) }
            }
        }
    }

    private func backgroundJobRow(_ job: AskPendingBackgroundTask) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: job.source.symbol)
                    .foregroundStyle(OrbitAskStepMetrics.quiet)
                    .frame(width: OrbitAskStepMetrics.iconWidth)
                Text(verbatim: job.title)
                Spacer(minLength: 6)
            }
            .font(OrbitAskStepMetrics.font)
            .lineLimit(1)
            .frame(minHeight: OrbitAskStepMetrics.rowHeight)
            clock(since: job.startedAt)
            if thread.hostDeviceID == nil {
                stopButton("Stop \(job.title)") { ask.cancelBackgroundTask(id: job.id, in: thread.id) }
            }
        }
    }

    private func clock(since start: Date) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(verbatim: AskSessionStore.elapsedClock(since: start, relativeTo: context.date))
                .monospacedDigit()
        }
        .font(.orbitAsk(11.5, iOS: .caption))
        .foregroundStyle(.secondary)
        .fixedSize()
    }

    private func stopButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "stop.fill")
                .font(.orbitAsk(9, weight: .bold, iOS: .caption2))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .background(.fill.tertiary, in: Circle())
                .contentShape(Rectangle().inset(by: OrbitAskStepMetrics.touchInset))
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }
}

/// The footer below the last turn on Mac, iPhone and iPad, so there is never a second waiting banner.
struct OrbitAskWaitingForBackgroundRow: View {
    // MARK: - Variables

    let thread: BrowserAskThread
    let ask: AskSessionStore
    var onOpenChat: ((UUID) -> Void)?

    // MARK: - Body

    var body: some View {
        OrbitAskSubagentsPanel(thread: thread, ask: ask, onOpenChat: onOpenChat)
    }
}
