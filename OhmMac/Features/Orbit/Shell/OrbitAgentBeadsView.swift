import AppKit
import Observation
import OhmCore
import SwiftUI

/// Shared state for Topbar/Sidebar `OrbitAgentBeadsButton` and its native popover.
/// Reads directly from `AskSessionStore`'s single thread lifecycle state machine
/// (`needsInput`, `working`, `failed`, `unreadDone`) with zero separate read/acknowledge state.
@Observable
@MainActor
final class OrbitAgentBeadsController {
    // MARK: - Variables

    var isPresented = false
    @ObservationIgnored var onOpenInDrawer: ((UUID) -> Void)?
    @ObservationIgnored var onOpenInTab: ((UUID) -> Void)?

    // MARK: - Actions - Status

    func statusSummaries(in ask: AskSessionStore?, currentSpaceID: UUID?) -> [AskShellThreadSummary] {
        ask?.shellStatusSummaries(in: currentSpaceID) ?? []
    }

    func close() {
        isPresented = false
    }

    /// Consistent thread title used uniformly across status popovers and approvals.
    static func taskTag(for thread: BrowserAskThread) -> String {
        let raw = (thread.title.isEmpty ? (thread.turns.last?.prompt ?? "Agents") : thread.title)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? "Agents" : raw
    }
}

/// Toolbar and sidebar button for Ask's live chats, present only while one works, waits, failed or
/// finished unseen, as Safari's Downloads button is. Its symbol says which, most urgent first, and its popover opens
/// only when the person presses it.
struct OrbitAgentBeadsButton: View {
    // MARK: - Variables

    let ohm: OhmIntelligenceHost?
    let controller: OrbitAgentBeadsController
    let currentSpaceID: UUID?
    var arrowEdge: Edge = .bottom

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
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
                }
                .help(label)
                .ohmPopover(isPresented: isPopoverPresented, arrowEdge: arrowEdge) { popover }
                .accessibilityIdentifier("orbit-agent-beads")
                .accessibilityLabel(label)
            }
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
/// the corner, rows of two lines between hairlines, and one filled symbol on the trailing side.
private struct OrbitAgentBeadsPopover: View {
    // MARK: - Variables

    let summaries: [AskShellThreadSummary]
    let ask: AskSessionStore
    let currentSpaceID: UUID?
    let controller: OrbitAgentBeadsController

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The popover's own window, by identity so the popover doesn't keep it alive.
    @State private var window: ObjectIdentifier?
    @State private var isOnScreen = true

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            Text("Agents")
                .fontWeight(.semibold)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .overlay(alignment: .trailing) {
                    if summaries.count(where: \.canSettle) > 1 {
                        Button("Settle Done") {
                            ask.settleAllDone(in: currentSpaceID)
                            closeIfEmpty()
                        }
                        .controlSize(.small)
                        .padding(.trailing, 10)
                    }
                }
            Divider()

