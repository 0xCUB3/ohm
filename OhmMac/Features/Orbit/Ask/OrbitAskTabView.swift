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
        return .init(id: id, address: url.absoluteString, title: title)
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
        self.init(link: link, title: page.live.title)
    }
}

/// Ultra-minimal Typst/Orbit Ask view for when an Ask thread is opened as a normal Tab
/// or normal Orbit Split Pane. 100% self-contained with zero legacy Ohm chrome dependencies.
struct OrbitAskTabView: View {
    // MARK: - Variables

    /// Optional independent thread binding (used by the Companion Ask Drawer so it never collides
    /// with the full Ask tab's `ask.selectedThreadID`).
    var boundThreadID: Binding<UUID?>? = nil
    var isDrawerPresented: Bool = false
    var isSourcePickerPresented: Binding<Bool>? = nil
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
                    externalSourcePickerPresented: isSourcePickerPresented,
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

    static let readingWidth: CGFloat = 740
    private static let defaultThreadSidebarWidth: Double = 248
    private static let threadSidebarWidthRange: ClosedRange<Double> = 190...440

    // MARK: - Variables

    let ask: AskSessionStore
    let boundThreadID: Binding<UUID?>?
    let isDrawerPresented: Bool
    let externalSourcePickerPresented: Binding<Bool>?
    let onOpenSettings: ((BrowserSettingsDestination?) -> Void)?
    let onExpandToFullTab: (() -> Void)?
    let onDockToSidebar: ((UUID) -> Void)?
    let onCloseDrawer: (() -> Void)?

    @Environment(BrowserRootModel.self) private var model: BrowserRootModel?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isComposerFocused: Bool
    @State private var chosen: [BrowserAskPageContext.Source] = []
    @State private var sourceError = false
    @State private var localShowsSourcePicker = false
    @State private var submitRequest = 0
    @AppStorage("orbit.ask.showsThreadSidebar") private var showsThreadSidebar = true
    @AppStorage("orbit.ask.threadSidebarWidth") private var storedThreadSidebarWidth: Double = 248
    @State private var liveThreadSidebarWidth: Double?
    @State private var recentlySettledID: UUID?
    @State private var undoClearTask: Task<Void, Never>?
    @State private var surfaceID = UUID()
    @State private var isNearBottom = true
    @State private var hasUnseenUpdates = false
    @State private var scrollToBottomRequest = 0

