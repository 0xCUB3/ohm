import AppKit
import Observation
import SwiftUI

/// Shared state for Topbar/Sidebar `OrbitAgentBeadsButton` and its native popover.
/// Reads directly from `AskSessionStore`'s single thread lifecycle state machine
/// (`needsInput`, `working`, `failed`, `unreadDone`) with zero separate read/acknowledge state.
@Observable
@MainActor
final class OrbitAgentBeadsController {
    // MARK: - Variables

    var isPresented = false
    var lastAutoPoppedApprovalID: UUID?
    @ObservationIgnored var onOpenInDrawer: ((UUID) -> Void)?
    @ObservationIgnored var onOpenInTab: ((UUID) -> Void)?

    // MARK: - Actions - Status

    func statusThreads(in ask: AskSessionStore?, currentSpaceID: UUID?) -> [BrowserAskThread] {
        ask?.shellStatusThreads(in: currentSpaceID) ?? []
    }

    func statusSummaries(in ask: AskSessionStore?, currentSpaceID: UUID?) -> [AskShellThreadSummary] {
        ask?.shellStatusSummaries(in: currentSpaceID) ?? []
    }

    func close() {
        isPresented = false
    }

    /// Consistent thread title used uniformly across status popovers and approvals.
    static func taskTag(for thread: BrowserAskThread) -> String {
        let raw = (thread.title.isEmpty ? (thread.turns.last?.prompt ?? "Ask") : thread.title)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? "Ask" : raw
    }
}

/// Toolbar and sidebar button for Ask's live chats, present only while one works, waits, failed or
/// finished unseen, as Safari's Downloads button is. Its symbol says which, most urgent first.
struct OrbitAgentBeadsButton: View {
    // MARK: - Variables

    let ohm: OhmIntelligenceHost?
    let controller: OrbitAgentBeadsController
    let activeDrawerThreadID: UUID?
    let currentSpaceID: UUID?

    private var ask: AskSessionStore? {
        ohm?.intelligence?.ask
    }

    private var statusSummaries: [AskShellThreadSummary] {
        controller.statusSummaries(in: ask, currentSpaceID: currentSpaceID)
    }

    /// Whether a chat calls for it.
    var isShown: Bool {
        !statusSummaries.isEmpty || controller.isPresented
    }

    private var isPopoverPresented: Binding<Bool> {
        Binding(
            get: { isShown && controller.isPresented },
            set: { controller.isPresented = $0 }
        )
    }

    // MARK: - Body

    var body: some View {
        let summaries = statusSummaries
        let pending = summaries.first { $0.pendingApprovalID != nil }
            .flatMap { summary in summary.pendingApprovalID.map { (threadID: summary.id, approvalID: $0) } }
        Group {
            if !summaries.isEmpty || controller.isPresented {
                let top = summaries.first?.lifecycleState ?? .unreadDone
                let label = top.summaryLabel(count: summaries.count { $0.lifecycleState == top })
                Button(action: press) {
                    Label {
                        Text(verbatim: label)
                    } icon: {
                        OrbitAskStatusMark(state: top).accessibilityHidden(true)
                    }
                    .labelStyle(.iconOnly)
                    .font(.system(size: 15))
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(label)
                .ohmPopover(isPresented: isPopoverPresented, arrowEdge: .bottom) { popover }
                .accessibilityIdentifier("orbit-agent-beads")
                .accessibilityLabel(label)
            }
        }
        // The toolbar has the button only while it shows, which an approval can be the reason for.
        .onChange(of: pending?.approvalID, initial: true) { _, approvalID in
            guard let approvalID, approvalID != controller.lastAutoPoppedApprovalID,
                let threadID = pending?.threadID, activeDrawerThreadID != threadID
            else { return }
            controller.lastAutoPoppedApprovalID = approvalID
            controller.isPresented = true
        }
    }

    // MARK: - Actions - Popover

    func press() {
        OrbitHaptics.alignment()
        controller.isPresented.toggle()
    }

    @ViewBuilder var popover: some View {
        if let ask {
            OrbitAgentBeadsPopover(
                summaries: statusSummaries,
                ask: ask,
                currentSpaceID: currentSpaceID,
                controller: controller
            )
            .accessibilityIdentifier("orbit-agent-beads-card")
        }
    }
}

/// Live chats in the shape of Safari's Downloads popover: a centered title with the bulk action in
/// the corner, 13 and 11 pt rows, and one filled symbol on the trailing side.
private struct OrbitAgentBeadsPopover: View {
    // MARK: - Variables

    let summaries: [AskShellThreadSummary]
    let ask: AskSessionStore
    let currentSpaceID: UUID?
    let controller: OrbitAgentBeadsController

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            Text("Agents")
                .frame(maxWidth: .infinity)
                .frame(height: 24)
                .overlay(alignment: .trailing) {
                    if summaries.count(where: \.canSettle) > 1 {
                        Button("Settle Done") {
                            ask.settleAllDone(in: currentSpaceID)
                            closeIfEmpty()
                        }
                    }
                }
                .padding(8)

            if summaries.isEmpty {
                ContentUnavailableView("No Active Agents", systemImage: "sparkles")
                    .controlSize(.small)
                    .padding(.vertical, 12)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(summaries) { summary in
                            OrbitAgentBeadRow(
                                threadID: summary.id,
                                ask: ask,
                                controller: controller,
                                onCloseIfEmpty: closeIfEmpty
                            )
                        }
                    }
                    .padding(.bottom, 10)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 420)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 13))
        .frame(width: 320)
    }

    private func closeIfEmpty() {
        if controller.statusSummaries(in: ask, currentSpaceID: currentSpaceID).isEmpty { controller.close() }
    }
}