            if summaries.isEmpty {
                ContentUnavailableView("No Active Agents", systemImage: "sparkles")
                    .controlSize(.small)
                    .padding(.vertical, 12)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(summaries) { summary in
                            VStack(spacing: 0) {
                                if summary.id != summaries.first?.id { Divider().padding(.leading, 44) }
                                OrbitAgentBeadRow(
                                    threadID: summary.id,
                                    ask: ask,
                                    controller: controller,
                                    onCloseIfEmpty: closeIfEmpty
                                )
                            }
                            .transition(.opacity)
                        }
                    }
                    .animation(
                        OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: summaries.map(\.id))
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 383)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 13))
        .frame(width: 340)
        .environment(\.orbitAgentTimersRun, isOnScreen)
        .background {
            BrowserMacWindowAttachment(
                attach: { window = ObjectIdentifier($0) }, focusChanged: { _ in }, close: {})
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { note in
            guard let changed = note.object as? NSWindow, ObjectIdentifier(changed) == window else { return }
            let isVisible = changed.occlusionState.contains(.visible)
            if isOnScreen != isVisible { isOnScreen = isVisible }
        }
    }

    // MARK: - Actions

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
            let agents = ask.subagents(of: threadID).filter(\.isActive)
            VStack(spacing: 0) {
                chat(thread, agentCount: agents.count)
                card(for: thread)
                ForEach(agents) { agent($0) }
            }
            .padding(.bottom, agents.isEmpty ? 0 : 6)
        }
    }

    // MARK: - Actions - Rows

    private func chat(_ thread: BrowserAskThread, agentCount: Int) -> some View {
        let state = ask.effectiveLifecycleState(of: thread)
        return Button {
            open(thread.id)
        } label: {
            HStack(spacing: 8) {
                OrbitProviderIcon(providerID: thread.providerID ?? thread.turns.last?.providerID, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: OrbitAgentInsight.title(OrbitAgentBeadsController.taskTag(for: thread)))
                            .fontWeight(.medium)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        OrbitAgentTimer(
                            turn: thread.turns.last,
                            since: thread.isRunning ? nil : ask.waitingSince(for: thread.id)
                        )
                        .font(.system(size: 11))
                    }
                    OrbitAgentActivity(
                        thread: thread, state: state, agentCount: agentCount,
                        job: ask.awaitedBackgroundTasks(for: thread.id).first?.title, place: ask.place(of: thread)
                    )
                    .font(.system(size: 11.5))
                }
            }
            .padding(.leading, 6)
            .padding(.trailing, 32)
            .padding(.vertical, 8)
            .contentShape(OrbitSidebarMetrics.rowShape)
        }
        .buttonStyle(SidebarActionStyle())
        .help("Open Chat")
        .overlay(alignment: .trailing) { action(for: thread).buttonStyle(.plain).padding(.trailing, 8) }
        .padding(.horizontal, 4)
        .contextMenu {
            Group {
                sidebarButton(thread.id)
                Divider()
                if ask.canSettle(thread) {
                    Button("Settle", systemImage: "checkmark.circle") { settle(thread.id) }
                } else if thread.isRunning {
                    Button("Stop", systemImage: "stop.circle") { ask.stop(thread.id) }
                } else if ask.canCancelPendingWork(in: thread) {
                    Button("Cancel", systemImage: "stop.circle") { ask.cancelAllPendingWork(in: thread.id) }
                }
            }
            .labelStyle(.titleAndIcon)
        }
    }

    @ViewBuilder
    private func action(for thread: BrowserAskThread) -> some View {
        if ask.canSettle(thread) {
            PopoverRowButton(title: "Settle", symbol: "checkmark.circle.fill") { settle(thread.id) }
        } else if thread.isRunning {
            PopoverRowButton(title: "Stop", symbol: "stop.circle.fill") { ask.stop(thread.id) }
        } else if ask.canCancelPendingWork(in: thread) {
            PopoverRowButton(title: "Cancel", symbol: "stop.circle.fill") { ask.cancelAllPendingWork(in: thread.id) }
        }
    }

    /// One agent at work for the chat above it, on a single line.
    @ViewBuilder
    private func agent(_ item: AskSessionStore.AskSubagentItem) -> some View {
        let child = ask.namedChat(item.childThreadID)
        Button {
            if let child { open(child.id) }
        } label: {
            HStack(spacing: 6) {
                OrbitProviderIcon(providerID: item.providerID, fallbackSymbol: "person.2", size: 14)
                HStack(spacing: 0) {
                    Text(verbatim: OrbitAgentInsight.title(item.title))
                    Text(verbatim: " · \(OrbitAgentInsight.summary(of: item, child: child, in: ask))").foregroundStyle(
                        .secondary)
                }
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                OrbitAgentTimer(since: item.startedAt).font(.system(size: 11))
            }
            .font(.system(size: 11.5))
            .padding(.leading, 6)
            .padding(.trailing, 32)
            .frame(height: 24)
            .contentShape(OrbitSidebarMetrics.rowShape)
        }
        .buttonStyle(SidebarActionStyle())
        .disabled(child == nil)
        .help("Open Chat")
        .overlay(alignment: .trailing) {
            if child != nil || ask.thread(threadID)?.hostDeviceID == nil {
                PopoverRowButton(title: "Stop Subagent", symbol: "stop.circle.fill") {
                    ask.cancelSubagent(childThreadID: item.childThreadID)
                }
                .imageScale(.small)
                .buttonStyle(.plain)
                .padding(.trailing, 9)
            }
        }
        .padding(.leading, 38)
        .padding(.trailing, 4)
        .contextMenu {
            Group {
                if let child { sidebarButton(child.id) }
                if child != nil || ask.thread(threadID)?.hostDeviceID == nil {
                    Button("Stop Subagent", systemImage: "stop.circle") {
                        ask.cancelSubagent(childThreadID: item.childThreadID)
                    }
                }
            }
            .labelStyle(.titleAndIcon)
        }
        if let child { card(for: child) }
    }

    @ViewBuilder
    private func card(for thread: BrowserAskThread) -> some View {
        if let approval = thread.pendingApproval {
            OrbitApprovalCard(
                approval: OrbitAgentInsight.droppingRepeats(in: approval), thread: thread, ask: ask, hasSurface: false,
                accessibilityPrefix: "orbit-agent-approval",
                willPickFolder: { controller.close() }
            )
            .id(approval.id)
            .controlSize(.small)
            .padding(.leading, 44)
            .padding(.trailing, 12)
            .padding(.top, 2)
            .padding(.bottom, 10)
        }
    }

    private func sidebarButton(_ id: UUID) -> some View {
        Button("Open in Sidebar", systemImage: "sidebar.right") {
            controller.close()
            controller.onOpenInDrawer?(id)
        }
    }

    // MARK: - Actions

    private func open(_ id: UUID) {
        controller.close()
        controller.onOpenInTab?(id)
    }

    private func settle(_ id: UUID) {
        ask.settleThread(id)
        onCloseIfEmpty()
    }
}
