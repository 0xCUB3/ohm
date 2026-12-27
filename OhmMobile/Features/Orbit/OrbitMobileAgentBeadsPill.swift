import OhmCore
import SwiftUI

/// Borderless-safe mobile agent beads living inside iPad Topbar / Sidebar footer and iPhone bottom capsule.
/// Renders zero pixels when idle (`running + blocked == 0`).
struct OrbitMobileAgentBeadsPill: View {
    let model: MobileBrowserRootModel

    // Every view that reads an object from the environment is made again with
    // what is around it, so the bar that moves has this one instead.
    var body: some View { OrbitMobileAgentBeads(model: model) }

    @MainActor
    static func hasLiveThreads(ohm: OhmIntelligenceHost?, isBlocked: Bool) -> Bool {
        OrbitMobileAgentBeads.hasLiveThreads(ohm: ohm, isBlocked: isBlocked)
    }
}

private struct OrbitMobileAgentBeads: View {
    let model: MobileBrowserRootModel

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.dismiss) private var dismiss

    private var isBlocked: Bool {
        model.browser.isPrivateBrowsing || model.selectedSpaceIsLocked
    }

    var body: some View {
        let threads = Self.liveThreads(ohm: ohm, isBlocked: isBlocked)
        if !isBlocked, !threads.isEmpty {
            Button {
                model.send(.present(.agents))
            } label: {
                HStack(spacing: 4) {
                    ForEach(Array(threads.prefix(4))) { thread in
                        if Self.needsInput(thread, in: ohm?.intelligence?.ask) {
                            ZStack {
                                Circle()
                                    .fill(OhmStatusTone.danger.color)
                                    .frame(width: 10, height: 10)
                                Image(systemName: "exclamationmark")
                                    .font(.system(size: 6.5, weight: .heavy))
                                    .foregroundStyle(.white)
                            }
                        } else {
                            Circle()
                                .fill(OhmStatusTone.warning.color)
                                .frame(width: 7, height: 7)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(.fill.tertiary, in: Capsule())
                .contentShape(Capsule().inset(by: -9))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                threads.count == 1
                    ? Text("1 active agent")
                    : Text("\(threads.count) active agents")
            )
        }
    }

    @MainActor
    static func hasLiveThreads(
        ohm: OhmIntelligenceHost?,
        isBlocked: Bool
    ) -> Bool {
        guard !isBlocked, let ask = ohm?.intelligence?.ask else { return false }
        let parents = activeParentThreadIDs(in: ask)
        return ask.visibleThreads.contains { isLiveThread($0, parents: parents, in: ask) }
    }

    @MainActor
    fileprivate static func liveThreads(
        ohm: OhmIntelligenceHost?,
        isBlocked: Bool
    ) -> [BrowserAskThread] {
        guard !isBlocked, let ask = ohm?.intelligence?.ask else { return [] }
        // Asked again with every streamed word, so only chats with something under way are looked at closely.
        let parents = activeParentThreadIDs(in: ask)
        return ask.visibleThreads
            .filter { isLiveThread($0, parents: parents, in: ask) }
            .sorted { lhs, rhs in
                let lp = needsInput(lhs, in: ask) ? 1 : 0
                let rp = needsInput(rhs, in: ask) ? 1 : 0
                if lp != rp { return lp > rp }
                return lhs.updatedAt > rhs.updatedAt
            }
    }

    private static func activeParentThreadIDs(in ask: AskSessionStore) -> Set<UUID> {
        Set(ask.threads.filter { $0.isRunning || $0.lifecycleState == .needsInput }.compactMap(\.parentThreadID))
    }

    private static func isLiveThread(
        _ thread: BrowserAskThread,
        parents: Set<UUID>,
        in ask: AskSessionStore
    ) -> Bool {
        guard !thread.isDelegatedChild else { return false }
        return thread.isRunning || thread.lifecycleState == .needsInput || parents.contains(thread.id)
            || thread.remoteHasChildPendingApproval || thread.remoteIsWaitingForBackgroundWork
            || !ask.awaitedBackgroundTasks(for: thread.id).isEmpty
    }

    private static func needsInput(_ thread: BrowserAskThread, in ask: AskSessionStore?) -> Bool {
        thread.lifecycleState == .needsInput || ask?.hasChildPendingApproval(for: thread.id) == true
    }
}

/// Shell-hosted sheet listing active agent threads and inline approvals.
/// Supports medium and large detents so the keyboard never dismisses it mid-typing on iPhone.
struct OrbitMobileAgentsSheet: View {
    let model: MobileBrowserRootModel

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.dismiss) private var dismiss

    private var ask: AskSessionStore? { ohm?.intelligence?.ask }

    private var isBlocked: Bool {
        model.browser.isPrivateBrowsing || model.selectedSpaceIsLocked
    }

    private var liveThreads: [BrowserAskThread] {
        OrbitMobileAgentBeads.liveThreads(
            ohm: ohm, isBlocked: isBlocked)
    }

    var body: some View {
        NavigationStack {
            Group {
                let threads = liveThreads
                if threads.isEmpty {
                    ContentUnavailableView("All Done", systemImage: "checkmark.circle")
                } else {
                    List {
                        if let ask {
                            ForEach(threads.filter(model.offers)) { thread in
                                OrbitMobileAgentRow(
                                    threadID: thread.id, ask: ask, canAnswer: { !isBlocked },
                                    open: { chat in
                                        model.openChat(chat)
                                        model.openAskTab()
                                    })
                            }
                        }
                        elsewhere(threads)
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Agents")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Open Agents", action: model.openAskTab)
                        .disabled(isBlocked)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
    }

    /// Where else agents are at work. Another Space's chats are named only in
    /// that Space.
    @ViewBuilder
    private func elsewhere(_ threads: [BrowserAskThread]) -> some View {
        let counts = Dictionary(grouping: threads.filter { !model.offers($0) }, by: \.spaceID).mapValues(\.count)
        let spaces = model.browser.spaceModels.filter { counts[$0.id] != nil }
        if !spaces.isEmpty {
            Section("Other Spaces") {
                ForEach(spaces) { space in
                    Button {
                        model.send(.close)
                        model.selectSpace(space.id)
                        model.send(.present(.agents))
                    } label: {
                        LabeledContent {
                            Text(counts[space.id] ?? 0, format: .number)
                        } label: {
                            Label(
                                space.settings.name,
                                systemImage: OrbitSpacePicker.symbolName(for: space, isLocked: false))
                        }
                    }
                    .tint(.primary)
                }
            }
        }
    }
}

/// A chat at work on two lines, with any approval it waits for and its agents on a line each.
private struct OrbitMobileAgentRow: View {
    // MARK: - Variables

    let threadID: UUID
    let ask: AskSessionStore
    let canAnswer: () -> Bool
    let open: (BrowserAskThread) -> Void

    // MARK: - Body

    var body: some View {
        if let thread = ask.thread(threadID) {
            let agents = ask.subagents(of: threadID).filter(\.isActive)
            VStack(alignment: .leading, spacing: 8) {
                chat(thread, agentCount: agents.count)
                card(for: thread)
                if !agents.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(agents) { agent($0) }
                    }
                }
            }
            .alignmentGuide(.listRowSeparatorLeading) { _ in 40 }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if thread.isRunning {
                    Button("Stop", systemImage: "stop.fill") { ask.stop(thread.id) }.tint(OhmStatusTone.danger.color)
                } else if ask.canCancelPendingWork(in: thread) {
                    Button("Cancel", systemImage: "stop.fill") { ask.cancelAllPendingWork(in: thread.id) }.tint(
                        OhmStatusTone.danger.color)
                }
            }
        }
    }

    // MARK: - Actions - Rows

    private func chat(_ thread: BrowserAskThread, agentCount: Int) -> some View {
        Button {
            open(thread)
        } label: {
            HStack(spacing: 12) {
                OrbitProviderIcon(providerID: thread.providerID ?? thread.turns.last?.providerID, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: title(of: thread))
                            .fontWeight(.medium)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        OrbitAgentTimer(
                            turn: thread.turns.last,
                            since: thread.isRunning ? nil : ask.waitingSince(for: thread.id)
                        )
                        .font(.footnote)
                    }
                    OrbitAgentActivity(
                        thread: thread, state: ask.effectiveLifecycleState(of: thread), agentCount: agentCount,
                        job: ask.awaitedBackgroundTasks(for: thread.id).first?.title, place: ask.place(of: thread)
                    )
                    .font(.subheadline)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// One agent at work for the chat above it, on a single line.
    @ViewBuilder
    private func agent(_ item: AskSessionStore.AskSubagentItem) -> some View {
        let child = ask.namedChat(item.childThreadID)
        Button {
            if let child { open(child) }
        } label: {
            HStack(spacing: 8) {
                OrbitProviderIcon(providerID: item.providerID, fallbackSymbol: "person.2", size: 16)
                HStack(spacing: 0) {
                    Text(verbatim: OrbitAgentInsight.title(item.title)).foregroundStyle(.primary)
                    Text(verbatim: " · \(OrbitAgentInsight.summary(of: item, child: child, in: ask))").foregroundStyle(
                        .secondary)
                }
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                OrbitAgentTimer(since: item.startedAt)
            }
            .font(.footnote)
            .frame(minHeight: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(child == nil)
        .contextMenu {
            if child != nil || ask.thread(threadID)?.hostDeviceID == nil {
                Button("Stop Subagent", systemImage: "stop.circle") {
                    ask.cancelSubagent(childThreadID: item.childThreadID)
                }
                .labelStyle(.titleAndIcon)
            }
        }
        .padding(.leading, 40)
        if let child { card(for: child) }
    }

    @ViewBuilder
    private func card(for thread: BrowserAskThread) -> some View {
        if let approval = thread.pendingApproval {
            OrbitApprovalCard(
                approval: OrbitAgentInsight.droppingRepeats(in: approval), thread: thread, ask: ask,
                canAnswer: canAnswer
            )
            .id(approval.id)
            .controlSize(.small)
        }
    }

    // MARK: - Actions

    private func title(of thread: BrowserAskThread) -> String {
        let title = OrbitAgentInsight.title(thread.title)
        return title.isEmpty ? String(localized: "New Chat") : title
    }
}