/// Reads the live thread only while the popover is open so streaming deltas never invalidate the button or shell.
private struct OrbitAgentBeadRow: View {
    // MARK: - Variables

    let threadID: UUID
    let ask: AskSessionStore
    let controller: OrbitAgentBeadsController
    let onCloseIfEmpty: () -> Void

    // MARK: - Body

    var body: some View {
        if let thread = ask.thread(threadID) {
            row(thread)
        }
    }

    // MARK: - Actions - Rows

    private func row(_ thread: BrowserAskThread) -> some View {
        let host = thread.hostDeviceID != nil ? ask.host(of: thread).flatMap { $0.isLocal ? nil : $0 } : nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Button {
                    controller.close()
                    controller.onOpenInTab?(thread.id)
                } label: {
                    HStack(spacing: 8) {
                        OrbitProviderIcon(
                            providerID: thread.providerID ?? thread.turns.last?.providerID, size: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: OrbitAgentBeadsController.taskTag(for: thread))
                                .lineLimit(1)
                                .truncationMode(.tail)
                            HStack(spacing: 4) {
                                let state = ask.effectiveLifecycleState(of: thread)
                                if state != .unreadDone {
                                    OrbitAskStatusMark(state: state)
                                }
                                Text(verbatim: detail(for: thread, state: state))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 2)
                                if state == .working, let turn = thread.runningTurn {
                                    TimelineView(.periodic(from: .now, by: 1)) { context in
                                        Text(verbatim: elapsed(for: turn, now: context.date))
                                            .monospacedDigit()
                                            .foregroundStyle(.tertiary)
                                            .layoutPriority(1)
                                    }
                                } else if state == .waiting, let since = ask.waitingSince(for: thread.id) {
                                    TimelineView(.periodic(from: .now, by: 15)) { context in
                                        Text(
                                            verbatim: BrowserAskThread.shortElapsed(
                                                since: since, relativeTo: context.date)
                                        )
                                        .monospacedDigit()
                                        .foregroundStyle(.tertiary)
                                        .layoutPriority(1)
                                    }
                                }
                                if let host {
                                    Image(systemName: host.isReachable ? host.symbol : "wifi.slash")
                                        .imageScale(.small)
                                        .help(host.name)
                                        .accessibilityLabel(host.name)
                                }
                            }
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 6)
                    .frame(minHeight: 44)
                    .contentShape(OrbitSidebarMetrics.rowShape)
                }
                .buttonStyle(SidebarActionStyle())
                .help("Open Chat")

                if ask.canSettle(thread) {
                    PopoverRowButton(title: "Settle", symbol: "checkmark.circle.fill") {
                        ask.settleThread(thread.id)
                        onCloseIfEmpty()
                    }
                    .buttonStyle(.plain)
                } else if thread.isRunning, thread.pendingApproval == nil {
                    PopoverRowButton(title: "Stop", symbol: "stop.circle.fill") { ask.stop(thread.id) }
                        .buttonStyle(.plain)
                } else if ask.isWaitingForBackgroundWork(for: thread.id) {
                    PopoverRowButton(title: "Cancel", symbol: "stop.circle.fill") {
                        ask.cancelAllPendingWork(in: thread.id)
                    }
                    .buttonStyle(.plain)
                }
            }

            if let approval = thread.pendingApproval {
                OrbitApprovalCard(
                    approval: approval, thread: thread, ask: ask, hasSurface: false,
                    accessibilityPrefix: "orbit-agent-approval",
                    willPickFolder: { controller.close() }
                )
                .id(approval.id)
                .padding(.leading, 38)
                .padding(.trailing, 6)
                .padding(.bottom, 10)
            }
        }
        .padding(.horizontal, 10)
        .contextMenu {
            Group {
                Button("Open in Sidebar", systemImage: "sidebar.right") {
                    controller.close()
                    controller.onOpenInDrawer?(thread.id)
                }
                Divider()
                if ask.canSettle(thread) {
                    Button("Settle", systemImage: "checkmark.circle") {
                        ask.settleThread(thread.id)
                        onCloseIfEmpty()
                    }
                } else if thread.isRunning {
                    Button("Stop", systemImage: "stop.circle") { ask.stop(thread.id) }
                } else if ask.isWaitingForBackgroundWork(for: thread.id) {
                    Button("Cancel", systemImage: "stop.circle") { ask.cancelAllPendingWork(in: thread.id) }
                }
            }
            .labelStyle(.titleAndIcon)
        }
    }

    /// What the chat is doing, or what it last said.
    private func detail(for thread: BrowserAskThread, state: BrowserAskLifecycleState) -> String {
        if state == .waiting {
            let subagents = ask.subagentSummary(for: thread.id)
            if subagents.activeCount > 0 {
                return subagents.activeCount == 1
                    ? String(localized: "Waiting for 1 subagent")
                    : String(localized: "Waiting for \(subagents.activeCount) subagents")
            }
            return String(localized: "Waiting")
        }
        guard state == .unreadDone else {
            return (thread.pendingApproval == nil && !ask.hasChildPendingApproval(for: thread.id))
                ? thread.shortLiveSummary : state.title
        }
        let reply = thread.turns.last?.plainReply ?? ""
        return reply.isEmpty ? state.title : reply
    }

    private func elapsed(for turn: BrowserAskTurn, now: Date) -> String {
        let total = max(1, Int(turn.worked(until: now).rounded()))
        if total < 60 { return "\(total)s" }
        let mins = total / 60
        let secs = total % 60
        return secs == 0 ? "\(mins)m" : "\(mins)m \(secs)s"
    }
}
