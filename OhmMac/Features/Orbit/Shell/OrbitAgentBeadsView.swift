import AppKit
import Observation
import SwiftUI

/// Identifies which shell chrome container hosts an `OrbitAgentBeadsButton` so only
/// the active visible anchor presents the native popover (never the clipped hidden sidebar).
enum OrbitAgentBeadsHost: Equatable {
    case topbar
    case dockedSidebar
    case edgePeekSidebar
}

extension EnvironmentValues {
    @Entry var orbitAgentBeadsHost: OrbitAgentBeadsHost = .topbar
}

/// Shared state for Topbar/Sidebar `OrbitAgentBeadsButton` and its native popover.
/// Reads directly from `AskSessionStore`'s single thread lifecycle state machine
/// (`needsInput`, `working`, `failed`, `unreadDone`) with zero separate read/acknowledge state.
@Observable
@MainActor
final class OrbitAgentBeadsController {
    var isCardPresented = false
    var urgentApprovalThreadID: UUID?
    var activeHost: OrbitAgentBeadsHost = .topbar
    /// 1-click handler: opens a live thread in Ask Side (or switches the Ask Tab).
    @ObservationIgnored var onSelectThread: ((UUID) -> Void)?
    @ObservationIgnored var onOpenInDrawer: ((UUID) -> Void)?
    @ObservationIgnored var onOpenInTab: ((UUID) -> Void)?
    var lastAutoPoppedApprovalID: UUID?
    var lockedSpaceIDs: Set<UUID> = []
    @ObservationIgnored var spaceIDForTab: ((UUID) -> UUID?)?

    func statusThreads(
        in ask: AskSessionStore?,
        currentSpaceID: UUID? = nil
    ) -> [BrowserAskThread] {
        let locked = lockedSpaceIDs
        let tabLookup = spaceIDForTab ?? { _ in nil }
        return ask?.shellStatusThreads(
            in: currentSpaceID,
            isSpaceLocked: { locked.contains($0) },
            spaceIDForTab: tabLookup
        ) ?? []
    }

    func handlePillTap(threads: [BrowserAskThread]) {
        urgentApprovalThreadID = nil
        if threads.count == 1, let only = threads.first, let onSelectThread {
            isCardPresented = false
            onSelectThread(only.id)
            return
        }
        isCardPresented.toggle()
    }

    func dismissUrgentPopover() {
        urgentApprovalThreadID = nil
    }

    func closeCard() {
        isCardPresented = false
    }

    /// Consistent thread title used uniformly across status popovers and approvals.
    static func taskTag(for thread: BrowserAskThread) -> String {
        let raw = (thread.title.isEmpty ? (thread.turns.last?.prompt ?? "Ask") : thread.title)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? "Ask" : raw
    }

    /// Reuse Ask's parser so amounts such as $90 stay intact in the status preview.
    static func plainPreview(_ raw: String) -> String {
        for block in BrowserAskMathParser.blocks(in: String(raw.prefix(2400))) {
            let prose: String
            switch block {
            case .heading(_, let title), .paragraph(let title): prose = title
            case .displayMath, .code, .table, .divider: continue
            }
            let text = BrowserAskMathParser.inlineSegments(in: prose).map { segment in
                switch segment {
                case .markdown(let text): return text
                case .math(let formula, _): return formula.contains("\\") ? "…" : formula
                }
            }.joined()
            guard !text.isEmpty else { continue }
            let parsed = try? AttributedString(
                markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
            return (parsed.map { String($0.characters) } ?? text).split(whereSeparator: \.isWhitespace).joined(
                separator: " ")
        }
        return ""
    }
}

/// Toolbar and sidebar button for Ask's live chats, present only while one works, waits, failed or
/// finished unseen, as Safari's Downloads button is. Its symbol says which, most urgent first.
/// One live chat opens straight in Ask Side; several open the popover.
struct OrbitAgentBeadsButton: View {
    let ohm: OhmIntelligenceHost?
    let controller: OrbitAgentBeadsController
    var activeDrawerThreadID: UUID? = nil
    var currentSpaceID: UUID? = nil
    var isOnAskTab: Bool = false

    @Environment(\.orbitAgentBeadsHost) private var host

    private var ask: AskSessionStore? {
        ohm?.intelligence?.ask
    }

    private var statusThreads: [BrowserAskThread] {
        guard !isOnAskTab else { return [] }
        return controller.statusThreads(in: ask, currentSpaceID: currentSpaceID)
    }

    private var blockedThreads: [BrowserAskThread] {
        statusThreads.filter { $0.pendingApproval != nil }
    }

    private var urgentThread: BrowserAskThread? {
        guard !isOnAskTab, !controller.isCardPresented,
            let id = controller.urgentApprovalThreadID,
            activeDrawerThreadID != id,
            let thread = statusThreads.first(where: { $0.id == id && $0.pendingApproval != nil })
        else { return nil }
        return thread
    }