    private var isDrawer: Bool { onCloseDrawer != nil }
    private var activeThreadID: UUID? {
        if let boundThreadID { return boundThreadID.wrappedValue }
        return ask.selectedThreadID
    }
    private var visibleThreadID: UUID? { (!isDrawer || isDrawerPresented) ? activeThreadID : nil }
    private var thread: BrowserAskThread? {
        if let id = activeThreadID { return ask.thread(id) }
        return boundThreadID == nil ? ask.selectedThread : nil
    }
    private var host: BrowserAskHost? { ask.host(of: thread) }
    private var hasOnlineLinkedMac: Bool { ask.hosts.contains { !$0.isLocal && $0.isReachable } }
    private var trimmedPrompt: String { ask.draft(for: thread?.id).trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isUniversalNewTab: Bool { !isDrawer && (thread?.turns.isEmpty ?? true) }
    private var showsFolderInHeader: Bool {
        !isDrawer && showsThreadSidebar && !(thread?.turns.isEmpty ?? true) && thread?.workspaceName != nil
    }
    private var favoriteTabs: [TabStateModel] {
        guard isUniversalNewTab, trimmedPrompt.isEmpty, let model, !model.selectedSpaceIsLocked else { return [] }
        return Array((model.browser.shownSpace?.shownPins ?? []).prefix(6))
    }
    private var effectiveThreadSidebarWidth: CGFloat {
        CGFloat(
            min(
                Self.threadSidebarWidthRange.upperBound,
                max(Self.threadSidebarWidthRange.lowerBound, liveThreadSidebarWidth ?? storedThreadSidebarWidth)
            )
        )
    }
    private var showsSourcePickerBinding: Binding<Bool> {
        externalSourcePickerPresented ?? $localShowsSourcePicker
    }
    private var showsSourcePicker: Bool {
        get { showsSourcePickerBinding.wrappedValue }
        nonmutating set { showsSourcePickerBinding.wrappedValue = newValue }
    }

    // MARK: - Body

    var body: some View {
        GeometryReader { proxy in
            let canShowSidebar = !isDrawer && proxy.size.width >= 720
            let sidebarVisible = canShowSidebar && showsThreadSidebar
            let sidebarWidth: CGFloat = sidebarVisible ? effectiveThreadSidebarWidth : 0
            let mainWidth = max(0, proxy.size.width - sidebarWidth)
            let width = min(mainWidth, Self.readingWidth + 2 * OrbitTokens.inset)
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
                            isComposerFocused = true
                        },
                        onSettle: { settleWithUndo($0) },
                        onUndoSettle: { undoSettle() },
                        onNewThread: { hostID, workspacePath in
                            let created = ask.startThread(
                                on: hostID, workspacePath: workspacePath, select: boundThreadID == nil)
                            selectThread(created.id)
                            isComposerFocused = true
                        }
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
                                    OrbitSidebarResizeHandle(
                                        width: $storedThreadSidebarWidth,
                                        range: Self.threadSidebarWidthRange,
                                        defaultWidth: Self.defaultThreadSidebarWidth,
                                        invertDelta: false,
                                        liveWidth: $liveThreadSidebarWidth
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
                        ZStack(alignment: .bottomLeading) {
                            VStack(spacing: 14) {
                                Spacer(minLength: 0)
                                if let contextLabel = thread?.workspaceName {
                                    Label(contextLabel, systemImage: "folder")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                } else if let host, !host.isLocal {
                                    Label(host.name, systemImage: host.symbol)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                }
                                composerBar.frame(width: width)
                                if !favoriteTabs.isEmpty, let model {
                                    OrbitStartFavoritesGrid(tabs: favoriteTabs, model: model)
                                        .frame(maxWidth: width)
                                        .padding(.top, 6)
                                }
                                Spacer(minLength: 0)
                                Spacer(minLength: 0)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                            sourcePickerOverlay(
                                leading: max(OrbitTokens.inset, (mainWidth - width) / 2 + OrbitTokens.inset),
                                bottom: 18)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ZStack(alignment: .bottomLeading) {
                            transcriptArea(width: width).frame(width: width).frame(maxHeight: .infinity)
                            sourcePickerOverlay(leading: OrbitTokens.inset, bottom: 6)
                        }
                        .frame(width: width)
                        .frame(maxHeight: .infinity)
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
                        composerBar.frame(width: width)
                    }
                }
                .frame(width: mainWidth, height: proxy.size.height)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .animation(sidebarAnimation, value: sidebarVisible)
            .background {
                if !isDrawer {
                    ZStack {
                        if isUniversalNewTab {
                            OrbitSpaceAtmosphere(
                                style: .canvas,
                                spaceTint: OrbitWindowBackgroundView.spaceTint(for: model)
                            )
                            .transition(.opacity)
                        } else {
                            Color(nsColor: .textBackgroundColor)
                        }
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: isUniversalNewTab)
                }
            }
            .onExitCommand { if showsSourcePicker { showsSourcePicker = false } }
        }
        .onChange(of: visibleThreadID, initial: true) { _, viewedID in
            ask.setViewedThread(viewedID, forSurface: surfaceID)
        }
        .onChange(of: model?.chrome.startPageFocusRequest) { _, _ in
            guard !isDrawer else { return }
            selectThread(nil)
            showsSourcePicker = false
            isComposerFocused = true
        }
        .onDisappear { ask.setViewedThread(nil, forSurface: surfaceID) }
        .onChange(of: thread?.hostDeviceID) {
            chosen = []
            sourceError = false
        }
        .task(id: thread?.id) {
            chosen = []
            sourceError = false
            showsSourcePicker = false
            if let id = thread?.id { await ask.refreshMemoryReceipts(in: id) }
            if !isDrawer || isDrawerPresented {
                try? await Task.sleep(for: .milliseconds(60))
                if !Task.isCancelled && (!isDrawer || isDrawerPresented) { isComposerFocused = true }
            }
        }
        .onAppear {
            if !isDrawer {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { isComposerFocused = true }
            }
        }
        .onChange(of: isDrawerPresented, initial: true) { _, presented in
            guard isDrawer else { return }
            if presented {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    if isDrawerPresented { isComposerFocused = true }
                }
            } else {
                isComposerFocused = false
            }
        }
    }

