import AppKit
import OhmMemory
import SwiftUI

extension BrowserRootModel {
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

    /// Only resident pages in this window's unlocked Space, never a fallback tab.
    func readSources(_ picks: [BrowserAskPageContext.Source]) async -> [BrowserAskPageContext.Source]? {
        guard (1...6).contains(picks.count), let space = browser.shownSpace?.id else { return nil }
        var result: [BrowserAskPageContext.Source] = []
        for var source in picks {
            guard !Task.isCancelled, space == browser.shownSpace?.id,
                askSource(source.id)?.address == source.address, let page = askPage(source.id),
                let raw = await page.enginePage.evaluate(
                    """
                    const root = document.querySelector('main,article') || document.body;
                    const nodes = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
                    let text = '', node;
                    while (text.length < 4500 && (node = nodes.nextNode())) {
                      const el = node.parentElement, value = node.data.trim();
                      if (value && el && !el.isContentEditable && !el.closest('textarea,select,script,style,[hidden],[aria-hidden=true]') &&
                          el.checkVisibility({visibilityProperty:true, opacityProperty:true})) text += value + '\\n';
                    }
                    return text.trim().slice(0,4500);
                    """,
                    in: .agent, timeout: .milliseconds(900))?.json,
                let text = try? JSONDecoder().decode(String.self, from: Data(raw.utf8)), !text.isEmpty,
                page === askPage(source.id)
            else { return nil }
            source.excerpt = text
            result.append(source)
        }
        guard !Task.isCancelled, space == browser.shownSpace?.id,
            picks.allSatisfy({ askSource($0.id)?.address == $0.address })
        else { return nil }
        return result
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
    var onOpenSettings: ((BrowserSettingsDestination?) -> Void)? = nil
    var onExpandToFullTab: (() -> Void)? = nil
    var onDockToSidebar: ((UUID) -> Void)? = nil
    var onCloseDrawer: (() -> Void)? = nil

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?

    // MARK: - Body

    var body: some View {
        Group {
            if let ask = ohm?.intelligence?.ask {
                OrbitAskTabContent(
                    ask: ask,
                    ohm: ohm,
                    boundThreadID: boundThreadID,
                    isDrawerPresented: isDrawerPresented,
                    onOpenSettings: onOpenSettings,
                    onExpandToFullTab: onExpandToFullTab,
                    onDockToSidebar: onDockToSidebar,
                    onCloseDrawer: onCloseDrawer
                )
            } else {
                VStack(spacing: 6) {
                    Text("Ask unavailable").font(.system(size: 14, weight: .medium)).foregroundStyle(.primary)
                    Text("Ask isn’t available in a private window.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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

    static let readingWidth: CGFloat = 680

    // MARK: - Types

    private struct TurnScrollKey: Equatable {
        let threadID: UUID?
        let turnCount: Int
    }

    // MARK: - Variables

    let ask: AskSessionStore
    let ohm: OhmIntelligenceHost?
    let boundThreadID: Binding<UUID?>?
    let isDrawerPresented: Bool
    let onOpenSettings: ((BrowserSettingsDestination?) -> Void)?
    let onExpandToFullTab: (() -> Void)?
    let onDockToSidebar: ((UUID) -> Void)?
    let onCloseDrawer: (() -> Void)?

    @Environment(BrowserRootModel.self) private var model: BrowserRootModel?
    @State private var isComposerFocused = false
    @State private var focusRequest = 0
    @State private var showsThreadList = false
    @AppStorage("ohm.ask.workingShelfEnabled") private var workingShelfEnabled = true
    @State private var recentlySettledID: UUID?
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
        guard !showsThreadList, !isDrawer || isDrawerPresented else { return nil }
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
    private var host: BrowserAskHost? { ask.host(of: thread) }

    // MARK: - Body

    var body: some View {
        GeometryReader { proxy in
            let mainWidth = proxy.size.width
            let width = isDrawer ? mainWidth : min(mainWidth, Self.readingWidth + 2 * OrbitTokens.inset)
            let isCenteredEmpty = !isDrawer && (thread?.turns.isEmpty ?? true)
            let listing = showsThreadList || (isDrawer && thread == nil)
            VStack(spacing: 0) {
                header(listing: listing)
                Divider()

                if listing {
                    OrbitAskThreadSidebar(
                        ask: ask,
                        selectedThreadID: activeThreadID,
                        recentlySettledID: recentlySettledID,
                        onSelect: { id in
                            selectThread(id)
                            requestComposerFocus()
                        },
                        onSettle: { settleWithUndo($0) },
                        onUndoSettle: { undoSettle() },
                        onRequestDelete: { threadPendingDeletion = $0 },
                        isSpaceLocked: isSpaceLocked,
                        spaceIDForTab: spaceIDForTab
                    )
                    .frame(maxWidth: width, maxHeight: .infinity)
                    Divider()
                    composerBar().frame(maxWidth: width)
                } else if isCenteredEmpty {
                    let canvasHeight = max(0, proxy.size.height - OrbitTokens.topbarHeight)
                    let emptyTopInset = max(64, min(220, canvasHeight * 0.28))
                    VStack(spacing: 12) {
                        if let contextLabel = thread?.workspaceName {
                            Label(contextLabel, systemImage: "folder")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        composerBar(presentsCommandListBelow: true)
                            .frame(width: width)
                            .zIndex(10)
                        Spacer(minLength: 0)
                    }
                    .padding(.top, emptyTopInset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                } else {
                    transcriptArea(contentWidth: width)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if let thread, let pending = OrbitAskHandoffRow.pendingTransition(for: thread, ask: ask) {
                        OrbitAskHandoffRow(
                            from: pending.from,
                            to: pending.to,
                            isPending: true,
                            hairlineColor: Color(nsColor: .separatorColor)
                        )
                        .padding(.horizontal, OrbitTokens.inset)
                        .frame(width: width)
                    }
                    composerBar()
                        .frame(maxWidth: isDrawer ? .infinity : width)
                }
            }
            .frame(width: mainWidth, height: proxy.size.height)
        }
        .onChange(of: activeThreadID) { _, _ in showsThreadList = false }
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
                showsThreadList = false
            }
            if let settledID = recentlySettledID,
                ask.visibleThread(id: settledID, isSpaceLocked: lockedCheck, spaceIDForTab: tabSpaceLookup) == nil
            {
                undoClearTask?.cancel()
                recentlySettledID = nil
            }
            if let pending = threadPendingDeletion,
                !ask.isThreadVisible(pending, isSpaceLocked: lockedCheck, spaceIDForTab: tabSpaceLookup)
            {
                threadPendingDeletion = nil
            }
        }
        .onDisappear { ask.setViewedThread(nil, forSurface: surfaceID) }
        .task(id: thread?.id) {
            if let id = thread?.id { await ask.refreshMemoryReceipts(in: id) }
            if !isDrawer || isDrawerPresented {
                try? await Task.sleep(for: .milliseconds(60))
                if !Task.isCancelled && (!isDrawer || isDrawerPresented) { requestComposerFocus() }
            }
        }
        .task(id: host?.id) {
            guard let hostID = host?.id, ask.remoteProvidersByHost[hostID] == nil else { return }
            await ask.refreshRemoteProviders(for: hostID)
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
            "Delete Thread?",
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
                        showsThreadList = false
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
        let targetThread = showsThreadList ? nil : thread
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
            currentThreadID: { showsThreadList ? nil : activeThreadID },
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
        showsThreadList = false
        return created
    }

    // MARK: - Actions - Header & Threads

    private func header(listing: Bool) -> some View {
        HStack(spacing: 6) {
            if !listing || !isDrawer || thread != nil {
                Button(
                    listing ? "Show Conversation" : "Show Threads",
                    systemImage: listing ? "chevron.left" : "list.bullet"
                ) {
                    showsThreadList.toggle()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .accessibilityIdentifier("orbit-ask-drawer-threads")
            }
            if listing {
                Text("Ask").font(.headline)
            } else {
                threadSwitcherMenu
            }

            Spacer(minLength: 8)

            OrbitButton(
                systemImage: "square.and.pencil",
                accessibilityLabel: "New Thread",
                size: 26,
                iconSize: 12.5
            ) {
                let created = ask.startThread(select: boundThreadID == nil)
                selectThread(created.id)
                requestComposerFocus()
            }
            .accessibilityIdentifier("orbit-ask-new-thread")

            if let onDockToSidebar {
                OrbitButton(
                    systemImage: "sidebar.right",
                    accessibilityLabel: "Open in Side",
                    isEnabled: thread != nil,
                    size: 26,
                    iconSize: 12.5
                ) {
                    if let thread { onDockToSidebar(thread.id) }
                }
                .accessibilityIdentifier("orbit-ask-dock-sidebar")
            } else if let onExpandToFullTab {
                OrbitButton(
                    systemImage: "arrow.up.left.and.arrow.down.right",
                    accessibilityLabel: "Open in Tab",
                    size: 26,
                    iconSize: 12
                ) {
                    onExpandToFullTab()
                }
                .accessibilityIdentifier("orbit-ask-drawer-expand")
            }

            if !listing { overflowMenu }

            if let onCloseDrawer {
                OrbitButton(
                    systemImage: "xmark",
                    accessibilityLabel: "Close Side",
                    size: 26,
                    iconSize: 11.5
                ) {
                    onCloseDrawer()
                }
                .help("Close Side (⌥⌘A)")
                .accessibilityIdentifier("orbit-ask-drawer-close")
            }
        }
        .padding(.horizontal, isDrawer ? 10 : OrbitTokens.inset)
        .frame(height: OrbitTokens.topbarHeight)
    }

    private var overflowMenu: some View {
        OrbitAskOverflowMenuButton {
            Group {
                if let thread {
                    if thread.canSettle || thread.isSettled {
                        Button {
                            toggleSettle(thread)
                        } label: {
                            Label(
                                thread.isSettled ? "Reopen" : "Mark as Done",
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
                        Label("Delete Thread", systemImage: "trash")
                    }
                } else {
                    Button {
                        let created = ask.startThread(select: boundThreadID == nil)
                        selectThread(created.id)
                        requestComposerFocus()
                    } label: {
                        Label("New Thread", systemImage: "square.and.pencil")
                    }
                }
            }
            .labelStyle(.titleAndIcon)
        }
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

    private var threadSwitcherMenu: some View {
        Menu {
            OrbitAskThreadMenuContent(
                buckets: ask.triageBuckets(
                    workingShelfEnabled: workingShelfEnabled,
                    isSpaceLocked: isSpaceLocked,
                    spaceIDForTab: spaceIDForTab
                ),
                selectedThreadID: thread?.id,
                onSelect: { selectThread($0) },
                onNewThread: {
                    let created = ask.startThread(select: boundThreadID == nil)
                    selectThread(created.id)
                    requestComposerFocus()
                },
                maxItemsPerSection: 15
            )
            .labelStyle(.titleAndIcon)
        } label: {
            let headerTitle: String = {
                guard let t = thread, !t.turns.isEmpty else { return "Ask" }
                let trimmed = t.title.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty || trimmed == "New Thread" ? "Ask" : trimmed
            }()
            Text(verbatim: headerTitle)
                .font(.system(size: OrbitTokens.prose, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel("Ask conversations")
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
            showsThreadList = false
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
        showsThreadList = false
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
        recentlySettledID = id
        undoClearTask?.cancel()
        undoClearTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled && recentlySettledID == id {
                withAnimation(.easeOut(duration: 0.18)) { recentlySettledID = nil }
            }
        }
    }

    private func undoSettle() {
        guard let id = recentlySettledID,
            ask.visibleThread(id: id, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab) != nil
        else { return }
        undoClearTask?.cancel()
        ask.unsettleThread(id)
        selectThread(id)
        withAnimation(.easeOut(duration: 0.16)) { recentlySettledID = nil }
    }

    private func ensureActiveThread() -> BrowserAskThread {
        if let thread { return thread }
        return startFreshThread()
    }

    // MARK: - Actions - Transcript

    @ViewBuilder
    private func transcriptArea(contentWidth: CGFloat) -> some View {
        if let thread, !thread.turns.isEmpty {
            let bodySize: CGFloat = isDrawer ? 13 : 14
            OrbitAskTranscriptScrollView(
                scrollIdentity: thread.id,
                isRunning: thread.isRunning,
                bottomInset: isDrawer ? 12 : 16,
                scrollToBottomTrigger: scrollToBottomTrigger
            ) {
                LazyVStack(alignment: .leading, spacing: isDrawer ? 20 : 28) {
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
                }
                .frame(width: max(0, contentWidth - 2 * OrbitTokens.inset), alignment: .leading)
                .padding(.horizontal, OrbitTokens.inset)
                .padding(.vertical, isDrawer ? OrbitTokens.inset : 22)
                .frame(maxWidth: .infinity, alignment: .center)
            }
        } else {
            VStack(spacing: 8) {
                if let contextLabel = thread?.workspaceName {
                    Label(contextLabel, systemImage: "folder")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Text("Ask anything about this page or a task.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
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

/// Quiet header overflow `Menu` button with native hover ink and fill.
private struct OrbitAskOverflowMenuButton<Content: View>: View {
    @ViewBuilder let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Menu(content: content) {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isHovered ? .primary : .secondary)
                .frame(width: 26, height: 26)
                .background {
                    if isHovered {
                        RoundedRectangle(cornerRadius: OrbitTokens.controlCornerRadius, style: .continuous)
                            .fill(.quaternary)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: OrbitTokens.controlCornerRadius, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : OrbitTokens.microSpring) {
                isHovered = hovering
            }
        }
        .accessibilityLabel("More actions")
        .help("More actions")
        .accessibilityIdentifier("orbit-ask-overflow-menu")
    }
}
