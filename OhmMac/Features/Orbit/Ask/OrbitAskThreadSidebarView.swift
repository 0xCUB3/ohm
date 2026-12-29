import AppKit
import SwiftUI

/// What the lists and menus of one Agents surface share: the vertical sidebar's chats and the full Agents tab beside
/// them, or the inspector's title and its header.
@Observable
@MainActor
final class OrbitAskChatState {
    // MARK: - Variables

    let header = OrbitAskHeader()
    var pendingDeletion: BrowserAskThread?
    var editedFolder: AskFolder?
    /// How wide the chat's title may be where the window's toolbar shows it.
    var titleRoom: CGFloat = 120
    /// Counts the times something outside the message field sent the keyboard there.
    private(set) var focusRequests = 0
    @ObservationIgnored private var undoClearTask: Task<Void, Never>?

    // MARK: - Mutators

    func requestFocus() { focusRequests &+= 1 }

    /// Offers to undo settling `chat` for a moment, or no longer offers it.
    func offerUndo(of settled: OrbitAskHeader.Settled?) {
        undoClearTask?.cancel()
        header.recentlySettled = settled
        guard settled != nil else { return }
        undoClearTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { header.recentlySettled = nil }
        }
    }
}

/// What the person does to chats, wherever they are listed.
@MainActor
struct OrbitAskChatActions {
    // MARK: - Variables

    let state: OrbitAskChatState
    let ask: AskSessionStore
    let model: BrowserRootModel?

    private var spaceID: UUID? { model?.browser.shownSpace?.id }

    // MARK: - Actions - Showing

    /// Shows chat `id`, in its own Space without blocking the main actor on cold archive reads.
    func open(_ id: UUID) {
        state.header.showsThreadList = false
        guard let chat = ask.threadMetadata(id), ask.isVisible(chat) else { return }
        if ask.spaceID(of: chat) == spaceID { ask.show(id) } else { model?.chrome.askDrawerRequest = .show(id) }
    }

    /// Shows an unsaved new chat draft in `folder`, or keeps the current draft and refocuses it.
    func start(in folder: AskFolder? = nil) {
        let drafts = OrbitAskDraftState.shared(for: ask)
        if ask.current(in: spaceID) != nil || folder != nil {
            drafts.prepareNew(in: spaceID, folder: folder, ask: ask)
            ask.showNew(in: spaceID)
        }
        state.header.showsThreadList = false
        state.requestFocus()
    }

    // MARK: - Actions - Changing

    func perform(_ action: AskChatAction, on chat: BrowserAskThread) {
        // The one the person chose from may be some words behind.
        guard let chat = ask.visibleThread(chat.id) else { return }
        switch action {
        case .settle where chat.isSettled: ask.unsettleThread(chat.id)
        case .settle: settle(chat)
        case .pin: ask.togglePin(chat.id)
        case .copy:
            OrbitAskMarkdownView.copyString(chat.transcript)
            model?.chrome.showNotice(.copied)
        case .fork: if let forked = ask.forkThread(chat.id) { open(forked.id) }
        case .markUnread: ask.markUnread(chat.id)
        case .delete: state.pendingDeletion = chat
        }
    }

    /// Settles `chat` and offers to undo it. The open one makes way for the next in the list.
    private func settle(_ chat: BrowserAskThread) {
        let isOpen = chat.id == ask.current(in: spaceID)?.id
        let next = ask.triageBuckets(in: spaceID, workingShelfEnabled: OrbitAskThreadSidebar.workingShelfIsOn)
            .next(after: chat.id)?.id
        guard ask.settleThread(chat.id) else { return }
        // A blank chat is gone rather than settled.
        state.offerUndo(of: ask.thread(chat.id) == nil ? nil : .init(chat: chat, wasOpen: isOpen))
        if isOpen, let next { ask.show(next) }
    }

    func undoSettle() {
        guard let settled = state.header.recentlySettled, ask.visibleThread(settled.chat.id) != nil else { return }
        ask.undoSettle(of: settled.chat)
        if settled.wasOpen { ask.show(settled.chat.id) }
        state.offerUndo(of: nil)
    }
}

/// Searchable conversation history shared by the vertical sidebar, the full Agents tab and the menu under a chat's
/// title.
struct OrbitAskThreadSidebar: View {
    // MARK: - Static Variables

    private static let rowHeight: CGFloat = 40
    private static let workingShelfKey = "ohm.ask.workingShelfEnabled"