    // MARK: - Actions - Composer & Source Picker

    private var composerBar: some View {
        OrbitAskComposerView(
            ask: ask,
            model: model,
            thread: thread,
            host: host,
            isUniversalNewTab: isUniversalNewTab,
            isDrawerPresented: isDrawerPresented,
            isFullTab: !isDrawer,
            showsFolderInHeader: showsFolderInHeader,
            readingWidth: Self.readingWidth,
            submitRequest: submitRequest,
            isComposerFocused: $isComposerFocused,
            chosen: $chosen,
            sourceError: $sourceError,
            showsSourcePicker: showsSourcePickerBinding,
            onOpenSettings: onOpenSettings,
            currentThreadID: { activeThreadID },
            ensureActiveThread: ensureActiveThread
        )
    }

    @ViewBuilder
    private func sourcePickerOverlay(leading: CGFloat, bottom: CGFloat) -> some View {
        if showsSourcePicker {
            Color.clear.contentShape(Rectangle()).onTapGesture { showsSourcePicker = false }
            sourcePickerPopover
                .orbitFloatCard(cornerRadius: OrbitTokens.peekCornerRadius, colorScheme: colorScheme)
                .padding(.leading, leading)
                .padding(.bottom, bottom)
                .transition(.orbitFluidPop(anchor: .bottomLeading))
        }
    }

