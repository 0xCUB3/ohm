import SwiftUI

/// Simple, T3-Code-style collapsible inline panel showing delegated subagents and
/// awaited background jobs for the parent chat. Shared across Mac, iPhone, and iPad.
struct OrbitAskSubagentsPanel: View {
    // MARK: - Variables

    let thread: BrowserAskThread
    let ask: AskSessionStore
    var onOpenChat: ((UUID) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpandedOverride: Bool?

    private var subagents: [AskSessionStore.AskSubagentItem] {
        ask.subagents(of: thread.id)
    }

    private var backgroundTasks: [AskPendingBackgroundTask] {
        ask.awaitedBackgroundTasks(for: thread.id)
    }

    private var summary: AskSessionStore.AskSubagentSummary {
        ask.subagentSummary(for: thread.id)
    }

    private var hasActiveWork: Bool {
        summary.activeCount > 0 || !backgroundTasks.isEmpty || summary.isWaitingForBackground
    }

    private var isExpanded: Bool {
        isExpandedOverride ?? (needsApprovalCount > 0)
    }

    private var earliestActiveStart: Date? {
        if let waitingSince = summary.waitingSince { return waitingSince }
        let starts =
            subagents.filter(\.isActive).compactMap(\.startedAt)
            + backgroundTasks.map(\.startedAt)
        return starts.min()
    }

    private var needsApprovalCount: Int {
        subagents.count(where: \.needsApproval)
    }

    private var failedCount: Int {
        subagents.count { $0.status == "failed" }
    }

    // MARK: - Body

    var body: some View {
        let items = subagents
        let jobs = backgroundTasks
        if !items.isEmpty || !jobs.isEmpty || summary.isWaitingForBackground {
            VStack(alignment: .leading, spacing: 0) {
                header(items: items, jobs: jobs)
                if isExpanded {
                    Divider()
                    VStack(spacing: 0) {
                        ForEach(items) { item in
                            subagentRow(item)
                            if item.id != items.last?.id || !jobs.isEmpty {
                                Divider().padding(.leading, 30)
                            }
                        }
                        ForEach(jobs) { job in
                            backgroundJobRow(job)
                            if job.id != jobs.last?.id {
                                Divider().padding(.leading, 30)
                            }
                        }
                    }
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .asymmetric(
                                insertion: .opacity.combined(
                                    with: .scale(scale: OhmMotion.entranceScale, anchor: .top)),
                                removal: .opacity))
                }
            }
            .background(
                .fill.quaternary.opacity(0.65),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(.separator.opacity(0.6), lineWidth: 0.5)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .onChange(of: hasActiveWork) { wasActive, isNowActive in
                if wasActive && !isNowActive {
                    withAnimation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion)) {
                        isExpandedOverride = false
                    }
                } else if !wasActive && isNowActive, needsApprovalCount > 0 {
                    withAnimation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion)) {
                        isExpandedOverride = true
                    }
                }
            }
            .accessibilityIdentifier("orbit-ask-subagents-panel")
        }
    }

    // MARK: - Actions - Header

    private func header(
        items: [AskSessionStore.AskSubagentItem],
        jobs: [AskPendingBackgroundTask]
    ) -> some View {
        let isWaitingOrActive = hasActiveWork
        let status = headerStatusText(items: items, jobs: jobs)
        return HStack(spacing: 8) {
            Button {
                withAnimation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion)) {
                    isExpandedOverride = !isExpanded
                }
            } label: {
                HStack(spacing: 6) {
                    headerStatusMark(items: items, jobs: jobs)
                    HStack(spacing: 4) {
                        Text(verbatim: status.lead)
                            .fontWeight(.medium)
                            .foregroundStyle(needsApprovalCount > 0 ? Color.primary : Color.primary)
                        if let detail = status.detail, !detail.isEmpty {
                            Text(verbatim: "· \(detail)")
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .font(.orbitAsk(12, weight: .regular, iOS: .subheadline))
                .lineLimit(1)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(Text(isExpanded ? "Expanded" : "Collapsed"))

            if isWaitingOrActive, let start = earliestActiveStart {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(verbatim: AskSessionStore.elapsedClock(since: start, relativeTo: context.date))
                        .font(.orbitAsk(11.5, weight: .regular, iOS: .caption))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .fixedSize()
                }
            }

            Button {
                withAnimation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion)) {
                    isExpandedOverride = !isExpanded
                }
            } label: {
                Text(isExpanded ? "Hide" : "Details")
                    .font(.orbitAsk(11.5, weight: .medium, iOS: .caption))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("orbit-ask-subagents-details")

            if isWaitingOrActive && ask.canCancelPendingWork(in: thread) {
                Button {
                    ask.cancelAllPendingWork(in: thread.id)
                } label: {
                    Text("Stop")
                        .font(.orbitAsk(11.5, weight: .medium, iOS: .caption))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Stop waiting subagents and background work")
                .accessibilityIdentifier("orbit-ask-cancel-background")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func headerStatusMark(
        items: [AskSessionStore.AskSubagentItem],
        jobs: [AskPendingBackgroundTask]
    ) -> some View {
        if needsApprovalCount > 0 {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.orbitAsk(12, iOS: .caption))
                .foregroundStyle(BrowserAskLifecycleState.Tone.warning.color)
        } else if hasActiveWork {
            let activeSubagents = items.count(where: \.isActive)
            if activeSubagents > 0 {
                Image(systemName: "arrow.triangle.branch")
                    .font(.orbitAsk(11.5, weight: .medium, iOS: .caption))
                    .foregroundStyle(.secondary)
            } else if let firstJob = jobs.first {
                Image(systemName: sourceSymbol(for: firstJob.source))
                    .font(.orbitAsk(11.5, weight: .medium, iOS: .caption))
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: "terminal")
                    .font(.orbitAsk(11.5, weight: .medium, iOS: .caption))
                    .foregroundStyle(.secondary)
            }
        } else if failedCount > 0 {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.orbitAsk(11.5, iOS: .caption))
                .foregroundStyle(BrowserAskLifecycleState.Tone.danger.color)
        } else {
            Image(systemName: "checkmark.circle.fill")
                .font(.orbitAsk(11.5, iOS: .caption))
                .foregroundStyle(.secondary)
        }
    }

    private func sourceSymbol(for source: AskWakeSource) -> String {
        switch source {
        case .delegatedTask: "arrow.triangle.branch"
        case .backgroundTask: "terminal"
        case .monitor: "eye"
        case .scheduledTask: "clock"
        case .system: "arrow.triangle.2.circlepath"
        }
    }

    private func headerStatusText(
        items: [AskSessionStore.AskSubagentItem],
        jobs: [AskPendingBackgroundTask]
    ) -> (lead: String, detail: String?) {
        if needsApprovalCount > 0 {
            let label =
                needsApprovalCount == 1
                ? String(localized: "Subagent needs approval")
                : String(localized: "\(needsApprovalCount) subagents need approval")
            return (label, nil)
        }
        let activeItems = items.filter(\.isActive)
        if !thread.isRunning, summary.isWaitingForBackground {
            if activeItems.count == 1, let only = activeItems.first {
                return (String(localized: "Waiting"), only.displayTitle)
            }
            if activeItems.count > 1 {
                return (String(localized: "Waiting"), String(localized: "\(activeItems.count) subagents"))
            }
            if let first = jobs.first {
                let extra = jobs.count - 1
                let detail = extra > 0 ? "\(first.title) +\(extra)" : first.title
                return (String(localized: "Waiting"), detail)
            }
            return (String(localized: "Waiting"), String(localized: "background work"))
        }
        if !activeItems.isEmpty {
            if activeItems.count == 1, let only = activeItems.first {
                return (String(localized: "Working"), only.displayTitle)
            }
            let detail =
                activeItems.count < items.count
                ? String(localized: "\(activeItems.count) of \(items.count) subagents")
                : String(localized: "\(activeItems.count) subagents")
            return (String(localized: "Working"), detail)
        }
        if !items.isEmpty {
            if failedCount > 0 {
                let lead =
                    items.count == 1
                    ? String(localized: "1 subagent")
                    : String(localized: "\(items.count) subagents")
                return (lead, String(localized: "\(failedCount) failed"))
            }
            let lead =
                items.count == 1
                ? String(localized: "1 subagent finished")
                : String(localized: "\(items.count) subagents finished")
            return (lead, nil)
        }
        if let first = jobs.first {
            let extra = jobs.count - 1
            let detail = extra > 0 ? "\(first.title) +\(extra)" : first.title
            return (String(localized: "Waiting"), detail)
        }
        return (String(localized: "Subagents"), nil)
    }

    // MARK: - Actions - Subagent Row

    private func subagentRow(_ item: AskSessionStore.AskSubagentItem) -> some View {
        let canOpen = item.isLiveThread && onOpenChat != nil
        return HStack(spacing: 8) {
            Button {
                if canOpen { onOpenChat?(item.childThreadID) }
            } label: {
                HStack(spacing: 8) {
                    OrbitProviderIcon(
                        providerID: item.providerID, fallbackSymbol: "person.2", size: 15,
                        muted: !item.isActive)
                    Text(verbatim: item.displayTitle)
                        .font(.orbitAsk(12.5, iOS: .subheadline))
                        .foregroundStyle(item.isActive ? .primary : .secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 6)
                    subagentStatusBadge(item)
                    if canOpen {
                        Image(systemName: "chevron.right")
                            .font(.orbitAsk(10, weight: .semibold, iOS: .caption2))
                            .foregroundStyle(.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canOpen)
            .accessibilityElement(children: .combine)

            if item.isActive && (thread.hostDeviceID == nil || item.isLiveThread) {
                Button {
                    ask.cancelSubagent(childThreadID: item.childThreadID)
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.orbitAsk(9, weight: .bold, iOS: .caption2))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(.fill.tertiary, in: Circle())
                }
                .buttonStyle(.plain)
                .help("Stop Subagent")
                .accessibilityLabel("Stop Subagent")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func subagentStatusBadge(_ item: AskSessionStore.AskSubagentItem) -> some View {
        let tone: BrowserAskLifecycleState.Tone =
            item.needsApproval
            ? .warning
            : (item.status == "failed" ? .danger : (item.isActive ? .working : .neutral))
        return HStack(spacing: 4) {
            if item.isActive && !item.needsApproval {
                OrbitQuietProgressRing(size: 9)
            }
            if item.isActive, !item.needsApproval, let start = item.startedAt {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(
                        verbatim: AskSessionStore.elapsedClock(since: start, relativeTo: context.date)
                    )
                    .monospacedDigit()
                }
            } else {
                Text(verbatim: statusText(for: item))
            }
        }
        .font(.orbitAsk(11, weight: .medium, iOS: .caption))
        .foregroundStyle(tone == .neutral ? AnyShapeStyle(.tertiary) : AnyShapeStyle(tone.color))
        .fixedSize()
    }

    private func statusText(for item: AskSessionStore.AskSubagentItem) -> String {
        if item.needsApproval { return String(localized: "Needs approval") }
        return switch item.status {
        case "running": String(localized: "Working")
        case "waiting_for_approval": String(localized: "Needs approval")
        case "done": String(localized: "Done")
        case "failed": String(localized: "Failed")
        case "cancelled": String(localized: "Stopped")
        default: item.state.title
        }
    }

    // MARK: - Actions - Background Job Row

    private func backgroundJobRow(_ job: AskPendingBackgroundTask) -> some View {
        let symbol = sourceSymbol(for: job.source)
        return HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.orbitAsk(11.5, iOS: .caption))
                .foregroundStyle(.secondary)
                .frame(width: 15)
            Text(verbatim: job.title)
                .font(.orbitAsk(12.5, iOS: .subheadline))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 6)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(verbatim: AskSessionStore.elapsedClock(since: job.startedAt, relativeTo: context.date))
                    .font(.orbitAsk(11, weight: .medium, iOS: .caption))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .fixedSize()
            }
            if thread.hostDeviceID == nil {
                Button {
                    ask.cancelBackgroundTask(id: job.id, in: thread.id)
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.orbitAsk(9, weight: .bold, iOS: .caption2))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(.fill.tertiary, in: Circle())
                }
                .buttonStyle(.plain)
                .help("Stop")
                .accessibilityLabel("Stop \(job.title)")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}

/// Unified footer slot rendered below the last turn on Mac, iPhone, and iPad.
/// Delegates directly to `OrbitAskSubagentsPanel` so there is never a duplicate waiting banner.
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
