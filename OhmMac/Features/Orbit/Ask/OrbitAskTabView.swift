import AppKit
import OhmMemory
import SwiftUI

extension BrowserRootModel {
    /// Tab `id` when Ask may name its page: a web page, and never a private or locked Space's.
    func askTab(_ id: UUID) -> TabStateModel? {
        guard !browser.isPrivateBrowsing, let space = askSpace(ofTab: id), let tab = space.shownTab(id),
            tab.nativeView == nil, !tab.isStartPage, tab.address?.webScheme != nil
        else { return nil }
        return tab
    }

    /// Tab `id`'s page as a prompt carries it, loaded or not.
    func askPageContext(_ id: UUID) -> BrowserAskPageContext? {
        guard let tab = askTab(id), let space = askSpace(ofTab: id) else { return nil }
        if let context = BrowserAskPageContext(page: askPage(id)) { return context }
        guard let link = tab.address.map(browser.core.linkToCopy), link.url != nil else { return nil }
        return BrowserAskPageContext(link: link, title: tab.displayTitle, tabID: id, spaceID: space.id)
    }

    /// The shown Space's tabs that match `query`, ranked as the command palette ranks them, open ones first. The
    /// tab on screen is among them, which a palette tied to the window leaves out.
    func askTabs(matching query: String) -> [OrbitPaletteNavigationItem] {
        guard !browser.isPrivateBrowsing, let space = browser.shownSpace, !lockedSpaceIDs.contains(space.id) else {
            return []
        }
        let origin = PaletteOrigin(
            windowID: browser.windowID, spaceID: space.id, tabID: nil, pageID: nil, surface: .detached)
        return [PaletteScope.tabs, .saved].flatMap { scope in
            let matches = PaletteMatches(
                origin: origin, text: query, narrowing: .paletteScopeFilter(PaletteScopeFilter(scope: scope)),
                allowsCompletion: false, pasteboard: nil, remote: nil, pageFacts: nil)
            return ((try? browser.core.query(matches))?.groups ?? []).flatMap(\.rows)
        }
        .compactMap { OrbitPaletteNavigationItem.map($0, favicons: browser.core.state.favicons, includeFolders: false) }
    }

    /// Tab `id` as a prompt names it beside its page.
    func askAttachedTab(_ id: UUID) -> BrowserAskPageContext.Source? {
        askPageContext(id).flatMap { page in
            page.address.map { .init(id: id, address: $0, title: page.displayTitle, spaceID: page.spaceID) }
        }
    }

    private func askSpace(ofTab id: UUID) -> SpaceModel? {
        let shown = browser.shownSpace.flatMap { $0.shownTab(id) == nil ? nil : $0 }
        guard let space = shown ?? browser.spaceModels.first(where: { $0.shownTab(id) != nil }),
            !lockedSpaceIDs.contains(space.id)
        else { return nil }
        return space
    }

    func askPage(_ id: UUID) -> BrowserPage? {
        guard !browser.isPrivateBrowsing, !selectedSpaceIsLocked, let space = browser.shownSpace,
            space.tabs.models.contains(where: { $0.id == id && !$0.isStartPage })
        else { return nil }
        return pages.residentPage(matching: .init(tabID: id, spaceID: space.id, profileID: space.profileID))
    }

    func askSource(_ id: UUID) -> BrowserAskPageContext.Source? {
        guard let page = askPage(id), let url = page.linkToCopy?.url,
            url.user == nil, url.password == nil, ["http", "https"].contains(url.scheme?.lowercased())
        else { return nil }
        let title = page.live.title.isEmpty ? url.host() ?? url.absoluteString : String(page.live.title.prefix(160))
        return .init(id: id, address: url.absoluteString, title: title, spaceID: page.spaceID)
    }
}

extension BrowserAskPageContext {
    @MainActor
    init?(page: BrowserPage?) {
        guard let page, let link = page.linkToCopy, link.url != nil else { return nil }
        self.init(link: link, title: page.live.title, tabID: page.navigationContext?.tabID, spaceID: page.spaceID)
    }
}

/// Native Ask view used both inside the macOS AI inspector sidebar (`onCloseDrawer != nil`)
/// and when an Ask thread is opened as a full browser tab or split pane.
struct OrbitAskTabView: View {
    // MARK: - Variables

