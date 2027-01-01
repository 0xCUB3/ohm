import SwiftUI

/// This Space's chats: embedded in the compact Agents switcher, an iPad's sidebar, or the Ask header popover.
/// Places live running/waiting rows with inline Stop and Approve controls at the top.
struct OrbitMobileAskChatList: View {
    // MARK: - Types

    private enum Dialog: Equatable {
        case rename(BrowserAskThread)
        case delete(BrowserAskThread)

        var renaming: BrowserAskThread? { if case .rename(let chat) = self { chat } else { nil } }
        var deleting: BrowserAskThread? { if case .delete(let chat) = self { chat } else { nil } }
    }

    private struct RowContext {
        let ask: AskSessionStore?
        let shownChatID: UUID?
        let showHost: Bool
        let now: Date
    }

    private struct RowKey: Equatable, Sendable {
        let snapshot: OrbitAskSidebarRowSnapshot
        let showHost: Bool
        let isShown: Bool
        let isDeleting: Bool
    }

    // MARK: - Variables

    let model: MobileBrowserRootModel
    var showsNewChat = true
    /// Keeps the iPad side panel docked beside the page instead of promoting to full screen.
    var keepsBeside = false
    /// Puts away what the list is in once the person has picked a chat or a new one.
    var onChoose: () -> Void = {}

    @AppStorage("ohm.ask.workingShelfEnabled") private var shelvesWorking = true
    @AppStorage("orbit.ask.settledShelfExpanded") private var showsSettled = false
    @AppStorage(OrbitAskFolderFilter.groupsKey) private var groupsByFolder = false
    private let closedFolders = OrbitAskClosedFolders()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var query = ""
    @State private var dialog: Dialog?
    @State private var newTitle = ""
    @State private var editedFolder: AskFolder?

    private var isBlocked: Bool {
        model.browser.isPrivateBrowsing || model.selectedSpaceIsLocked
    }
    private var folders: [AskFolderGroup] {
        model.askStore?.folderChoices(in: model.browser.shownSpace?.id) ?? []
    }

    // MARK: - Body