    static var workingShelfIsOn: Bool { UserDefaults.standard.object(forKey: workingShelfKey) as? Bool ?? true }

    // MARK: - Types

    /// Where the list shows, which decides what is above its search.
    enum Place {
        /// On the Agents side of the vertical sidebar.
        case sidebar
        /// Beside the chat in the full Agents tab, where it can be hidden.
        case tab(hide: () -> Void)
        /// Under the chat's title.
        case popover
    }

    private struct RowHeader: Equatable {
        let id: UUID
        let isPinned: Bool
        let isSettled: Bool
        let hasUnread: Bool
        let lifecycleState: BrowserAskLifecycleState
        let hostDeviceID: UUID?
        let workspacePath: String?
        let leaseHeldByUser: Bool
    }

    private final class RowSnapshotCache {
        struct Key: Hashable {
            let id: UUID
            let groupID: String?
        }

        struct Signature: Equatable {
            let updatedAt: Date
            let title: String
            let isPinned, isSettled, hostIsReachable: Bool
            let status: BrowserAskLifecycleState
            let providerSymbol: String
            let providerID, hostName, workspacePath, spaceName, spaceSymbol, summary: String?
            let hostDeviceID, lastTurnID: UUID?
            let turnCount, minuteBucket: Int
            let waitingSince, workingSince: Date?
            let activeSubagentCount, totalSubagentCount: Int
            let hasChildPendingApproval: Bool
        }

        var entries: [Key: (signature: Signature, snapshot: OrbitAskSidebarRowSnapshot)] = [:]

        func prune(keeping validIDs: Set<UUID>) {
            guard entries.count > validIDs.count * 2 + 32 else { return }
            entries = entries.filter { validIDs.contains($0.key.id) }
        }
    }

    /// What the list shows, which few of the words its chats get change.
    private struct ListKey: Equatable {
        let ids: [[UUID]]
        let rows: [OrbitAskSidebarRowSnapshot]
        let headers: [RowHeader]
        let summaries: [String]
        let folders: [String]
        let isExpanded: [Bool]
        let marked: [UUID?]
        let rename: String
        let isRenaming: Bool
        let isUndoOffered: Bool
        let showsHost: Bool
    }

    /// The search over the chats, in the address field's recessed capsule, which stays quieter than the selected chat.
    private struct SearchField: View {
        @Binding var text: String
        /// Escape in an empty field.
        let onExit: () -> Void
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @FocusState private var isFocused: Bool
        @State private var isHovered = false

        var body: some View {
            let shape = Capsule()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search", text: $text)
                    .textFieldStyle(.plain)
                    .focused($isFocused)
                    .onExitCommand { if text.isEmpty { onExit() } else { text = "" } }
                    .accessibilityLabel("Search Chats")
                if !text.isEmpty {
                    Button("Clear Search", systemImage: "xmark.circle.fill") { text = "" }
                        .buttonStyle(BrowserFieldButtonStyle())
                        .help("Clear Search")
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .frame(height: OrbitSidebarMetrics.fieldHeight)
            .background(
                isHovered ? OrbitTokens.fieldHover(for: colorScheme) : OrbitTokens.fieldFill(for: colorScheme),
                in: shape
            )
            .overlay {
                shape
                    .strokeBorder(OrbitTokens.fieldLine(for: colorScheme), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
            .onTapGesture { isFocused = true }
            .onHover { hovering in
                withAnimation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion)) {
                    isHovered = hovering
                }
            }
        }
    }

    /// A bar above the list, whose rows fade out as they reach it. The system's own scroll edge draws a hard line there
    /// once a sidebar that was closed opens.
    private struct TopBar<Bar: View>: ViewModifier {
        @ViewBuilder let bar: Bar

        func body(content: Content) -> some View {
            VStack(spacing: 0) {
                bar
                content.orbitScrollEdgeFade(top: 8, bottom: 0)
            }
        }
    }