    private var isActiveHost: Bool {
        host == controller.activeHost
    }

    private var arrowEdge: Edge {
        host == .topbar ? .bottom : .top
    }

    private var isVisible: Bool {
        !isOnAskTab && (!statusThreads.isEmpty || controller.isCardPresented)
    }

    private var isPopoverPresented: Binding<Bool> {
        Binding(
            get: {
                isVisible && isActiveHost && (controller.isCardPresented || urgentThread != nil)
            },
            set: { presented in
                guard !presented, isActiveHost else { return }
                if controller.isCardPresented {
                    controller.closeCard()
                } else if controller.urgentApprovalThreadID != nil {
                    controller.dismissUrgentPopover()
                }
            }
        )
    }

    private var summary: (state: BrowserAskLifecycleState, label: String) {
        let top = statusThreads.first?.lifecycleState ?? .unreadDone
        let count = statusThreads.count { $0.lifecycleState == top }
        return (top, top.summaryLabel(count: count))
    }

    var body: some View {
        Group {
            if isVisible {
                let current = summary
                Button {
                    OrbitHaptics.alignment()
                    controller.activeHost = host
                    controller.handlePillTap(threads: statusThreads)
                } label: {
                    Label {
                        Text(verbatim: current.label)
                    } icon: {
                        OrbitAskStatusMark(state: current.state).accessibilityHidden(true)
                    }
                    .labelStyle(.iconOnly)
                    .font(.system(size: 15))
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(current.label)
                .popover(isPresented: isPopoverPresented, arrowEdge: arrowEdge) { popoverContent }
                .accessibilityIdentifier("orbit-agent-beads")
                .accessibilityLabel(current.label)
            }
        }
        .onChange(of: blockedThreads.first?.pendingApproval?.id) { _, approvalID in
            guard isActiveHost else { return }
            if !isOnAskTab, let approvalID, approvalID != controller.lastAutoPoppedApprovalID,
                let blocked = blockedThreads.first,
                activeDrawerThreadID != blocked.id
            {
                controller.lastAutoPoppedApprovalID = approvalID
                if !controller.isCardPresented { controller.urgentApprovalThreadID = blocked.id }
            } else if approvalID == nil || isOnAskTab {
                controller.urgentApprovalThreadID = nil
            }
        }
        .onChange(of: isOnAskTab) { _, onAsk in
            if onAsk, isActiveHost {
                controller.closeCard()
                controller.dismissUrgentPopover()
            }
        }
    }

    @ViewBuilder
    private var popoverContent: some View {
        if controller.isCardPresented {
            OrbitAgentBeadsPopover(
                threads: statusThreads,
                onSettleAllDone: {
                    ask?.settleAllDone(in: currentSpaceID)
                    closeCardIfEmpty()
                },
                onStop: { ask?.stop($0) },
                onSettle: {
                    ask?.settleThread($0)
                    closeCardIfEmpty()
                },
                onOpenInDrawer: {
                    controller.closeCard()
                    controller.onOpenInDrawer?($0)
                },
                onOpenInTab: {
                    controller.closeCard()
                    controller.onOpenInTab?($0)
                },
                approvalCard: { thread, approval in
                    approvalCard(approval, in: thread, accessibilityPrefix: "orbit-agent-approval")
                }
            )
            .accessibilityIdentifier("orbit-agent-beads-card")
        } else if let thread = urgentThread, let approval = thread.pendingApproval {
            approvalCard(
                approval, in: thread, title: OrbitAgentBeadsController.taskTag(for: thread),
                accessibilityPrefix: "orbit-needs-you"
            )
            .padding(16)
            .frame(width: 320)
            .accessibilityIdentifier("orbit-needs-you-popover")
        }
    }

    /// Click-first controls with no key equivalents, so typing can never grant access.
    private func approvalCard(
        _ approval: BrowserAskApproval, in thread: BrowserAskThread, title: String? = nil, accessibilityPrefix: String
    ) -> some View {
        let presentation = OrbitApprovalPresentation(
            approval: approval, thread: thread, isRemoteHost: thread.hostDeviceID != nil)
        return OrbitApprovalCard(
            approval: approval,
            threadTag: title,
            prompt: presentation.prompt,
            subtitle: presentation.subtitle,
            primaryTitle: presentation.primaryTitle,
            isResolving: ask?.resolvingApprovalIDs.contains(approval.id) ?? false,
            errorMessage: ask?.approvalErrorsByID[approval.id],
            usesBuiltInSurface: false,
            accessibilityPrefix: accessibilityPrefix,
            allowAlways: presentation.canAlwaysAllow ? { ask?.allowAlways(approval.id) } : nil,
            takeOver: presentation.canTakeOver ? { ask?.takeOver(thread.id) } : nil,
            onPrimary: { approveOrPick(approval, in: thread) },
            onSkip: { ask?.answer(approval.id, allowed: false) }
        )
    }

    private func closeCardIfEmpty() {
        if controller.statusThreads(in: ask, currentSpaceID: currentSpaceID).isEmpty { controller.closeCard() }
    }

    private func approveOrPick(_ approval: BrowserAskApproval, in thread: BrowserAskThread) {
        if approval.kind == .workspaceMissing, thread.hostDeviceID == nil {
            let startPath = approval.candidatePath ?? thread.workspacePath
            controller.closeCard()
            controller.dismissUrgentPopover()
            OrbitAskComposerView.pickLocalFolder(startingAt: startPath) { path in
                ask?.answer(approval.id, allowed: true, chosenWorkspacePath: path)
            }
            return
        }
        ask?.answer(
            approval.id,
            allowed: true,
            chosenWorkspacePath: approval.candidatePath ?? thread.workspacePath
        )
    }
}

/// Live chats in the shape of Safari's Downloads popover: a centered title with the bulk action in
/// the corner, 13 and 11 pt rows, and one filled symbol on the trailing side.
private struct OrbitAgentBeadsPopover<ApprovalCard: View>: View {
    let threads: [BrowserAskThread]
    let onSettleAllDone: () -> Void
    let onStop: (UUID) -> Void
    let onSettle: (UUID) -> Void
    let onOpenInDrawer: (UUID) -> Void
    let onOpenInTab: (UUID) -> Void
    @ViewBuilder let approvalCard: (BrowserAskThread, BrowserAskApproval) -> ApprovalCard