    var body: some View {
        let ask = model.askStore
        let live = query.isEmpty ? (ask.map(liveThreads(in:)) ?? []) : []
        let liveIDs = Set(live.map(\.id))
        let shelves = filteredShelves(excluding: liveIDs)
        let hasChats = !query.isEmpty || !live.isEmpty || !shelves.isEmpty
        let now = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 60).rounded(.down) * 60)
        let ctx = RowContext(
            ask: ask, shownChatID: model.shownChatID,
            showHost: model.pairedMacs.count > 1 && ask?.shownMac == nil, now: now)
        List {
            if let ask, !live.isEmpty { liveSection(live, in: ask) }
            section("Pinned", shelves.pinned, ctx)
            if let ask = ctx.ask, groupsByFolder, query.isEmpty, !folders.isEmpty {
                ForEach(ask.folderGroups(of: shelves.active + shelves.working)) { folderSection($0, ask: ask, ctx) }
            } else {
                section("Active", shelves.active, ctx)
                section("Working", shelves.working, ctx)
            }
            section("Other Spaces", shelves.elsewhere, ctx)
            if !shelves.settled.isEmpty { settledSection(shelves.settled, ctx) }
        }
        .listStyle(.sidebar).listSectionSpacing(.compact)
        .contentMargins(.horizontal, 8, for: .scrollContent)
        .transaction(value: query) { $0.animation = nil }
        .animation(
            OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion),
            value: [live.map(\.id)] + shelves.ids
        )
        .overlay {
            if live.isEmpty, shelves.isEmpty, query.isEmpty {
                ContentUnavailableView("No Chats", systemImage: "bubble.left.and.text.bubble.right")
            } else if shelves.isEmpty, !query.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .scrollDismissesKeyboard(.interactively).scrollContentBackground(.hidden)
        .safeAreaBar(edge: .top, spacing: 0) {
            OrbitMobileAskChatHeader(
                model: model, query: $query, hasChats: hasChats, showsNewChat: showsNewChat, onChoose: onChoose)
        }
        .alert(
            "Rename Chat",
            isPresented: Binding(get: { dialog?.renaming != nil }, set: { if !$0 { dialog = nil } }),
            presenting: dialog?.renaming
        ) { chat in
            let canSave = !newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            TextField("Chat title", text: $newTitle)
                .submitLabel(.done)
                .onSubmit {
                    guard canSave else { return }
                    model.askStore?.renameThread(chat.id, to: newTitle)
                    dialog = nil
                }
            Button("Save") { model.askStore?.renameThread(chat.id, to: newTitle) }
                .disabled(!canSave)
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $editedFolder) { if let ask = model.askStore { OrbitAskFolderSettings($0, ask: ask) } }
        .onChange(of: model.presentation.stage == .locked) { _, locked in
            if locked { (dialog, editedFolder) = (nil, nil) }
        }
    }

    // MARK: - Actions - Data

    private func liveThreads(in ask: AskSessionStore) -> [BrowserAskThread] {
        guard !isBlocked else { return [] }
        let activeParents = Set(
            ask.threads.filter { $0.isRunning || $0.lifecycleState == .needsInput }.compactMap(\.parentThreadID))
        return ask.visibleThreads
            .filter { thread in
                guard model.offers(thread), !thread.isDelegatedChild else { return false }
                if let mac = ask.shownMac, thread.hostDeviceID != mac.id { return false }
                return thread.isRunning || thread.lifecycleState == .needsInput
                    || thread.remoteHasChildPendingApproval || thread.remoteIsWaitingForBackgroundWork
                    || !ask.awaitedBackgroundTasks(for: thread.id).isEmpty
                    || activeParents.contains(thread.id)
            }
            .sorted { lhs, rhs in
                let lp = needsInput(lhs, in: ask) ? 1 : 0
                let rp = needsInput(rhs, in: ask) ? 1 : 0
                if lp != rp { return lp > rp }
                return lhs.updatedAt > rhs.updatedAt
            }
    }

    private func needsInput(_ thread: BrowserAskThread, in ask: AskSessionStore) -> Bool {
        thread.lifecycleState == .needsInput || ask.hasChildPendingApproval(for: thread.id)
    }

    private func filteredShelves(excluding excludedIDs: Set<UUID>) -> AskSessionStore.TriageBuckets {
        var buckets = model.chats(matching: query, shelvesWorking: shelvesWorking)
        guard !excludedIDs.isEmpty else { return buckets }
        buckets.pinned.removeAll { excludedIDs.contains($0.id) }
        buckets.active.removeAll { excludedIDs.contains($0.id) }
        buckets.working.removeAll { excludedIDs.contains($0.id) }
        return buckets
    }

    // MARK: - Actions - Rows

    private func liveSection(_ threads: [BrowserAskThread], in ask: AskSessionStore) -> some View {
        Section("Live") {
            ForEach(threads) { thread in
                liveRow(thread, in: ask)
            }
        }
    }

    @ViewBuilder
    private func settledSection(_ chats: [BrowserAskThread], _ ctx: RowContext) -> some View {
        Section(isExpanded: query.isEmpty ? $showsSettled : .constant(true)) {
            ForEach(chats) { row($0, ctx) }
        } header: {
            HStack(spacing: 5) {
                Text("Settled")
                if !showsSettled, query.isEmpty {
                    Text(chats.count, format: .number)
                        .monospacedDigit()
                        .foregroundStyle(Color.primary.opacity(0.68))
                }
            }
        }
        if !showsSettled, query.isEmpty, let open = chats.first(where: { $0.id == ctx.shownChatID }) {
            row(open, ctx)
        }
    }

    private func openChat(_ chat: BrowserAskThread) {
        onChoose()
        if keepsBeside, let ask = model.askStore, ask.spaceID(of: chat) == model.browser.shownSpace?.id {
            model.goTo(.chat(chat.id))
        } else {
            model.showAsk(.chat(chat.id))
        }
    }

    @ViewBuilder
    private func liveRow(_ thread: BrowserAskThread, in ask: AskSessionStore) -> some View {
        let chatID = thread.id
        let isShown = chatID == model.shownChatID
        OrbitMobileAskLiveRow(
            thread: thread,
            ask: ask,
            canAnswer: { !isBlocked },
            open: { target in
                openChat(target)
            }
        )
        .chatListRow(isShown: isShown)
        .contextMenu {
            chatContextMenu(chatID: chatID, fallback: thread, ask: ask)
        }
        .confirmationDialog(
            "Delete Chat?",
            isPresented: Binding(get: { dialog?.deleting?.id == chatID }, set: { if !$0 { dialog = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { model.perform(.delete, on: ask.thread(chatID) ?? thread) }
        } message: {
            let title = OrbitAgentInsight.title(thread.title)
            Text("“\(title.isEmpty ? String(localized: "New Chat") : title)” will be permanently deleted.")
        }
    }

    @ViewBuilder
    private func section(_ title: LocalizedStringKey, _ chats: [BrowserAskThread], _ ctx: RowContext) -> some View {
        if !chats.isEmpty {
            Section(title) { ForEach(chats) { row($0, ctx) } }
        }
    }

    private func folderSection(_ group: AskFolderGroup, ask: AskSessionStore, _ ctx: RowContext) -> some View {
        let isExpanded = closedFolders.isExpanded(group.id)
        return Section(isExpanded: isExpanded) {
            ForEach(group.chats) { row($0, ctx, group: group) }
        } header: {
            OrbitAskFolderHeader(
                ask: ask, group: group, isExpanded: isExpanded.wrappedValue,
                onNewChat: {
                    onChoose()
                    model.startNewChat(in: $0)
                }, onEdit: { editedFolder = $0 })
        }
    }

    @ViewBuilder
    private func row(_ chat: BrowserAskThread, _ ctx: RowContext, group: AskFolderGroup? = nil) -> some View {
        if let ask = ctx.ask {
            let chatID = chat.id
            let snapshot = OrbitAskSidebarRowSnapshot.from(
                thread: chat, ask: ask, space: model.browser.otherSpace(of: chat, in: ask), group: group, now: ctx.now)
            let isShown = chatID == ctx.shownChatID
            let key = RowKey(
                snapshot: snapshot, showHost: ctx.showHost, isShown: isShown,
                isDeleting: dialog?.deleting?.id == chatID)
            OrbitMobileAskKeptRow(key: key) {
                Button {
                    openChat(chat)
                } label: {
                    OrbitAskSidebarRowContent(snapshot: snapshot, showHost: ctx.showHost, isSelected: isShown)
                        .contentShape(.rect)
                }
                .tint(.primary)
                .askChatSwipes(for: chat) { action, _ in perform(action, ask.thread(chatID) ?? chat) }
                .confirmationDialog(
                    "Delete Chat?",
                    isPresented: Binding(get: { dialog?.deleting?.id == chatID }, set: { if !$0 { dialog = nil } }),
                    titleVisibility: .visible
                ) {
                    Button("Delete", role: .destructive) { model.perform(.delete, on: ask.thread(chatID) ?? chat) }
                } message: {
                    Text("“\(snapshot.title)” will be permanently deleted.")
                }
                .contextMenu {
                    chatContextMenu(chatID: chatID, fallback: chat, ask: ask)
                }
            }
            .equatable()
            .chatListRow(isShown: isShown)
        }
    }

    private func chatContextMenu(chatID: UUID, fallback: BrowserAskThread, ask: AskSessionStore) -> some View {
        Group {
            let current = ask.thread(chatID) ?? fallback
            OrbitMobileAskChatMenu(model: model, chat: current)
            Divider()
            Button("Rename", systemImage: "pencil") {
                newTitle = current.title
                dialog = .rename(current)
            }
            AskChatActionButton(action: .delete, chat: current) { action, _ in perform(action, current) }
        }
        .labelStyle(.titleAndIcon)
    }

    private func perform(_ action: AskChatAction, _ chat: BrowserAskThread) {
        if action == .delete { dialog = .delete(chat) } else { model.perform(action, on: chat) }
    }
}

extension View {
    /// The sidebar clips cell backgrounds at the section’s rounded corners. Keep the rim and shadow in the row.
    fileprivate func chatListRow(isShown: Bool) -> some View {
        let radius: CGFloat = 22
        return padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .background(OrbitRowGround(state: isShown ? .selected : .idle, radius: radius))
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: radius, style: .continuous))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .accessibilityAddTraits(isShown ? .isSelected : [])
    }
}

