import AppKit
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

/// Ultra-minimal Typst/Orbit Ask view for when an Ask thread is opened as a normal Tab
/// or normal Orbit Split Pane. 100% self-contained with zero legacy Ohm chrome dependencies.
struct OrbitAskTabView: View {
    // MARK: - Variables

    /// Optional independent thread binding (used by Ask Side so it never collides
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
                .background { if onCloseDrawer == nil { Color(nsColor: .textBackgroundColor) } }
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
    private static let defaultThreadSidebarWidth: Double = 248
    private static let threadSidebarWidthRange: ClosedRange<Double> = 190...440

    // MARK: - Variables

    let ask: AskSessionStore
    let boundThreadID: Binding<UUID?>?
    let isDrawerPresented: Bool
    let onOpenSettings: ((BrowserSettingsDestination?) -> Void)?
    let onExpandToFullTab: (() -> Void)?
    let onDockToSidebar: ((UUID) -> Void)?
    let onCloseDrawer: (() -> Void)?

    @Environment(BrowserRootModel.self) private var model: BrowserRootModel?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isComposerFocused = false
    @State private var focusRequest = 0
    @AppStorage("ohm.ask.workingShelfEnabled") private var workingShelfEnabled = true
    @AppStorage("orbit.ask.showsThreadSidebar") private var showsThreadSidebar = true
    @AppStorage("orbit.ask.threadSidebarWidth") private var storedThreadSidebarWidth: Double = 248
    @State private var liveThreadSidebarWidth: Double?
    @State private var recentlySettledID: UUID?
    @State private var undoClearTask: Task<Void, Never>?
    @State private var surfaceID = UUID()
    @State private var isNearBottom = true
    @State private var hasUnseenUpdates = false
    @State private var scrollToBottomRequest = 0
    @State private var emptyComposerBottomY: CGFloat = 0
    @State private var threadPendingDeletion: BrowserAskThread?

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
        return { tabID in
            for workspace in browser.core.state.workspaces.values {
                for space in workspace.spaces.models where space.tabs.model(tabID) != nil {
                    return space.id
                }
            }
            return nil
        }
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
    private var visibleThreadID: UUID? { (!isDrawer || isDrawerPresented) ? activeThreadID : nil }
    private var thread: BrowserAskThread? {
        if let id = activeThreadID {
            return ask.visibleThread(id: id, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
        }
        return boundThreadID == nil
            ? ask.visibleSelectedThread(isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
            : nil
    }
    private var host: BrowserAskHost? { ask.host(of: thread) }
    private var hasOnlineLinkedMac: Bool { ask.hosts.contains { !$0.isLocal && $0.isReachable } }
    private var trimmedPrompt: String { ask.draft(for: thread?.id).trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isUniversalNewTab: Bool { !isDrawer && (thread?.turns.isEmpty ?? true) }
    private var favoriteTabs: [TabStateModel] {
        guard isUniversalNewTab, trimmedPrompt.isEmpty, let model, !model.selectedSpaceIsLocked else { return [] }
        return Array((model.browser.shownSpace?.shownPins ?? []).prefix(6))
    }
    private var restingThreadSidebarWidth: CGFloat {
        CGFloat(
            min(
                Self.threadSidebarWidthRange.upperBound,
                max(Self.threadSidebarWidthRange.lowerBound, storedThreadSidebarWidth)
            )
        )
    }

    private var effectiveThreadSidebarWidth: CGFloat {
        guard let liveThreadSidebarWidth else { return restingThreadSidebarWidth }
        return CGFloat(
            min(
                Self.threadSidebarWidthRange.upperBound,
                max(Self.threadSidebarWidthRange.lowerBound, liveThreadSidebarWidth)
            )
        )
    }

    // MARK: - Body

    var body: some View {
        GeometryReader { proxy in
            let canShowSidebar = !isDrawer && proxy.size.width >= 720
            let sidebarVisible = canShowSidebar && showsThreadSidebar
            let sidebarWidth: CGFloat = sidebarVisible ? effectiveThreadSidebarWidth : 0
            let mainWidth = max(0, proxy.size.width - sidebarWidth)
            let width = isDrawer ? mainWidth : min(mainWidth, Self.readingWidth + 2 * OrbitTokens.inset)
            let isCenteredEmpty = !isDrawer && (thread?.turns.isEmpty ?? true)
            let sidebarAnimation: Animation? =
                reduceMotion ? nil : (sidebarVisible ? OrbitTokens.sidebarOpenSpring : OrbitTokens.sidebarCloseSpring)

            HStack(spacing: 0) {
                if !isDrawer {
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
                        onNewThread: { hostID, workspacePath in
                            let created = ask.startThread(
                                on: hostID, workspacePath: workspacePath, select: boundThreadID == nil)
                            selectThread(created.id)
                            requestComposerFocus()
                        },
                        isSpaceLocked: isSpaceLocked,
                        spaceIDForTab: spaceIDForTab
                    )
                    .frame(width: effectiveThreadSidebarWidth)
                    .frame(maxHeight: .infinity)
                    .offset(x: sidebarVisible ? 0 : -12)
                    .opacity(sidebarVisible ? 1 : 0)
                    .overlay(alignment: .trailing) {
                        if sidebarVisible {
                            Rectangle()
                                .fill(OrbitTokens.hairlineDivider(for: colorScheme))
                                .frame(width: 0.5)
                                .overlay {
                                    OrbitResizeSeam(
                                        width: $storedThreadSidebarWidth,
                                        currentWidth: restingThreadSidebarWidth,
                                        range: Self.threadSidebarWidthRange,
                                        defaultWidth: Self.defaultThreadSidebarWidth,
                                        invertDelta: false,
                                        liveWidth: $liveThreadSidebarWidth,
                                        accessibilityLabel: "Resize Thread Sidebar"
                                    )
                                }
                                .zIndex(1)
                        }
                    }
                    .frame(width: sidebarWidth, alignment: .leading)
                    .clipped()
                    .allowsHitTesting(sidebarVisible)
                    .accessibilityHidden(!sidebarVisible)
                }

                VStack(spacing: 0) {
                    header(showsSidebarToggle: canShowSidebar).frame(maxWidth: .infinity)
                    if !isDrawer {
                        Rectangle().fill(OrbitTokens.hairlineDivider(for: colorScheme)).frame(height: 0.5)
                    }
                    if isCenteredEmpty {
                        let canvasHeight = max(0, proxy.size.height - OrbitTokens.topbarHeight)
                        let emptyTopInset = max(64, min(220, canvasHeight * 0.28))
                        let remainingBelowComposer =
                            emptyComposerBottomY > 0
                            ? canvasHeight - emptyComposerBottomY - 18
                            : canvasHeight - emptyTopInset - 150
                        let availableDropdownHeight = min(280, max(0, remainingBelowComposer))
                        VStack(spacing: 14) {
                            if let contextLabel = thread?.workspaceName {
                                Label(contextLabel, systemImage: "folder")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            } else if let host, !host.isLocal {
                                Label(host.name, systemImage: host.symbol)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            composerBar(dropdownMaxHeight: availableDropdownHeight)
                                .frame(width: width)
                                .onGeometryChange(for: CGFloat.self) {
                                    $0.frame(in: .named("orbitEmptyCanvas")).maxY
                                } action: {
                                    emptyComposerBottomY = $0
                                }
                                .zIndex(10)
                            if !favoriteTabs.isEmpty, let model {
                                OrbitStartFavoritesGrid(tabs: favoriteTabs, model: model)
                                    .frame(maxWidth: width)
                                    .padding(.top, 6)
                                    .transition(.opacity)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.top, emptyTopInset)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .coordinateSpace(name: "orbitEmptyCanvas")
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: favoriteTabs.isEmpty)
                    } else {
                        transcriptArea(contentWidth: width)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if let thread, let pending = OrbitAskHandoffRow.pendingTransition(for: thread, ask: ask) {
                            OrbitAskHandoffRow(
                                from: pending.from,
                                to: pending.to,
                                isPending: true,
                                hairlineColor: OrbitTokens.hairlineDivider(for: colorScheme)
                            )
                            .padding(.horizontal, OrbitTokens.inset)
                            .frame(width: width)
                        }
                        composerBar().frame(width: width)
                    }
                }
                .frame(width: mainWidth, height: proxy.size.height)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .animation(sidebarAnimation, value: sidebarVisible)
            .background {
                if !isDrawer {
                    ZStack {
                        Color(nsColor: .textBackgroundColor)
                        OrbitSpaceAtmosphere(
                            style: .canvas,
                            spaceTint: model?.activeSpaceTint
                        )
                        .opacity(isUniversalNewTab ? 1 : 0)
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: isUniversalNewTab)
                }
            }
        }
        .onChange(of: visibleThreadID, initial: true) { _, viewedID in
            ask.setViewedThread(viewedID, forSurface: surfaceID)
        }
        .onChange(of: lockedSpaceIDs) { _, locked in
            let lockedCheck: (UUID) -> Bool = { locked.contains($0) }
            let tabSpaceLookup = spaceIDForTab
            if let boundID = boundThreadID?.wrappedValue,
                ask.visibleThread(id: boundID, isSpaceLocked: lockedCheck, spaceIDForTab: tabSpaceLookup) == nil
            {
                boundThreadID?.wrappedValue = nil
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
        .onChange(of: model?.chrome.startPageFocusRequest) { _, _ in
            guard !isDrawer else { return }
            selectThread(nil)
            requestComposerFocus()
        }
        .onDisappear { ask.setViewedThread(nil, forSurface: surfaceID) }
        .task(id: thread?.id) {
            if let id = thread?.id { await ask.refreshMemoryReceipts(in: id) }
            if !isDrawer || isDrawerPresented {
                try? await Task.sleep(for: .milliseconds(60))
                if !Task.isCancelled && (!isDrawer || isDrawerPresented) { requestComposerFocus() }
            }
        }
        .onAppear {
            if !isDrawer {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { requestComposerFocus() }
            }
        }
        .onChange(of: isDrawerPresented, initial: true) { _, presented in
            guard isDrawer else { return }
            if presented {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    if isDrawerPresented { requestComposerFocus() }
                }
            } else {
                isComposerFocused = false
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

    private func composerBar(dropdownMaxHeight: CGFloat = 280) -> some View {
        OrbitAskComposerView(
            ask: ask,
            model: model,
            thread: thread,
            host: host,
            isUniversalNewTab: isUniversalNewTab,
            isFullTab: !isDrawer,
            isVisible: !isDrawer || isDrawerPresented,
            readingWidth: isDrawer ? .infinity : Self.readingWidth,
            dropdownMaxHeight: dropdownMaxHeight,
            focusRequest: focusRequest,
            isComposerFocused: $isComposerFocused,
            onOpenSettings: onOpenSettings,
            onCloseDrawer: onCloseDrawer,
            currentThreadID: { activeThreadID },
            ensureActiveThread: ensureActiveThread
        )
    }

    // MARK: - Actions - Header & Threads

    private func header(showsSidebarToggle: Bool) -> some View {
        let sidebarVisible = showsSidebarToggle && showsThreadSidebar
        return HStack(spacing: 4) {
            if showsSidebarToggle {
                OrbitButton(
                    systemImage: "sidebar.left",
                    accessibilityLabel: showsThreadSidebar ? "Hide Threads Sidebar" : "Show Threads Sidebar",
                    size: 26,
                    iconSize: 12.5
                ) {
                    withAnimation(
                        reduceMotion
                            ? nil
                            : (showsThreadSidebar ? OrbitTokens.sidebarCloseSpring : OrbitTokens.sidebarOpenSpring)
                    ) { showsThreadSidebar.toggle() }
                }
            }
            if !sidebarVisible {
                threadSwitcherMenu.layoutPriority(0)
            } else if let thread, !thread.turns.isEmpty {
                Text(verbatim: thread.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.86))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 8)

            if hasOnlineLinkedMac {
                OrbitAskHostMenu(
                    ask: ask,
                    selectedHostID: thread?.hostDeviceID,
                    isDisabled: thread?.isRunning == true
                ) { hostID in
                    ask.setHost(hostID, for: ensureActiveThread().id)
                }
                .padding(.trailing, 4)
            }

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

            overflowMenu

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
                                Label("Change Folder…", systemImage: "folder.badge.plus")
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
                            Label("Clear Folder", systemImage: "xmark.circle")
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
            Group {
                Button {
                    let created = ask.startThread(select: boundThreadID == nil)
                    selectThread(created.id)
                    requestComposerFocus()
                } label: {
                    Label("New Thread", systemImage: "square.and.pencil")
                }

                let buckets = ask.triageBuckets(
                    workingShelfEnabled: workingShelfEnabled,
                    isSpaceLocked: isSpaceLocked,
                    spaceIDForTab: spaceIDForTab
                )
                let activeList = buckets.pinned + buckets.active
                if !activeList.isEmpty {
                    Divider()
                    ForEach(activeList.prefix(15)) { item in
                        Button {
                            selectThread(item.id)
                        } label: {
                            Label(item.title, systemImage: item.id == thread?.id ? "checkmark" : "bubble.left")
                        }
                    }
                }
                if !buckets.working.isEmpty {
                    Divider()
                    Section("Working (\(buckets.working.count))") {
                        ForEach(buckets.working.prefix(10)) { item in
                            Button {
                                selectThread(item.id)
                            } label: {
                                Label(
                                    item.title,
                                    systemImage: item.id == thread?.id ? "checkmark" : "ellipsis.circle"
                                )
                            }
                        }
                    }
                }
                if !buckets.settled.isEmpty {
                    Menu {
                        ForEach(buckets.settled.prefix(25)) { item in
                            Button {
                                selectThread(item.id)
                            } label: {
                                Label(
                                    item.title,
                                    systemImage: item.id == thread?.id ? "checkmark" : "checkmark.circle"
                                )
                            }
                        }
                        .labelStyle(.titleAndIcon)
                    } label: {
                        Label("Settled (\(buckets.settled.count))", systemImage: "checkmark.circle")
                    }
                }
            }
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
            selectThread(buckets.pinned.first?.id ?? buckets.active.first?.id ?? buckets.working.first?.id)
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
        let created = ask.startThread(select: boundThreadID == nil)
        if let boundThreadID {
            let pendingDraft = ask.draft(for: nil)
            if !pendingDraft.isEmpty {
                ask.setDraft(pendingDraft, for: created.id)
                ask.setDraft("", for: nil)
            }
            ask.bindThread(created.id, toTab: model?.browser.shownTab?.id, spaceID: model?.browser.shownSpace?.id)
            boundThreadID.wrappedValue = created.id
        }
        return created
    }

    // MARK: - Actions - Transcript

    @ViewBuilder
    private func transcriptArea(contentWidth: CGFloat) -> some View {
        if let thread, !thread.turns.isEmpty {
            let opensAtTop = !thread.isRunning && thread.turns.count == 1
            let bodySize: CGFloat = isDrawer ? 13 : 14
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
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
                                        hairlineColor: OrbitTokens.hairlineDivider(for: colorScheme)
                                    )
                                }
                                OrbitAskTurnView(
                                    turn: turn,
                                    isSteeredTurn: turn.isSteered,
                                    isRemoteHost: thread.hostDeviceID != nil,
                                    isCompact: isDrawer,
                                    bodyFontSize: bodySize,
                                    resolvingApprovalIDs: ask.resolvingApprovalIDs,
                                    approvalErrorsByID: ask.approvalErrorsByID,
                                    pendingApprovalCount: turn.pendingApprovals.count,
                                    answer: { approvalID, allowed, path in
                                        ask.answer(approvalID, allowed: allowed, chosenWorkspacePath: path)
                                    },
                                    takeOver: thread.boundTabID != nil ? { ask.takeOver(thread.id) } : nil,
                                    retry: turn.id == thread.turns.last?.id
                                        ? { ask.retry(turn.id, in: thread.id) } : nil,
                                    retryBlocker: ask.sendBlocker(in: thread),
                                    allowAlways: thread.hostDeviceID == nil ? { ask.allowAlways($0) } : nil
                                )
                            }
                        }
                        Color.clear.frame(height: 1).id("ask-transcript-bottom")
                    }
                    .frame(width: max(0, contentWidth - 2 * OrbitTokens.inset), alignment: .leading)
                    .padding(.horizontal, OrbitTokens.inset)
                    .padding(.vertical, isDrawer ? OrbitTokens.inset : 22)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .id(thread.id)
                .transaction { $0.animation = nil }
                .orbitScrollEdgeFade(top: 6, bottom: 16)
                .defaultScrollAnchor(.top, for: .alignment)
                .defaultScrollAnchor(opensAtTop ? .top : .bottom, for: .initialOffset)
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    let maxY = max(0, geometry.contentSize.height - geometry.containerSize.height)
                    return maxY - geometry.contentOffset.y <= 96
                } action: { _, nearBottom in
                    isNearBottom = nearBottom
                    if nearBottom { hasUnseenUpdates = false }
                }
                .onChange(of: thread.id) {
                    isNearBottom = !opensAtTop
                    hasUnseenUpdates = false
                }
                .onChange(of: thread.turns.last?.reply) { followTranscript(proxy: proxy) }
                .onChange(of: thread.turns.last?.reasoning) { followTranscript(proxy: proxy) }
                .onChange(of: thread.turns.last?.steps.count) { followTranscript(proxy: proxy) }
                .onChange(of: thread.turns.count) { followTranscript(proxy: proxy) }
                .onChange(of: scrollToBottomRequest) {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                        proxy.scrollTo("ask-transcript-bottom", anchor: .bottom)
                    }
                    isNearBottom = true
                    hasUnseenUpdates = false
                }
                .overlay(alignment: .bottom) {
                    if !isNearBottom {
                        Button {
                            scrollToBottomRequest += 1
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.down").font(.system(size: 10, weight: .semibold))
                                Text("Jump to latest").font(.system(size: 12, weight: .medium))
                                if hasUnseenUpdates {
                                    Circle()
                                        .fill(OrbitTokens.primaryInk(for: colorScheme))
                                        .frame(width: 5, height: 5)
                                }
                            }
                            .foregroundStyle(OrbitTokens.primaryInk(for: colorScheme))
                            .padding(.horizontal, 12)
                            .frame(height: 28)
                            .background {
                                Capsule(style: .continuous)
                                    .fill(Color(nsColor: .windowBackgroundColor).opacity(0.94))
                                    .overlay {
                                        Capsule(style: .continuous)
                                            .strokeBorder(OrbitTokens.hairlineDivider(for: colorScheme), lineWidth: 0.5)
                                    }
                            }
                            .shadow(
                                color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.10),
                                radius: 8,
                                y: 2
                            )
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, 10)
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .scale(scale: CGFloat(DesignMotion.entranceScale)))
                        )
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isNearBottom)
            }
        } else {
            VStack(spacing: 6) {
                if let workspaceName = thread?.workspaceName {
                    Text(verbatim: workspaceName).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func followTranscript(proxy: ScrollViewProxy) {
        if isNearBottom {
            proxy.scrollTo("ask-transcript-bottom", anchor: .bottom)
        } else {
            hasUnseenUpdates = true
        }
    }
}

/// Quiet header overflow `Menu` button matching `OrbitButton`'s resting/hover ink and fill.
private struct OrbitAskOverflowMenuButton<Content: View>: View {
    @ViewBuilder let content: () -> Content

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Menu(content: content) {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(
                    isHovered ? OrbitTokens.primaryInk(for: colorScheme) : OrbitTokens.secondaryInk(for: colorScheme)
                )
                .frame(width: 26, height: 26)
                .background {
                    if isHovered {
                        RoundedRectangle(cornerRadius: OrbitTokens.controlCornerRadius, style: .continuous)
                            .fill(OrbitTokens.hoverFill(for: colorScheme))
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