    /// Optional independent thread binding (used by the AI sidebar so it never collides
    /// with the full Ask tab's `ask.selectedThreadID`).
    var boundThreadID: Binding<UUID?>? = nil
    var isDrawerPresented: Bool = true
    /// Focuses the composer each time it changes.
    var focusRequest = 0
    /// What the conversation's header shows, for the window's toolbar to show in its place.
    var header: OrbitAskHeader?
    var usesWindowToolbar = false
    var onOpenSettings: ((BrowserSettingsDestination?) -> Void)? = nil
    var onDockToSidebar: ((UUID) -> Void)? = nil
    var onCloseDrawer: (() -> Void)? = nil

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @State private var ownHeader = OrbitAskHeader()

    // MARK: - Body

    var body: some View {
        Group {
            if let ask = ohm?.intelligence?.ask {
                OrbitAskTabContent(
                    header: header ?? ownHeader,
                    ask: ask,
                    ohm: ohm,
                    boundThreadID: boundThreadID,
                    isDrawerPresented: isDrawerPresented,
                    externalFocusRequest: focusRequest,
                    usesWindowToolbar: usesWindowToolbar,
                    onOpenSettings: onOpenSettings,
                    onDockToSidebar: onDockToSidebar,
                    onCloseDrawer: onCloseDrawer
                )
            } else {
                ContentUnavailableView(
                    "Ask Unavailable", systemImage: "sparkles",
                    description: Text("Ask isn’t available in a private window."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            guard let ask = ohm?.activate().ask, ask.providers.isEmpty else { return }
            await ask.refreshProviders()
        }
        .accessibilityIdentifier("orbit-ask-tab")
    }
}

// MARK: - Tab Content

private struct OrbitAskTabContent: View {
    // MARK: - Static Variables

    private static let historyWidths = 200.0...480.0
    private static let defaultHistoryWidth = 270.0
    static let readingWidth: CGFloat = 736

    // MARK: - Types

    private struct TurnScrollKey: Equatable {
        let threadID: UUID?
        let turnCount: Int
    }

    // MARK: - Variables

    let header: OrbitAskHeader
    let ask: AskSessionStore
    let ohm: OhmIntelligenceHost?
    let boundThreadID: Binding<UUID?>?
    let isDrawerPresented: Bool
    let externalFocusRequest: Int
    let usesWindowToolbar: Bool
    let onOpenSettings: ((BrowserSettingsDestination?) -> Void)?
    let onDockToSidebar: ((UUID) -> Void)?
    let onCloseDrawer: (() -> Void)?

    @Environment(BrowserRootModel.self) private var model: BrowserRootModel?
    @State private var isComposerFocused = false
    @State private var focusRequest = 0
    @AppStorage("ohm.ask.historyWidth") private var storedHistoryWidth = OrbitAskTabContent.defaultHistoryWidth
    @State private var liveHistoryWidth: Double?
    @AppStorage("ohm.ask.workingShelfEnabled") private var workingShelfEnabled = true
    @State private var undoClearTask: Task<Void, Never>?
    @State private var surfaceID = UUID()
    @State private var threadPendingDeletion: BrowserAskThread?
    @State private var scrollToBottomTrigger = 0
    @State private var lastObservedTurnState = TurnScrollKey(threadID: nil, turnCount: 0)

    private var activeTurnStateKey: TurnScrollKey {
        TurnScrollKey(threadID: thread?.id, turnCount: thread?.turns.count ?? 0)
    }

    private var isDrawer: Bool { onCloseDrawer != nil }
    private var lockedSpaceIDs: Set<UUID> {
        model?.lockedSpaceIDs ?? []
    }
    private var isSpaceLocked: (UUID) -> Bool {
        let locked = lockedSpaceIDs
        return { locked.contains($0) }
    }
    private var spaceIDForTab: (UUID) -> UUID? {
        guard let browser = model?.browser else { return { _ in nil } }
        return { tabID in browser.core.state.spaceID(forTab: tabID) }
    }
    private var activeThreadID: UUID? {
        let candidate: UUID? =
            if let boundThreadID {
                boundThreadID.wrappedValue
            } else {
                ask.selectedThreadID
            }
        guard let candidate else { return nil }
        return ask.visibleThread(id: candidate, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)?.id
    }
    private var visibleThreadID: UUID? {
        guard !header.showsThreadList, !isDrawer || isDrawerPresented else { return nil }
        return activeThreadID
    }
    private var thread: BrowserAskThread? {
        if let id = activeThreadID {
            return ask.visibleThread(id: id, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
        }
        return boundThreadID == nil
            ? ask.visibleSelectedThread(isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
            : nil
    }

    private var visualTabs: OrbitAskVisualTabs {
        OrbitAskVisualTabs(open: model.map { model in { model.openAskVisual($0) } })
    }

    /// The chat list as wide as the person made it, with room left to read a chat.
    private func historyWidth(in width: CGFloat) -> CGFloat {
        min(liveHistoryWidth ?? storedHistoryWidth, max(Self.historyWidths.lowerBound, width - 460))
    }

    // MARK: - Body

    var body: some View {
        GeometryReader { proxy in
            let inlineHistory = !isDrawer && proxy.size.width >= 720
            HStack(spacing: 0) {
                if inlineHistory {
                    threadList(inline: true)
                        .background(Color(nsColor: .windowBackgroundColor))
                        .frame(width: historyWidth(in: proxy.size.width))
                    Divider()
                        .overlay {
                            OrbitResizeSeam(
                                width: $storedHistoryWidth, currentWidth: storedHistoryWidth,
                                range: Self.historyWidths, defaultWidth: Self.defaultHistoryWidth,
                                liveWidth: $liveHistoryWidth, accessibilityLabel: "Resize Chat List",
                                accessibilityIdentifier: "orbit-ask-history-seam")
                        }
                        .zIndex(1)
                }
                GeometryReader { pane in
                    conversation(width: pane.size.width, inlineHistory: inlineHistory)
                }
            }
            .onChange(of: inlineHistory) { _, _ in header.showsThreadList = false }
        }
        .environment(\.orbitAskVisualTabs, visualTabs)
        .onAppear {
            header.content = OrbitAskHeader.Content(
                history: { BrowserToolbarHost(rootView: part { historyButton }) },
                threads: { NSHostingController(rootView: part { threadPopover }) },
                newThread: newThread,
                actions: { NSHostingMenu(rootView: part { threadActions }) })
        }
        .onChange(of: thread?.id, initial: true) { _, id in header.threadID = id }
        .onChange(of: isDrawerPresented) { _, presented in
            guard !presented else { return }
            header.showsThreadList = false
            if let activeThreadID { ask.discardIfBlank(activeThreadID, leaving: surfaceID) }
        }
        .onChange(of: activeThreadID) { left, _ in
            header.showsThreadList = false
            if let left { ask.discardIfBlank(left, leaving: surfaceID) }
        }
        .onChange(of: externalFocusRequest) { _, _ in
            header.showsThreadList = false
            requestComposerFocus()
        }
        .onChange(of: visibleThreadID, initial: true) { _, viewedID in
            ask.setViewedThread(viewedID, forSurface: surfaceID)
        }
        .onChange(of: activeTurnStateKey, initial: true) { _, next in
            if let id = next.threadID, id == lastObservedTurnState.threadID,
                next.turnCount > lastObservedTurnState.turnCount
            {
                scrollToBottomTrigger &+= 1
            }
            lastObservedTurnState = next
        }
        .onChange(of: lockedSpaceIDs) { _, locked in
            let lockedCheck: (UUID) -> Bool = { locked.contains($0) }
            let tabSpaceLookup = spaceIDForTab
            if let boundID = boundThreadID?.wrappedValue,
                ask.visibleThread(id: boundID, isSpaceLocked: lockedCheck, spaceIDForTab: tabSpaceLookup) == nil
            {
                boundThreadID?.wrappedValue = nil
                header.showsThreadList = false
            }
            if let settledID = header.recentlySettledID,
                ask.visibleThread(id: settledID, isSpaceLocked: lockedCheck, spaceIDForTab: tabSpaceLookup) == nil
            {
                undoClearTask?.cancel()
                header.recentlySettledID = nil
            }
            if let pending = threadPendingDeletion,
                !ask.isThreadVisible(pending, isSpaceLocked: lockedCheck, spaceIDForTab: tabSpaceLookup)
            {
                threadPendingDeletion = nil
            }
        }
        .onDisappear {
            ask.setViewedThread(nil, forSurface: surfaceID)
            if let activeThreadID { ask.discardIfBlank(activeThreadID, leaving: surfaceID) }
            header.reset()
        }
        .task(id: thread?.id) {
            if let id = thread?.id { await ask.refreshMemoryReceipts(in: id) }
            if !isDrawer || isDrawerPresented {
                try? await Task.sleep(for: .milliseconds(60))
                if !Task.isCancelled && (!isDrawer || isDrawerPresented) { requestComposerFocus() }
            }
        }
        .task(id: isDrawer ? isDrawerPresented : true) {
            guard !isDrawer || isDrawerPresented else {
                isComposerFocused = false
                return
            }
            try? await Task.sleep(for: .milliseconds(80))
            if !Task.isCancelled && (!isDrawer || isDrawerPresented) {
                requestComposerFocus()
            }
        }
        .confirmationDialog(
            "Delete Chat?",
            isPresented: Binding(
                get: { threadPendingDeletion != nil },
                set: { if !$0 { threadPendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: threadPendingDeletion
        ) { thread in
            Button("Delete", role: .destructive) {
                if ask.isThreadVisible(thread, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab) {
                    ask.deleteThread(thread.id)
                    if activeThreadID == thread.id {
                        header.showsThreadList = false
                    }
                }
                threadPendingDeletion = nil
            }
            Button("Cancel", role: .cancel) {
                threadPendingDeletion = nil
            }
        } message: { thread in
            Text("“\(thread.title)” will be permanently deleted.")
        }
    }

    // MARK: - Actions - Composer

    private func requestComposerFocus() {
        isComposerFocused = true
        focusRequest &+= 1
    }

    private func composerBar(
        dropdownMaxHeight: CGFloat = 240,
        presentsCommandListBelow: Bool = false
    ) -> some View {
        let targetThread = thread
        return OrbitAskComposerView(
            ask: ask,
            model: model,
            thread: targetThread,
            host: ask.host(of: targetThread),
            isFullTab: !isDrawer,
            isVisible: !isDrawer || isDrawerPresented,
            readingWidth: isDrawer ? .infinity : Self.readingWidth,
            dropdownMaxHeight: dropdownMaxHeight,
            presentsCommandListBelow: presentsCommandListBelow,
            focusRequest: focusRequest,
            isComposerFocused: $isComposerFocused,
            onOpenSettings: onOpenSettings,
            onCloseDrawer: onCloseDrawer,
            currentThreadID: { activeThreadID },
            ensureActiveThread: {
                if let current = targetThread { return current }
                return startFreshThread()
            }
        )
    }

    private func startFreshThread() -> BrowserAskThread {
        let created = ask.startThread(select: boundThreadID == nil, adoptsUnsavedComposer: true)
        if let boundThreadID {
            ask.bindThread(created.id, toTab: model?.browser.shownTab?.id, spaceID: model?.browser.shownSpace?.id)
            boundThreadID.wrappedValue = created.id
        }
        header.showsThreadList = false
        return created
    }

    // MARK: - Actions - Header & Threads

    private func conversation(width mainWidth: CGFloat, inlineHistory: Bool) -> some View {
        let width = isDrawer ? mainWidth : min(mainWidth, Self.readingWidth + 2 * OrbitTokens.inset)
        return VStack(spacing: 0) {
            if let onCloseDrawer, !usesWindowToolbar {
                drawerHeader(close: onCloseDrawer)
            } else if !isDrawer && (!inlineHistory || thread != nil) {
                HStack(spacing: 6) {
                    if !inlineHistory { historyButton }
                    if let thread, !thread.turns.isEmpty {
                        Text(verbatim: thread.title).lineLimit(1).font(.body.weight(.medium))
                    }
                    Spacer(minLength: 8)
                    if !inlineHistory { newThreadButton }
                    if let onDockToSidebar, let thread {
                        Button("Open in Sidebar", systemImage: "sidebar.right") { onDockToSidebar(thread.id) }
                            .help("Open in Sidebar")
                            .accessibilityIdentifier("orbit-ask-dock-sidebar")
                    }
                    if thread != nil { overflowMenu }
                }
                .buttonStyle(.borderless)
                .labelStyle(.iconOnly)
                .padding(.horizontal, OrbitTokens.inset)
                .frame(height: 36)
            }
            if !isDrawer && (thread?.turns.isEmpty ?? true) {
                VStack(spacing: 12) {
                    if let contextLabel = thread?.workspaceName {
                        Label(contextLabel, systemImage: "folder").foregroundStyle(.secondary)
                    }
                    composerBar(presentsCommandListBelow: true)
                        .frame(width: width)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if let model, let thread, approvalPage(of: thread) == nil {
                    OrbitAskLiveView(
                        model: model, thread: thread, workedTabIDs: ask.previewTabIDs[thread.id] ?? [],
                        isCompact: isDrawer
                    )
                    .id(thread.id)
                    .padding(.horizontal, OrbitTokens.inset)
                    .padding(.vertical, 6)
                    .frame(maxWidth: isDrawer ? .infinity : width)
                }
                transcriptArea(contentWidth: width)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                approvalDock.frame(maxWidth: isDrawer ? .infinity : width)
                composerBar()
                    .frame(maxWidth: isDrawer ? .infinity : width)
            }
        }

    }

    /// The header where no toolbar reaches above the chat: what the toolbar shows there, in the same groups.
    private func drawerHeader(close: @escaping () -> Void) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                historyButton
                newThreadButton
                // A menu draws its icon at its own size, whatever the style asks.
                overflowMenu.disabled(thread == nil).frame(width: 36, height: 36)
            }
            .modifier(OrbitTabStripSurface(isShown: true))
            Spacer(minLength: 8)
            Button("Ask", systemImage: "sidebar.right", action: close)
                .help("Toggle Ask Sidebar (⌥⌘A)")
                .accessibilityIdentifier("orbit-ask-drawer-close")
                .modifier(OrbitTabStripSurface(isShown: true))
        }
        .buttonStyle(.borderless)
        .labelStyle(OrbitToolbarIconStyle())
        .padding(.horizontal, 8)
        .frame(height: 52)
    }

    /// The chat's waiting approval, above the message field, where scrolling the chat never takes it out of view.
    @ViewBuilder
    private var approvalDock: some View {
        if let thread, let approval = thread.pendingApproval {
            let isRemoteHost = thread.hostDeviceID != nil
            if let model, let page = approvalPage(of: thread) {
                Button {
                    if model.browser.shownSpace?.id != page.space.id { model.browser.selectSpace(page.space.id) }
                    model.showAgentTab(page.tab.id)
                } label: {
                    OrbitAskPagePicture(
                        model: model, entry: page, isLive: true, isCompact: isDrawer,
                        maximumHeight: isDrawer ? 200 : 300
                    )
                    .id(page.tab.id)
                }
                .buttonStyle(.plain)
                .help("Go to This Tab")
                .accessibilityLabel("The page this is about")
                .padding(.horizontal, OrbitTokens.inset)
                .padding(.bottom, 8)
            }
            OrbitAskApprovalView(
                approval: approval,
                isRemoteHost: isRemoteHost,
                isResolving: ask.resolvingApprovalIDs.contains(approval.id),
                errorMessage: ask.approvalErrorsByID[approval.id],
                pendingApprovalCount: thread.turns.last?.pendingApprovals.count ?? 0,
                answer: { ask.answer(approval.id, allowed: $0, chosenWorkspacePath: $1) },
                takeOver: approval.kind == .action && thread.boundTabID != nil ? { ask.takeOver(thread.id) } : nil,
                allowAlways: { ask.allowAlways(approval.id) },
                onPickLocalFolder: { completion in
                    OrbitAskComposerView.pickLocalFolder(startingAt: thread.workspacePath, completion: completion)
                }
            )
            .id(approval.id)
            .padding(.horizontal, OrbitTokens.inset)
            .padding(.bottom, 8)
            .transition(
                .scale(scale: CGFloat(DesignMotion.entranceScale), anchor: .bottom).combined(with: .opacity))
        }
    }

    /// The page a waiting approval of `thread` is about, which shows right above the question instead of at the top.
    private func approvalPage(of thread: BrowserAskThread) -> (tab: TabStateModel, space: SpaceModel)? {
        guard let model, !model.browser.isPrivateBrowsing, let tabID = thread.pendingApproval?.tabID else { return nil }
        for space in model.browser.spaceModels where !model.spaceAccess.isLocked(space) {
            if let tab = space.tabs.model(tabID) { return (tab, space) }
        }
        return nil
    }

    private func newThread() {
        let created = ask.startThread(select: boundThreadID == nil)
        selectThread(created.id)
        requestComposerFocus()
    }

    private var newThreadButton: some View {
        Button("New Chat", systemImage: "square.and.pencil", action: newThread)
            .help("New Chat")
            .accessibilityIdentifier("orbit-ask-new-thread")
    }

    private var historyButton: some View {
        Button("Recent Chats", systemImage: "clock.arrow.circlepath") {
            header.showsThreadList.toggle()
        }
        .help("Recent Chats")
        .accessibilityIdentifier("orbit-ask-drawer-threads")
        .popover(isPresented: Bindable(header).showsThreadList, arrowEdge: .bottom) {
            threadPopover
        }
    }

    /// A part of the header the window's toolbar shows, outside this view's environment.
    private func part(@ViewBuilder _ content: @escaping () -> some View) -> some View {
        OrbitAskHeader.Part(header: header, content: content).environment(model).environment(ohm)
    }

    private var threadPopover: some View { threadList(inline: false).frame(width: 320, height: 360) }

    private func threadList(inline: Bool) -> some View {
        OrbitAskThreadSidebar(
            ask: ask,
            selectedThreadID: activeThreadID,
            recentlySettledID: header.recentlySettledID,
            onSelect: { id in
                selectThread(id)
                requestComposerFocus()
            },
            onSettle: { settleWithUndo($0) },
            onUndoSettle: { undoSettle() },
            onRequestDelete: { threadPendingDeletion = $0 },
            isSpaceLocked: isSpaceLocked,
            spaceIDForTab: spaceIDForTab,
            onNewThread: inline ? { newThread() } : nil,
            onExitSearch: {
                header.showsThreadList = false
                requestComposerFocus()
            }
        )
    }

    private var overflowMenu: some View {
        Menu("More actions", systemImage: "ellipsis") {
            threadActions
        }
        .menuIndicator(.hidden)
        .help("More actions")
        .accessibilityIdentifier("orbit-ask-overflow-menu")
    }

    private var threadActions: some View {
        Group {
            if let thread {
                if thread.canSettle || thread.isSettled {
                    Button {
                        toggleSettle(thread)
                    } label: {
                        Label(
                            thread.isSettled ? "Reopen" : "Settle",
                            systemImage: thread.isSettled ? "arrow.uturn.backward.circle" : "checkmark.circle"
                        )
                    }
                }
                Button {
                    ask.togglePin(thread.id)
                } label: {
                    Label(thread.isPinned ? "Unpin" : "Pin", systemImage: thread.isPinned ? "pin.slash" : "pin")
                }
                if thread.boundTabID != nil && (thread.isRunning || thread.leaseHeldByUser) {
                    Button {
                        if thread.leaseHeldByUser { ask.handBack(thread.id) } else { ask.takeOver(thread.id) }
                    } label: {
                        Label(
                            thread.leaseHeldByUser ? "Resume" : "Take Over",
                            systemImage: thread.leaseHeldByUser ? "play.circle" : "hand.raised"
                        )
                    }
                }
                if !thread.turns.isEmpty {
                    Button {
                        copyTranscript(thread)
                    } label: {
                        Label("Copy Transcript", systemImage: "doc.on.doc")
                    }
                }
                if let workspacePath = thread.workspacePath {
                    Divider()
                    if thread.hostDeviceID == nil {
                        Button {
                            OrbitAskComposerView.chooseWorkspaceFolder(
                                currentPath: workspacePath,
                                originThreadID: thread.id,
                                originHostDeviceID: thread.hostDeviceID,
                                ask: ask,
                                currentThreadID: { activeThreadID },
                                ensureThread: ensureActiveThread
                            )
                        } label: {
                            Label("Change Project Folder…", systemImage: "folder.badge.plus")
                        }
                        .disabled(thread.isRunning)
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([
                                URL(fileURLWithPath: workspacePath, isDirectory: true)
                            ])
                        } label: {
                            Label("Reveal in Finder", systemImage: "arrow.up.forward.square")
                        }
                    }
                    Button(role: .destructive) {
                        ask.setWorkspace(nil, for: thread.id)
                    } label: {
                        Label("Clear Project Folder", systemImage: "xmark.circle")
                    }
                    .disabled(thread.isRunning)
                }
                Divider()
                Button(role: .destructive) {
                    threadPendingDeletion = thread
                } label: {
                    Label("Delete Chat", systemImage: "trash")
                }
            } else {
                Button {
                    let created = ask.startThread(select: boundThreadID == nil)
                    selectThread(created.id)
                    requestComposerFocus()
                } label: {
                    Label("New Chat", systemImage: "square.and.pencil")
                }
            }
        }
        .labelStyle(.titleAndIcon)
    }

    private func copyTranscript(_ thread: BrowserAskThread) {
        let youLabel = String(localized: "**You**")
        let sections = thread.turns.flatMap { turn -> [String] in
            var parts = ["\(youLabel)\n\(turn.displayPrompt)"]
            let reply = turn.reply.trimmingCharacters(in: .whitespacesAndNewlines)
            if !reply.isEmpty { parts.append(reply) }
            return parts
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(sections.joined(separator: "\n\n---\n\n"), forType: .string)
    }

    private func selectThread(_ id: UUID?) {
        let lockedCheck = isSpaceLocked
        let tabSpaceLookup = spaceIDForTab
        guard let id else {
            if let boundThreadID {
                boundThreadID.wrappedValue = nil
            } else {
                ask.selectThread(nil, isSpaceLocked: lockedCheck, spaceIDForTab: tabSpaceLookup)
            }
            header.showsThreadList = false
            return
        }
        guard ask.visibleThread(id: id, isSpaceLocked: lockedCheck, spaceIDForTab: tabSpaceLookup) != nil else {
            return
        }
        if let boundThreadID {
            boundThreadID.wrappedValue = id
            ask.markRead(id)
        } else {
            ask.selectThread(id, isSpaceLocked: lockedCheck, spaceIDForTab: tabSpaceLookup)
        }
        header.showsThreadList = false
    }

    private func toggleSettle(_ thread: BrowserAskThread) {
        guard ask.isThreadVisible(thread, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab) else { return }
        if thread.isSettled {
            ask.unsettleThread(thread.id)
        } else {
            settleWithUndo(thread.id)
        }
    }

    private func settleWithUndo(_ id: UUID) {
        guard ask.visibleThread(id: id, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab) != nil else {
            return
        }
        let wasSelected = activeThreadID == id
        guard ask.settleThread(id) else { return }
        if wasSelected {
            let buckets = ask.triageBuckets(
                workingShelfEnabled: workingShelfEnabled,
                isSpaceLocked: isSpaceLocked,
                spaceIDForTab: spaceIDForTab
            )
            if isDrawer {
                selectThread(nil)
            } else {
                selectThread(buckets.pinned.first?.id ?? buckets.active.first?.id ?? buckets.working.first?.id)
            }
        }
        header.recentlySettledID = id
        undoClearTask?.cancel()
        undoClearTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled && header.recentlySettledID == id {
                withAnimation(.easeOut(duration: 0.18)) { header.recentlySettledID = nil }
            }
        }
    }

    private func undoSettle() {
        guard let id = header.recentlySettledID,
            ask.visibleThread(id: id, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab) != nil
        else { return }
        undoClearTask?.cancel()
        ask.unsettleThread(id)
        selectThread(id)
        withAnimation(.easeOut(duration: 0.16)) { header.recentlySettledID = nil }
    }

    private func ensureActiveThread() -> BrowserAskThread {
        if let thread { return thread }
        return startFreshThread()
    }

    // MARK: - Actions - Transcript

    @ViewBuilder
    private func transcriptArea(contentWidth: CGFloat) -> some View {
        if let thread, !thread.turns.isEmpty {
            let bodySize: CGFloat = 14
            OrbitAskTranscriptScrollView(
                scrollIdentity: thread.id,
                isRunning: thread.isRunning,
                bottomInset: isDrawer ? 12 : 16,
                scrollToBottomTrigger: scrollToBottomTrigger
            ) {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(Array(thread.turns.enumerated()), id: \.element.id) { index, turn in
                        VStack(alignment: .leading, spacing: isDrawer ? 14 : 18) {
                            if index > 0,
                                let handoff = OrbitAskHandoffRow.transition(
                                    from: thread.turns[index - 1],
                                    to: turn,
                                    fallbackProviderID: thread.providerID ?? ask.defaultProviderID,
                                    ask: ask
                                )
                            {
                                OrbitAskHandoffRow(
                                    from: handoff.from,
                                    to: handoff.to,
                                    isPending: false,
                                    hairlineColor: Color(nsColor: .separatorColor)
                                )
                            }
                            OrbitAskTurnView(
                                turn: turn,
                                thread: thread,
                                ask: ask,
                                showsApproval: false,
                                isCompact: isDrawer,
                                bodyFontSize: bodySize,
                                onEditAndResend: { prompt in
                                    ask.setDraft(prompt, for: thread.id)
                                    requestComposerFocus()
                                },
                                onPickLocalFolder: { completion in
                                    OrbitAskComposerView.pickLocalFolder(
                                        startingAt: thread.workspacePath,
                                        completion: completion
                                    )
                                },
                                onRevealPath: { path in
                                    guard path.hasPrefix("/") else { return }
                                    let url = URL(fileURLWithPath: path)
                                    if FileManager.default.fileExists(atPath: url.path) {
                                        NSWorkspace.shared.activateFileViewerSelecting([url])
                                    }
                                },
                                onRevealMemoryPath: { relativePath in
                                    let root = MemoryVault.defaultRootDirectory
                                    let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
                                    guard !trimmed.isEmpty, !trimmed.hasPrefix("/"), !trimmed.contains("\0") else {
                                        return
                                    }
                                    let url = root.appending(path: trimmed).standardizedFileURL
                                    guard (try? MemoryVault.assertNoSymlinks(under: root, to: url)) != nil else {
                                        return
                                    }
                                    if FileManager.default.fileExists(atPath: url.path) {
                                        NSWorkspace.shared.activateFileViewerSelecting([url])
                                    }
                                },
                                onForgetMemory: turn.spaceID.map { spaceID in
                                    { blockID in
                                        forgetMemoryNote(blockID: blockID, spaceID: spaceID)
                                    }
                                },
                                onOpenSettings: onOpenSettings.map { open in
                                    {
                                        OrbitSettingsWindowController.shared.focusProvider(
                                            turn.providerID ?? thread.providerID ?? ask.defaultProviderID
                                        )
                                        open(.ask)
                                    }
                                }
                            )
                        }
                    }
                    if let pending = OrbitAskHandoffRow.pendingTransition(for: thread, ask: ask) {
                        OrbitAskHandoffRow(
                            from: pending.from,
                            to: pending.to,
                            isPending: true,
                            hairlineColor: Color(nsColor: .separatorColor)
                        )
                    }
                }
                .frame(width: max(0, contentWidth - 2 * OrbitTokens.inset), alignment: .leading)
                .padding(.horizontal, OrbitTokens.inset)
                .padding(.vertical, isDrawer ? OrbitTokens.inset : 22)
                .frame(maxWidth: .infinity, alignment: .center)
            }
        } else {
            // The composer's own placeholder already says what to do.
            Group {
                if let contextLabel = thread?.workspaceName {
                    Label(contextLabel, systemImage: "folder").foregroundStyle(.secondary)
                } else {
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func forgetMemoryNote(blockID: String, spaceID: UUID) {
        let host = ohm
        Task { @MainActor in
            guard let memory = host?.activate().memory else { return }
            memory.access = BrowserMemoryAccess(spaceID: spaceID, isPrivate: false)
            await memory.forget(blockID: blockID)
        }
    }
}