/// Live running or waiting row with inline Stop/Cancel and approval controls.
private struct OrbitMobileAskLiveRow: View {
    // MARK: - Variables

    let thread: BrowserAskThread
    let ask: AskSessionStore
    let canAnswer: () -> Bool
    let open: (BrowserAskThread) -> Void

    private var title: String {
        let cleaned = OrbitAgentInsight.title(thread.title)
        return cleaned.isEmpty ? String(localized: "New Chat") : cleaned
    }

    // MARK: - Body

    var body: some View {
        let agents = ask.subagents(of: thread.id).filter(\.isActive)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    open(thread)
                } label: {
                    OrbitAgentLiveChatContent(
                        thread: thread, ask: ask, title: title, agentCount: agents.count,
                        iconSize: 28, spacing: 10, titleSpacing: 2, timerFont: .footnote, activityFont: .subheadline
                    )
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                quickStopButton
            }
            approvalCard(for: thread)
            if !agents.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(agents) { subagentRow($0) }
                }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if thread.isRunning {
                Button("Stop", systemImage: "stop.fill") { ask.stop(thread.id) }
                    .tint(OhmStatusTone.danger.color)
            } else if ask.canCancelPendingWork(in: thread) {
                Button("Cancel", systemImage: "stop.fill") { ask.cancelAllPendingWork(in: thread.id) }
                    .tint(OhmStatusTone.danger.color)
            }
        }
    }

    // MARK: - Actions - Subviews

    @ViewBuilder
    private var quickStopButton: some View {
        if thread.isRunning {
            stopControl("Stop") { ask.stop(thread.id) }
        } else if ask.canCancelPendingWork(in: thread) {
            stopControl("Cancel") { ask.cancelAllPendingWork(in: thread.id) }
        }
    }

    private func stopControl(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: "stop.fill", action: action)
            .labelStyle(.iconOnly)
            .font(.caption.weight(.bold))
            .foregroundStyle(OhmStatusTone.danger.color)
            .frame(width: 32, height: 32)
            .glassEffect(.regular.interactive(), in: .circle)
            .frame(width: 44, height: 44)
            .contentShape(.circle)
            .buttonStyle(.plain)
            .padding(-6)
    }

    @ViewBuilder
    private func subagentRow(_ item: AskSessionStore.AskSubagentItem) -> some View {
        let child = ask.namedChat(item.childThreadID)
        Button {
            if let child { open(child) }
        } label: {
            OrbitAgentLiveSubagentContent(
                item: item, child: child, ask: ask, iconSize: 16, spacing: 8, timerFont: nil
            )
            .font(.footnote)
            .frame(minHeight: 30)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(child == nil)
        .contextMenu {
            if child != nil || thread.hostDeviceID == nil {
                Button(AgentTerminology.shared.stopSubagent, systemImage: "stop.circle") {
                    ask.cancelSubagent(childThreadID: item.childThreadID)
                }
                .labelStyle(.titleAndIcon)
            }
        }
        .padding(.leading, 38)
        if let child { approvalCard(for: child) }
    }

    @ViewBuilder
    private func approvalCard(for target: BrowserAskThread) -> some View {
        if let approval = target.pendingApproval {
            OrbitApprovalCard(
                approval: OrbitAgentInsight.droppingRepeats(in: approval), thread: target, ask: ask,
                canAnswer: canAnswer
            )
            .id(approval.id)
            .controlSize(.small)
        }
    }
}