    private var sourcePickerPopover: some View {
        let openSources = model?.browser.shownSpace?.tabs.models.compactMap { model?.askSource($0.id) } ?? []
        return VStack(alignment: .leading, spacing: 2) {
            if chosen.isEmpty, let turn = thread?.turns.last, !turn.state.isRunning,
                let sources = turn.attachedPage?.sources, !sources.isEmpty
            {
                Button {
                    chosen = sources
                    sourceError = false
                    showsSourcePicker = false
                    isComposerFocused = true
                    if trimmedPrompt.isEmpty { ask.setDraft(turn.prompt, for: thread?.id) }
                } label: {
                    Label("Edit Compared Tabs", systemImage: "pencil").frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)

                Button {
                    chosen = sources
                    showsSourcePicker = false
                    ask.setDraft(turn.prompt, for: thread?.id)
                    submitRequest += 1
                } label: {
                    Label("Refresh Comparison", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .disabled(!trimmedPrompt.isEmpty || ask.sendBlocker(in: thread) != nil)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)

                Divider().padding(.vertical, 4)
            }

            if openSources.isEmpty {
                Text("No open web pages to compare")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            } else {
                let sourceRows = VStack(alignment: .leading, spacing: 2) {
                    ForEach(openSources) { source in
                        let picked = chosen.contains { $0.id == source.id }
                        Button {
                            sourceError = false
                            if picked {
                                chosen.removeAll { $0.id == source.id }
                            } else if chosen.count < 6 {
                                chosen.append(source)
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: picked ? "checkmark" : "rectangle.on.rectangle")
                                    .font(.system(size: 11, weight: picked ? .semibold : .regular))
                                    .foregroundStyle(picked ? Color.accentColor : Color.secondary)
                                    .frame(width: 14)
                                Text(verbatim: source.title)
                                    .font(.system(size: 12.5))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!picked && chosen.count >= 6)
                    }
                }
                ViewThatFits(in: .vertical) {
                    sourceRows
                    ScrollView { sourceRows }.frame(maxHeight: 220)
                }
            }

            if !chosen.isEmpty {
                Divider().padding(.vertical, 4)
                Button {
                    chosen = []
                    sourceError = false
                    showsSourcePicker = false
                } label: {
                    Label("Clear Tabs", systemImage: "xmark")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }
        }
        .font(.system(size: 12.5))
        .padding(8)
        .frame(width: 260)
    }

    // MARK: - Actions - Header & Threads

    private func header(showsSidebarToggle: Bool) -> some View {
        let sidebarVisible = showsSidebarToggle && showsThreadSidebar
        return HStack(spacing: 8) {
            if showsSidebarToggle {
                Button("Toggle Threads", systemImage: "sidebar.left") {
                    withAnimation(
                        reduceMotion
                            ? nil
                            : (showsThreadSidebar ? OrbitTokens.sidebarCloseSpring : OrbitTokens.sidebarOpenSpring)
                    ) { showsThreadSidebar.toggle() }
                }
                .fixedSize()
                .help(showsThreadSidebar ? "Hide Threads Sidebar" : "Show Threads Sidebar")
            }
            if !sidebarVisible {
                threadSwitcherMenu.layoutPriority(0)
            } else if let thread, !thread.turns.isEmpty {
                HStack(spacing: 6) {
                    Text(verbatim: thread.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.85))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let workspaceName = thread.workspaceName {
                        Menu {
                            Group {
                                if thread.hostDeviceID == nil {
                                    Button {
                                        OrbitAskComposerView.chooseWorkspaceFolder(
                                            currentPath: thread.workspacePath,
                                            ask: ask,
                                            ensureThread: ensureActiveThread
                                        )
                                    } label: {
                                        Label("Change Folder…", systemImage: "folder.badge.plus")
                                    }
                                    if let path = thread.workspacePath {
                                        Button {
                                            NSWorkspace.shared.activateFileViewerSelecting([
                                                URL(fileURLWithPath: path, isDirectory: true)
                                            ])
                                        } label: {
                                            Label("Reveal in Finder", systemImage: "arrow.up.forward.square")
                                        }
                                    }
                                    Divider()
                                }
                                Button(role: .destructive) {
                                    ask.setWorkspace(nil, for: thread.id)
                                } label: {
                                    Label("Clear Folder", systemImage: "xmark.circle")
                                }
                            }
                            .labelStyle(.titleAndIcon)
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "folder").font(.system(size: 9.5))
                                Text(verbatim: workspaceName).font(.system(size: 11)).lineLimit(1)
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background { Capsule().fill(Color.primary.opacity(0.055)) }
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .disabled(thread.isRunning)
                    }
                }
            }
            Spacer(minLength: 8)
            if let thread, thread.canSettle || thread.isSettled {
                Button {
                    toggleSettle(thread)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: thread.isSettled ? "checkmark.circle.fill" : "checkmark.circle")
                            .font(.system(size: 11.5, weight: .medium))
                        Text(thread.isSettled ? "Settled" : "Settle").font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(thread.isSettled ? Color.green : Color.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(thread.isSettled ? 0.08 : 0.045))
                    }
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(thread.isSettled ? "Unsettle thread" : "Settle thread")
            }
            if let thread, thread.boundTabID != nil && (thread.isRunning || thread.leaseHeldByUser) {
                Button {
                    if thread.leaseHeldByUser { ask.handBack(thread.id) } else { ask.takeOver(thread.id) }
                } label: {
                    Text(thread.leaseHeldByUser ? "Resume" : "Take Over")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background {
                            RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.06))
                        }
                }
                .buttonStyle(.plain)
                .fixedSize()
            }
            if hasOnlineLinkedMac {
                OrbitAskHostMenu(
                    ask: ask,
                    selectedHostID: thread?.hostDeviceID,
                    isDisabled: thread?.isRunning == true
                ) { hostID in
                    ask.setHost(hostID, for: ensureActiveThread().id)
                }
                .fixedSize()
            }
            if !isDrawer && !sidebarVisible {
                Button("New Thread", systemImage: "plus") {
                    let created = ask.startThread(select: boundThreadID == nil)
                    selectThread(created.id)
                    isComposerFocused = true
                }
                .fixedSize()
                .help("New Thread")
                .accessibilityIdentifier("orbit-ask-new-thread")
            }
            if let onDockToSidebar, let thread {
                Button("Dock to Sidebar", systemImage: "sidebar.right") { onDockToSidebar(thread.id) }
                    .fixedSize()
                    .help("Dock to Sidebar")
                    .accessibilityIdentifier("orbit-ask-dock-sidebar")
            }
            if let onExpandToFullTab {
                Button("Open as Full Tab", systemImage: "arrow.up.left.and.arrow.down.right", action: onExpandToFullTab)
                    .fixedSize()
                    .help("Open as Full Tab")
                    .accessibilityIdentifier("orbit-ask-drawer-expand")
            }
            if let onCloseDrawer {
                Button("Close Ask", systemImage: "xmark", action: onCloseDrawer)
                    .fixedSize()
                    .help("Close Ask Sidebar (⌥⌘A)")
                    .accessibilityIdentifier("orbit-ask-drawer-close")
            }
        }
        .buttonStyle(.borderless)
        .labelStyle(.iconOnly)
        .foregroundStyle(.secondary)
        .padding(.horizontal, OrbitTokens.inset)
        .frame(height: OrbitTokens.topbarHeight)
    }

    private var threadSwitcherMenu: some View {
        Menu {
            Group {
                Button {
                    let created = ask.startThread(select: boundThreadID == nil)
                    selectThread(created.id)
                    isComposerFocused = true
                } label: {
                    Label("New Thread", systemImage: "plus")
                }

                let buckets = ask.triageBuckets(
                    workingShelfEnabled: AskSidebarRowLayoutStore.shared.layout.workingShelfEnabled)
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

                if let thread {
                    Divider()
                    if thread.canSettle || thread.isSettled {
                        Button {
                            toggleSettle(thread)
                        } label: {
                            Label(
                                thread.isSettled ? "Unsettle" : "Settle",
                                systemImage: thread.isSettled ? "arrow.uturn.backward.circle" : "checkmark.circle"
                            )
                        }
                    }
                    Button {
                        ask.togglePin(thread.id)
                    } label: {
                        Label(thread.isPinned ? "Unpin" : "Pin", systemImage: thread.isPinned ? "pin.slash" : "pin")
                    }
                    Button(role: .destructive) {
                        ask.deleteThread(thread.id)
                    } label: {
                        Label("Delete Thread", systemImage: "trash")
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
        if let boundThreadID {
            boundThreadID.wrappedValue = id
            if let id { ask.markRead(id) }
        } else {
            ask.selectThread(id)
        }
    }

    private func toggleSettle(_ thread: BrowserAskThread) {
        if thread.isSettled {
            ask.unsettleThread(thread.id)
        } else {
            settleWithUndo(thread.id)
        }
    }

    private func settleWithUndo(_ id: UUID) {
        let wasSelected = activeThreadID == id
        guard ask.settleThread(id) else { return }
        if wasSelected {
            let buckets = ask.triageBuckets(
                workingShelfEnabled: AskSidebarRowLayoutStore.shared.layout.workingShelfEnabled)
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
        guard let id = recentlySettledID else { return }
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
    private func transcriptArea(width: CGFloat) -> some View {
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
                                    isSteeredTurn: ask.isSteered(turn.id),
                                    isRemoteHost: thread.hostDeviceID != nil,
                                    isCompact: isDrawer,
                                    bodyFontSize: bodySize,
                                    resolvingApprovalIDs: ask.resolvingApprovalIDs,
                                    approvalErrorsByID: ask.approvalErrorsByID,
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
                    .frame(width: max(0, width - 2 * OrbitTokens.inset), alignment: .leading)
                    .padding(.horizontal, OrbitTokens.inset)
                    .padding(.vertical, isDrawer ? OrbitTokens.inset : 22)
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