    /// The sidebar's lifted pill and hover fill behind chat rows, in place of the list's own highlight.
    private struct RowGround: View {
        let state: OrbitRowGround.State
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            OrbitRowGround(state: state, radius: OrbitSidebarMetrics.rowRadius)
                .animation(
                    OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion),
                    value: state == .hovered
                )
                .padding(.horizontal, 8)
                .background { PlainSelection() }
        }
    }

    /// Has the list around it draw no highlight of its own, and keep its selection for the keyboard.
    private struct PlainSelection: NSViewRepresentable {
        final class Finder: NSView {
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                var view = superview
                while let next = view, !(next is NSTableView) { view = next.superview }
                (view as? NSTableView)?.selectionHighlightStyle = .none
            }
        }

        func makeNSView(context: Context) -> Finder { Finder() }
        func updateNSView(_ view: Finder, context: Context) {}
    }

    // MARK: - Variables

    let actions: OrbitAskChatActions
    let place: Place
    let spaceID: UUID?
    let selectedThreadID: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var renamingFieldFocused: Bool
    @State private var searchText = ""
    @State private var hoveredThreadID: UUID?
    /// Whether the rows are changing places, when the one that slides under the pointer isn't being pointed at yet.
    @State private var rowsAreMoving = false
    @State private var renamingThreadID: UUID?
    @State private var renameDraft = ""
    @AppStorage(Self.workingShelfKey) private var workingShelfEnabled = true
    @AppStorage("orbit.ask.pinnedShelfExpanded") private var pinnedExpanded = true
    @AppStorage("orbit.ask.activeShelfExpanded") private var activeExpanded = true
    @AppStorage("orbit.ask.workingShelfExpanded") private var workingExpanded = true
    @AppStorage("orbit.ask.otherSpacesExpanded") private var elsewhereExpanded = true
    @AppStorage("orbit.ask.settledShelfExpanded") private var settledExpanded = false

    @AppStorage(OrbitAskFolderFilter.groupsKey) private var groupsByFolder = false
    private let closedFolders = OrbitAskClosedFolders()
    @State private var rowCache = RowSnapshotCache()

    private var ask: AskSessionStore { actions.ask }
    private var browser: BrowserStore? { actions.model?.browser }
    private var isUndoOffered: Bool { actions.state.header.recentlySettled != nil }
    private var isPopover: Bool { if case .popover = place { true } else { false } }
    private var showHost: Bool { ask.hosts.count > 1 }

    // MARK: - Body

    var body: some View {
        let currentBuckets = ask.triageBuckets(
            in: spaceID, workingShelfEnabled: workingShelfEnabled, query: searchText)
        let folders = ask.folderChoices(in: spaceID)
        OrbitAskKept(key: key(of: currentBuckets, folders: folders)) {
            list(of: currentBuckets, folders: folders)
        }
        .equatable()
        // Over the list rather than in its place, so that the search keeps the keyboard as its matches run out.
        .overlay {
            if currentBuckets.isEmpty {
                if searchText.isEmpty {
                    ContentUnavailableView("No Chats", systemImage: "bubble.left.and.text.bubble.right")
                        .controlSize(.small)
                } else {
                    ContentUnavailableView.search(text: searchText).controlSize(.small)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(TopBar { header(folders: folders) })
        // What the person types filters at once. A chat that leaves a shelf goes as the others close the gap.
        .transaction(value: searchText) { $0.animation = nil }
        .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: currentBuckets.ids)
        .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: isUndoOffered)
        .onChange(of: currentBuckets.ids) { rowsAreMoving = true }
        .task { await ask.readFolders() }
        .task(id: currentBuckets.ids) {
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { rowsAreMoving = false }
        }
    }

    // MARK: - Actions - Header

    private func header(folders: [AskFolderGroup]) -> some View {
        VStack(spacing: 0) {
            switch place {
            case .sidebar:
                Button {
                    actions.start()
                } label: {
                    HStack(spacing: OrbitSidebarMetrics.iconSpacing) {
                        Image(systemName: "square.and.pencil")
                            .frame(width: OrbitSidebarMetrics.iconSize, height: OrbitSidebarMetrics.iconSize)
                        Text("New Chat")
                    }
                    .font(OrbitSidebarMetrics.titleFont)
                    .padding(.horizontal, OrbitSidebarMetrics.rowInset)
                    .frame(maxWidth: .infinity, minHeight: OrbitSidebarMetrics.rowHeight, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SidebarActionStyle())
                .foregroundStyle(.secondary)
                .padding(.bottom, 6)
                .accessibilityIdentifier("orbit-ask-new-thread")
            case .tab(let hide):
                // In line with the chat's own header, whose button for the list is where this one is.
                HStack(spacing: 0) {
                    Button("Hide Chat List", systemImage: "sidebar.left", action: hide)
                        .modifier(OrbitTabStripSurface(isShown: true, isInteractive: true))
                        .help("Hide Chat List").accessibilityIdentifier("orbit-ask-toggle-history")
                    Spacer(minLength: 8)
                    Button("New Chat", systemImage: "square.and.pencil") { actions.start() }
                        .modifier(OrbitTabStripSurface(isShown: true, isInteractive: true))
                        .help("New Chat").accessibilityIdentifier("orbit-ask-new-thread")
                }
                .frame(height: OrbitTokens.titlebarControlSize)
                .padding(.vertical, 8)
            case .popover: Color.clear.frame(height: 8)
            }
            HStack(spacing: 8) {
                SearchField(text: $searchText) {
                    actions.state.header.showsThreadList = false
                    actions.state.requestFocus()
                }
                if !folders.isEmpty && (!isPopover || folders.count > 1) {
                    HStack(spacing: 0) { OrbitAskFolderFilter(ask: ask, choices: folders).menuStyle(.button) }
                        .modifier(OrbitTabStripSurface(isShown: true, isInteractive: true))
                }
            }
            .padding(.bottom, 8)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(BrowserFieldButtonStyle.titlebar)
        .padding(.horizontal, 8)
    }

    // MARK: - Actions - List

    private func list(of currentBuckets: AskSessionStore.TriageBuckets, folders: [AskFolderGroup]) -> some View {
        let showsFolderGrouping = !isPopover || folders.count > 1
        // The list sets its selection to what it already is as it appears, which chooses nothing.
        let selection = Binding(
            get: { selectedThreadID }, set: { if let id = $0, id != selectedThreadID { select(id) } })
        return List(selection: selection) {
            threadSection("Pinned", isExpanded: $pinnedExpanded, items: currentBuckets.pinned)
            if groupsByFolder, showsFolderGrouping, !folders.isEmpty, searchText.isEmpty {
                ForEach(ask.folderGroups(of: currentBuckets.active + currentBuckets.working)) {
                    folderSection($0)
                }
            } else {
                threadSection("Active", isExpanded: $activeExpanded, items: currentBuckets.active)
                threadSection("Working", isExpanded: $workingExpanded, items: currentBuckets.working)
            }
            threadSection("Other Spaces", isExpanded: $elsewhereExpanded, items: currentBuckets.elsewhere)
            settledSection(currentBuckets.settled)
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .onDeleteCommand {
            guard renamingThreadID == nil, let id = selectedThreadID, let chat = ask.visibleThread(id) else { return }
            actions.perform(.delete, on: chat)
        }
    }

    private func select(_ id: UUID) {
        actions.open(id)
        actions.state.requestFocus()
    }

    private func key(of buckets: AskSessionStore.TriageBuckets, folders: [AskFolderGroup]) -> ListKey {
        let includeSettledRows = settledExpanded || !searchText.isEmpty
        let visibleChats = buckets.pinned + buckets.active + buckets.working + buckets.elsewhere
        let settledOpen =
            includeSettledRows ? buckets.settled : buckets.settled.filter { $0.id == selectedThreadID }
        let chats = visibleChats + settledOpen
        let now = Date()
        let minuteBucket = Int(now.timeIntervalSince1970 / 60)
        var rows: [OrbitAskSidebarRowSnapshot] = []
        rows.reserveCapacity(chats.count)
        var headers: [RowHeader] = []
        headers.reserveCapacity(chats.count)
        for chat in chats {
            let subagents = ask.subagentSummary(for: chat.id)
            let state = ask.effectiveLifecycleState(of: chat, subagents: subagents)
            rows.append(
                snapshot(of: chat, now: now, minuteBucket: minuteBucket, subagents: subagents, state: state))
            headers.append(
                RowHeader(
                    id: chat.id,
                    isPinned: chat.isPinned,
                    isSettled: chat.isSettled,
                    hasUnread: chat.hasUnread,
                    lifecycleState: state,
                    hostDeviceID: chat.hostDeviceID,
                    workspacePath: chat.workspacePath,
                    leaseHeldByUser: chat.leaseHeldByUser))
        }
        rowCache.prune(keeping: Set(chats.map(\.id)))
        return ListKey(
            ids: buckets.ids, rows: rows, headers: headers,
            summaries: groupsByFolder ? chats.map(\.shortLiveSummary) : [], folders: folders.map(\.id),
            isExpanded: [pinnedExpanded, activeExpanded, workingExpanded, elsewhereExpanded, settledExpanded]
                + folders.map { closedFolders.isExpanded($0.id).wrappedValue } + [groupsByFolder, searchText.isEmpty],
            marked: [selectedThreadID, rowsAreMoving ? nil : hoveredThreadID, renamingThreadID], rename: renameDraft,
            isRenaming: renamingFieldFocused, isUndoOffered: isUndoOffered, showsHost: showHost)
    }

    private func snapshot(
        of item: BrowserAskThread, group: AskFolderGroup? = nil, now: Date = Date(), minuteBucket: Int? = nil,
        subagents precomputedSubagents: AskSessionStore.AskSubagentSummary? = nil,
        state precomputedState: BrowserAskLifecycleState? = nil
    ) -> OrbitAskSidebarRowSnapshot {
        let host = ask.host(of: item)
        let space = ask.spaceID(of: item).flatMap { $0 == spaceID ? nil : browser?.spaceModel($0) }
        let provider = OrbitAskSidebarRowSnapshot.provider(of: item, in: ask)
        let subagents = precomputedSubagents ?? ask.subagentSummary(for: item.id)
        let state = precomputedState ?? ask.effectiveLifecycleState(of: item, subagents: subagents)
        let signature = RowSnapshotCache.Signature(
            updatedAt: item.updatedAt, title: item.title, isPinned: item.isPinned, isSettled: state == .settled,
            hostIsReachable: host?.isReachable ?? false, status: state, providerSymbol: provider.symbol,
            providerID: provider.id, hostName: host?.name, workspacePath: item.workspacePath,
            spaceName: space?.settings.name,
            spaceSymbol: space?.settings.symbol,
            summary: group == nil ? item.questionPreview : item.shortLiveSummary, hostDeviceID: item.hostDeviceID,
            lastTurnID: item.turns.last?.id, turnCount: item.turnCount,
            minuteBucket: minuteBucket ?? Int(now.timeIntervalSince1970 / 60),
            waitingSince: subagents.waitingSince, workingSince: item.runningTurn?.startedAt,
            activeSubagentCount: subagents.activeCount, totalSubagentCount: subagents.totalCount,
            hasChildPendingApproval: subagents.hasChildPendingApproval)
        let cacheKey = RowSnapshotCache.Key(id: item.id, groupID: group?.id)
        if let entry = rowCache.entries[cacheKey], entry.signature == signature { return entry.snapshot }
        let built = OrbitAskSidebarRowSnapshot.from(thread: item, ask: ask, space: space, group: group, now: now)
        rowCache.entries[cacheKey] = (signature, built)
        return built
    }

    // MARK: - Actions - Rows

    /// A shelf of chats, which says how many it holds while it is closed.
    @ViewBuilder
    private func threadSection(
        _ title: LocalizedStringKey, isExpanded: Binding<Bool>, items: [BrowserAskThread], offersUndo: Bool = false
    ) -> some View {
        if !items.isEmpty {
            let isExpanded = shown(isExpanded)
            Section(isExpanded: isExpanded) {
                ForEach(items) { threadRow($0).tag($0.id) }
            } header: {
                HStack(spacing: 5) {
                    HStack(spacing: 5) {
                        Text(title).foregroundStyle(.secondary)
                        if !isExpanded.wrappedValue {
                            Text(items.count, format: .number).monospacedDigit().foregroundStyle(.tertiary)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard searchText.isEmpty else { return }
                        withAnimation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion)) {
                            isExpanded.wrappedValue.toggle()
                        }
                    }
                    if offersUndo {
                        Spacer(minLength: 4)
                        // Only words, no taller than the title's, so the rows stay where they are as it comes and goes.
                        Button("Undo", action: actions.undoSettle)
                            .buttonStyle(.borderless)
                            .fontWeight(.regular)
                            .foregroundStyle(.tint)
                            // The list shows its own arrow there under the pointer.
                            .padding(.trailing, 16)
                    }
                }
            }
        }
    }

    /// A search opens every section, and leaves them as they were.
    private func shown(_ isExpanded: Binding<Bool>) -> Binding<Bool> {
        searchText.isEmpty ? isExpanded : .constant(true)
    }

    /// The settled chats, last in the list. Closed, the section still shows the chat that is open.
    @ViewBuilder
    private func settledSection(_ items: [BrowserAskThread]) -> some View {
        threadSection("Settled", isExpanded: $settledExpanded, items: items, offersUndo: isUndoOffered)
        if !shown($settledExpanded).wrappedValue, let open = items.first(where: { $0.id == selectedThreadID }) {
            threadRow(open).tag(open.id)
        }
    }

    private func folderSection(_ group: AskFolderGroup) -> some View {
        let isExpanded = closedFolders.isExpanded(group.id)
        return Section(isExpanded: isExpanded) {
            ForEach(group.chats) { threadRow($0, group: group).tag($0.id) }
        } header: {
            OrbitAskFolderHeader(
                ask: ask, group: group, isExpanded: isExpanded.wrappedValue, onNewChat: { actions.start(in: $0) },
                onEdit: { actions.state.editedFolder = $0 })
        }
    }

    private func threadRow(_ item: BrowserAskThread, group: AskFolderGroup? = nil) -> some View {
        let isSelected = item.id == selectedThreadID
        let isHovered = item.id == hoveredThreadID && !rowsAreMoving
        let state: OrbitRowGround.State = isSelected ? .selected : (isHovered ? .hovered : .idle)
        return rowContent(item, group: group)
            .listRowBackground(RowGround(state: state))
    }

    @ViewBuilder
    private func rowContent(_ item: BrowserAskThread, group: AskFolderGroup?) -> some View {
        if renamingThreadID == item.id {
            TextField("Chat title", text: $renameDraft)
                .font(OrbitAskSidebarRowContent.titleFont)
                .padding(.leading, OrbitAskSidebarRowContent.gutter)
                .frame(minHeight: Self.rowHeight)
                .focused($renamingFieldFocused)
                .onAppear { renamingFieldFocused = true }
                .onSubmit { commitRename(for: item) }
                .onExitCommand { cancelRename() }
                .onChange(of: renamingFieldFocused) { was, focused in
                    if was, !focused, renamingThreadID == item.id { commitRename(for: item) }
                }
        } else {
            let isHovered = item.id == hoveredThreadID && !rowsAreMoving
            let settleBlocker = isHovered ? ask.effectiveLifecycleState(of: item).settleBlocker : nil
            OrbitAskSidebarRowContent(
                snapshot: snapshot(of: item, group: group),
                showHost: showHost,
                isSelected: item.id == selectedThreadID,
                hidesRelativeTime: isHovered,
                onPrefetch: { ask.prefetchThread(item.id) }
            )
            .contentShape(Rectangle())
            .simultaneousGesture(
                // A click on the current chat leaves List's selection unchanged.
                TapGesture().onEnded { actions.state.header.showsThreadList = false },
                isEnabled: isPopover && item.id == selectedThreadID
            )
            // Over the time, which keeps its place, so nothing in the row moves under the pointer.
            .overlay(alignment: .topTrailing) {
                if isHovered {
                    AskChatActionButton(
                        action: .settle, chat: item, perform: actions.perform,
                        settleBlocker: settleBlocker
                    )
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .frame(height: 16)
                    .foregroundStyle(settleBlocker == nil ? .primary : .tertiary)
                }
            }
            .animation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion), value: isHovered)
            .frame(minHeight: Self.rowHeight)
            .onHover { hovering in
                if hovering {
                    hoveredThreadID = item.id
                } else if hoveredThreadID == item.id {
                    hoveredThreadID = nil
                }
            }
            .askChatSwipes(for: item, perform: actions.perform)
            .contextMenu {
                Group {
                    ForEach(AskChatAction.allCases.filter { $0 != .delete }) { action in
                        AskChatActionButton(
                            action: action, chat: item, perform: actions.perform,
                            settleBlocker: action == .settle
                                ? ask.effectiveLifecycleState(of: item).settleBlocker : nil)
                    }
                    Divider()
                    Button("Rename", systemImage: "pencil") {
                        renameDraft = item.title
                        renamingThreadID = item.id
                    }
                    if let browser { AskChatSpaceMenu(chat: item, ask: ask, browser: browser) }
                    AskChatMacMenu(chat: item, ask: ask)
                    AskChatActionButton(action: .delete, chat: item, perform: actions.perform)
                }
                .labelStyle(.titleAndIcon)
            }
        }
    }

    private func commitRename(for item: BrowserAskThread) {
        if ask.isVisible(item) {
            ask.renameThread(item.id, to: renameDraft)
        }
        cancelRename()
    }

    private func cancelRename() {
        renamingThreadID = nil
        renamingFieldFocused = false
    }
}