private struct OrbitMobileAskKeptRow<Key: Equatable & Sendable, Content: View>: View, Equatable {
    nonisolated let key: Key
    @ViewBuilder let content: () -> Content
    nonisolated static func == (left: Self, right: Self) -> Bool { left.key == right.key }
    var body: some View { content() }
}

private struct OrbitMobileAskChatHeader: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    @Binding var query: String
    let hasChats: Bool
    var showsNewChat = true
    var onChoose: () -> Void = {}

    @Environment(\.colorScheme) private var colorScheme

    // MARK: - Body

    var body: some View {
        let folders = model.askStore?.folderChoices(in: model.browser.shownSpace?.id) ?? []
        let showsHeaderRow =
            showsNewChat || hasChats || !query.isEmpty || model.pairedMacs.count > 1 || !folders.isEmpty
        if showsHeaderRow {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    titleControl
                    Spacer(minLength: 4)
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            if let ask = model.askStore, !folders.isEmpty {
                                OrbitAskFolderFilter(ask: ask, choices: folders)
                                    .frame(width: 44, height: 44)
                            }
                            if showsNewChat {
                                Button("New Chat", systemImage: "square.and.pencil") {
                                    onChoose()
                                    model.startNewChat()
                                }
                                .labelStyle(.iconOnly)
                                .frame(width: 44, height: 44)
                                .contentShape(.circle)
                                .buttonStyle(.plain)
                                .glassEffect(.regular.interactive(), in: .circle)
                            }
                        }
                    }
                }
                .frame(minHeight: 44)
                if hasChats || !query.isEmpty {
                    OrbitMobileAskSearchField(
                        query: $query,
                        fill: AnyShapeStyle(OrbitMobileTokens.fieldFill(for: colorScheme))
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
    }

    // MARK: - Actions - Subviews

    @ViewBuilder
    private var titleControl: some View {
        if let ask = model.askStore, model.pairedMacs.count > 1 {
            Menu {
                OrbitMobileAskMacPicker(ask: ask, macs: model.pairedMacs)
                    .labelStyle(.titleAndIcon)
            } label: {
                HStack(spacing: 6) {
                    Text(verbatim: model.chatListTitle).font(.title3.weight(.semibold)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.footnote.bold()).foregroundStyle(.secondary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
        } else {
            Text("Chats")
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
        }
    }
}

private struct OrbitMobileAskMacPicker: View {
    let ask: AskSessionStore
    let macs: [BrowserLinkedDevice]

    var body: some View {
        Picker("Mac", selection: Binding(get: { ask.shownMac?.id }, set: { ask.shownMacID = $0 })) {
            Label("All Macs", systemImage: "desktopcomputer.and.macbook").tag(UUID?.none)
            ForEach(macs) { mac in
                Label(
                    mac.isReachable ? mac.name : String(localized: "\(mac.name) (Offline)"),
                    systemImage: mac.isReachable ? mac.symbol : "wifi.slash"
                ).tag(Optional(mac.id))
            }
        }
        .pickerStyle(.inline).labelsHidden().labelStyle(.titleAndIcon)
    }
}

private struct OrbitMobileAskSearchField: View {
    @Binding var query: String
    var fill = AnyShapeStyle(.fill.tertiary)

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.primary.opacity(0.68))
            TextField("", text: $query, prompt: Text("Search Chats").foregroundStyle(Color.primary.opacity(0.64)))
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Search")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, query.isEmpty ? 12 : 0)
        .frame(height: 44)
        .background(fill, in: .capsule)
    }
}

struct OrbitMobileAskChatMenu: View {
    let model: MobileBrowserRootModel
    let chat: BrowserAskThread
    var isOpen = false

    var body: some View {
        if let ask = model.askStore, ask.isVisible(chat) {
            Group {
                if isOpen { Button("Find in Chat", systemImage: "magnifyingglass") { model.askFinder.isShown = true } }
                ForEach(AskChatAction.allCases.filter { $0 != .delete }) { action in
                    AskChatActionButton(action: action, chat: chat) { model.perform($0, on: $1) }
                }
                if isOpen, chat.boundTabID != nil, chat.isRunning || chat.leaseHeldByUser {
                    let held = chat.leaseHeldByUser
                    Button(held ? "Resume" : "Take Over", systemImage: held ? "play.circle" : "hand.raised") {
                        if held { ask.handBack(chat.id) } else { ask.takeOver(chat.id) }
                    }
                }
                AskChatSpaceMenu(chat: chat, ask: ask, browser: model.browser)
                AskChatMacMenu(chat: chat, ask: ask)
            }
            .labelStyle(.titleAndIcon)
        }
    }
}