    var body: some View {
        VStack(spacing: 0) {
            Text("Agents")
                .frame(maxWidth: .infinity)
                .frame(height: 24)
                .overlay(alignment: .trailing) {
                    if threads.contains(where: \.canSettle) {
                        Button("Settle Done", action: onSettleAllDone)
                    }
                }
                .padding(8)

            if threads.isEmpty {
                ContentUnavailableView("No Active Agents", systemImage: "sparkles")
                    .controlSize(.small)
                    .padding(.vertical, 12)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(threads) { thread in
                            row(thread)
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

    private func row(_ thread: BrowserAskThread) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    onOpenInDrawer(thread.id)
                } label: {
                    HStack(spacing: 8) {
                        OrbitProviderIcon(
                            providerID: thread.providerID ?? thread.turns.last?.providerID, size: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: OrbitAgentBeadsController.taskTag(for: thread))
                                .lineLimit(1)
                                .truncationMode(.tail)
                            HStack(spacing: 4) {
                                if thread.lifecycleState != .unreadDone {
                                    OrbitAskStatusMark(state: thread.lifecycleState)
                                }
                                Text(verbatim: detail(for: thread))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .help("Open in Side")

                if thread.canSettle {
                    trailingButton("Settle", symbol: "checkmark.circle.fill") { onSettle(thread.id) }
                } else if thread.isRunning, thread.pendingApproval == nil {
                    trailingButton("Stop", symbol: "stop.circle.fill") { onStop(thread.id) }
                }
            }
            .buttonStyle(.plain)
            .frame(minHeight: 44)

            if let approval = thread.pendingApproval {
                approvalCard(thread, approval)
                    .padding(.leading, 32)
                    .padding(.bottom, 10)
            }
        }
        .padding(.horizontal, 16)
        .contextMenu {
            Group {
                Button("Open in Side", systemImage: "sidebar.right") { onOpenInDrawer(thread.id) }
                Button("Open in Tab", systemImage: "arrow.up.left.and.arrow.down.right") { onOpenInTab(thread.id) }
                Divider()
                if thread.canSettle {
                    Button("Settle", systemImage: "checkmark.circle") { onSettle(thread.id) }
                } else if thread.isRunning {
                    Button("Stop", systemImage: "stop.circle") { onStop(thread.id) }
                }
            }
            .labelStyle(.titleAndIcon)
        }
    }

    /// What the chat is doing, or what it last said.
    private func detail(for thread: BrowserAskThread) -> String {
        guard thread.lifecycleState == .unreadDone else {
            return thread.pendingApproval == nil ? thread.shortLiveSummary : thread.lifecycleState.title
        }
        let reply = OrbitAgentBeadsController.plainPreview(thread.turns.last?.reply ?? "")
        return reply.isEmpty ? thread.lifecycleState.title : reply
    }

    private func trailingButton(
        _ title: LocalizedStringKey, symbol: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .contentShape(Circle())
        }
        .accessibilityLabel(title)
        .help(title)
    }
}
