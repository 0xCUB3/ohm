import AppKit
import QuickLook
import SwiftUI

/// The window owns the chrome. The same page stays mounted when either pane changes.
struct OrbitMacShellView: View {
    // MARK: - Static Variables

    private static let minimumAskWidth: CGFloat = 270
    private static let minimumSidebarWidth: CGFloat = 210

    // MARK: - Variables

    let model: BrowserRootModel
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    let shortcuts: BrowserShortcutStore?

    @Environment(\.browserRootStylesWindow) private var stylesWindow
    @Environment(\.browserMacWindows) private var windows
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?

    @AppStorage(BrowserTabLayout.storageKey) private var layout = BrowserTabLayout.standard
    @Namespace private var shellSpace
    @State private var detailFrame = CGRect(x: 0, y: 0, width: 800, height: 600)
    @State private var showsAskDrawer = false
    /// What the drawer is on its way to while the page gets ready for it.
    @State private var askDrawerTarget: Bool?
    @AppStorage("ohm.ask.drawerWidth") private var askDrawerWidth = 380.0
    /// Independent thread selection for Ask Side (never collides with the full Ask tab).
    @State private var drawerSelectedThreadID: UUID?
    @State private var askDrawerAnchor = OrbitShellDrawerAnchor()
    /// Remembers the last drawer thread per web tab so reopening on the same tab brings it right back.
    @State private var lastDrawerThreadByTabID: [UUID: UUID] = [:]
    @State private var paletteController = OrbitCommandPaletteController()
    @State private var editingTabID: UUID?
    /// Counts the passages handed to Ask Side, each of which focuses its field.
    @State private var askFocusRequest = 0
    @State private var agentBeads = OrbitAgentBeadsController()
    @State private var askHeader = OrbitAskHeader()
    @State private var isReaderFocusMode = false
    @State private var deferredDownloadsTask: Task<Void, Never>?
    @State private var quickSwitcher = OrbitQuickTabSwitcherController()

    /// Single source of truth for sidebar visibility derived from `chrome.columnVisibility`.
    private var showsSidebar: Bool {
        model.chrome.columnVisibility != .detailOnly
    }

    private var canUseAsk: Bool {
        !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked && ohm != nil
    }

    private var canShowAskDrawer: Bool {
        canUseAsk && !model.isShowingAskSurface
    }

    private var isAskDrawerVisible: Bool {
        showsAskDrawer && canShowAskDrawer
    }

    /// Single derived source of truth for which thread is currently open in the Ask Drawer.
    private var activeDrawerThreadID: UUID? {
        isAskDrawerVisible ? drawerSelectedThreadID : nil
    }

    private var paneAnimation: Animation? {
        reduceMotion ? nil : .default
    }

    private var columns: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { isReaderFocusMode ? .detailOnly : model.chrome.columnVisibility },
            set: { if !isReaderFocusMode { model.chrome.columnVisibility = $0 } }
        )
    }

    private var inspector: Binding<Bool> {
        Binding(
            get: { isAskDrawerVisible && !isReaderFocusMode },
            set: { if !$0 && !isReaderFocusMode && showsAskDrawer { closeAskDrawer() } }
        )
    }

    private var eligibleDockWebTab: TabStateModel? {
        guard !model.browser.isPrivateBrowsing,
            !model.selectedSpaceIsLocked,
            let space = model.browser.shownSpace
        else { return nil }
        return space.tabs.models
            .filter { $0.nativeView != .ask && !$0.isStartPage && $0.placement.isPersons }
            .max(by: { $0.lastActivatedAt < $1.lastActivatedAt })
    }

    private var isContentFullscreen: Bool {
        model.pages.activePage?.isContentFullscreen == true
    }

    private var activePeekRequest: BrowserPeekRequest? {
        model.orbitActivePeekRequest(in: transientBrowsing)
    }

    private var shellWithCoreModifiers: some View {
        shellWithDrawerModifiers
            // Sync ⌘L / ⌘T / ⌘K / Ask menu commands (`chrome.commandPaletteMode`) -> `paletteController`.
            .onChange(of: model.chrome.paletteRevision) { _, _ in
                let mode = model.chrome.commandPaletteMode
                guard !model.selectedSpaceIsLocked else {
                    if mode != nil { model.chrome.dismissCommandPalette() }
                    if paletteController.isPresented { paletteController.dismiss(restoreFocus: false) }
                    return
                }
                if let mode {
                    let sameTab = editingTabID == model.browser.shownTab?.id
                    editingTabID = model.browser.shownTab?.id
                    switch mode {
                    case .history:
                        paletteController.open(mode: .search, canUseAsk: canUseAsk)
                    case .newTab:
                        paletteController.open(
                            mode: nil,
                            canUseAsk: canUseAsk,
                            opensInNewTab: true
                        )
                    case .commandBar:
                        paletteController.open(
                            mode: nil,
                            canUseAsk: canUseAsk,
                            opensInNewTab: false,
                            attachPage: model.pages.activePage != nil
                        )
                    case .search(let opensInNewTab):
                        paletteController.open(
                            mode: .search,
                            canUseAsk: canUseAsk,
                            opensInNewTab: opensInNewTab,
                            attachPage: model.pages.activePage != nil
                        )
                    case .editLocation(let text):
                        if sameTab, paletteController.isPresented, paletteController.mode == .search {
                            paletteController.reselectLocation()
                            return
                        }
                        paletteController.open(
                            mode: .search,
                            canUseAsk: canUseAsk,
                            opensInNewTab: false,
                            initialQuery: text
                        )
                    case .ask(let attachingPage):
                        paletteController.open(
                            mode: .ask,
                            canUseAsk: canUseAsk,
                            opensInNewTab: false,
                            attachPage: attachingPage
                        )
                    }
                } else if paletteController.isPresented {
                    paletteController.dismiss()
                }
            }
            .onChange(of: model.chrome.askModeSwitchRequest) { _, request in
                guard let request, paletteController.isPresented, !model.selectedSpaceIsLocked else { return }
                paletteController.attachesActivePage = request.attachPage
                paletteController.setMode(request.isAsk ? .ask : .search, canUseAsk: canUseAsk)
            }
            // Sync `paletteController` dismissal back to `chrome.dismissCommandPalette()`.
            .onChange(of: paletteController.isPresented) { _, isPresented in
                if isPresented {
                    quickSwitcher.cancel()
                    agentBeads.isCardPresented = false
                } else if model.chrome.isCommandPalettePresented {
                    model.chrome.dismissCommandPalette()
                }
            }
            .onChange(of: model.browser.shownTab?.id) { _, id in
                if paletteController.isPresented, editingTabID != id {
                    paletteController.dismiss(restoreFocus: false)
                }
            }
            .onChange(of: model.browser.shownSpace?.id) { _, _ in
                if showsAskDrawer { closeAskDrawer(restorePageFocus: false) }
                quickSwitcher.cancel()
                model.chrome.downloadPreviewURL = nil
            }
            .onChange(of: model.browser.shownSpace?.profileID) { _, _ in model.chrome.downloadPreviewURL = nil }
            // Shown from the shell, which stays when the button it came from goes.
            .quickLookPreview(Bindable(model.chrome).downloadPreviewURL)
            .onChange(of: model.selectedSpaceIsLocked, initial: true) { _, isLocked in
                quickSwitcher.cancel()
                if isLocked {
                    deferredDownloadsTask?.cancel()
                    deferredDownloadsTask = nil
                    model.chrome.isDownloadsPresented = false
                    model.chrome.downloadPreviewURL = nil
                    model.chrome.dismissCommandPalette()
                    if paletteController.isPresented { paletteController.dismiss(restoreFocus: false) }
                }
            }
            .onChange(of: isContentFullscreen) { _, fullscreen in
                if fullscreen {
                    deferredDownloadsTask?.cancel()
                    deferredDownloadsTask = nil
                    model.chrome.isDownloadsPresented = false
                }
            }
            .onChange(of: model.chrome.isDownloadsPresented) { _, isPresented in
                guard isPresented else { return }
                guard !model.selectedSpaceIsLocked, !isContentFullscreen else {
                    deferredDownloadsTask?.cancel()
                    deferredDownloadsTask = nil
                    model.chrome.isDownloadsPresented = false
                    return
                }
                if isReaderFocusMode {
                    deferredDownloadsTask?.cancel()
                    model.chrome.isDownloadsPresented = false
                    setReaderFocusMode(false)
                    let targetSpaceID = model.browser.shownSpace?.id
                    deferredDownloadsTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(180))
                        guard !Task.isCancelled,
                            !isReaderFocusMode,
                            !isContentFullscreen,
                            !model.selectedSpaceIsLocked,
                            model.browser.shownSpace?.id == targetSpaceID
                        else { return }
                        model.chrome.isDownloadsPresented = true
                        deferredDownloadsTask = nil
                    }
                }
            }
            .onChange(of: model.lockedSpaceIDs, initial: true) { _, lockedIDs in
                agentBeads.lockedSpaceIDs = lockedIDs
                agentBeads.spaceIDForTab = spaceIDForTab
                if let activeSpaceID = model.browser.shownSpace?.id, lockedIDs.contains(activeSpaceID) {
                    quickSwitcher.cancel()
                    model.chrome.dismissCommandPalette()
                    if paletteController.isPresented { paletteController.dismiss(restoreFocus: false) }
                    agentBeads.closeCard()
                    agentBeads.dismissUrgentPopover()
                }
                if let drawerID = drawerSelectedThreadID,
                    let ask = ohm?.intelligence?.ask,
                    ask.visibleThread(
                        id: drawerID,
                        isSpaceLocked: { lockedIDs.contains($0) },
                        spaceIDForTab: spaceIDForTab
                    ) == nil
                {
                    drawerSelectedThreadID = nil
                    if showsAskDrawer { closeAskDrawer(restorePageFocus: false) }
                }
            }
            .onChange(of: transientBrowsing.orphanedPeeks(in: model.browser), initial: true) {
                transientBrowsing.reconcilePeeks(in: model.browser)
            }
            .onChange(of: transientBrowsing.peekRequests, initial: true) {
                model.pages.retainPeekPages(for: transientBrowsing.peekRequests)
            }
    }

    var body: some View {
        shellWithCoreModifiers
            .onChange(of: layout) { _, newLayout in
                withAnimation(paneAnimation) {
                    model.chrome.columnVisibility = newLayout.initialColumns
                }
            }
            .onChange(of: layout.newTabPosition, initial: true) { _, position in
                let preferences = BrowserAppPreferenceStore.shared
                if preferences.newTabPosition != position { preferences.newTabPosition = position }
            }
            .onChange(of: controlActiveState, initial: true) { _, state in
                model.isWindowFocusedBinding.wrappedValue = (state == .key)
            }
            .orbitEscapeMonitor(
                isActive: hasEscapeDismissTarget,
                shouldHandle: canHandleOrderedEscape,
                perform: handleOrderedEscape
            )
            .onDisappear {
                deferredDownloadsTask?.cancel()
                deferredDownloadsTask = nil
                agentBeads.onSelectThread = nil
                agentBeads.onOpenInDrawer = nil
                agentBeads.onOpenInTab = nil
            }
    }

    private var activeFindPage: BrowserPage? {
        if let commandPage = model.pages.commandPage, commandPage.isFindPresented {
            return commandPage
        }
        if let activePage = model.pages.activePage, activePage.isFindPresented {
            return activePage
        }
        return nil
    }

    private var activePicker: BrowserElementPicker? {
        guard !model.selectedSpaceIsLocked, let page = model.pages.activePage,
            page.elementPicker.isActive
        else { return nil }
        return page.elementPicker
    }

    private var hasEscapeDismissTarget: Bool {
        paletteController.isPresented
            || activePicker != nil
            || activeFindPage != nil
            || activePeekRequest != nil
            || isAskDrawerVisible
            || isReaderFocusMode
    }

    /// Single ordered Escape stack when no text view owns focus:
    /// palette -> peek -> Ask drawer -> reader focus -> find.
    private func canHandleOrderedEscape() -> Bool {
        if isContentFullscreen || NSApp.keyWindow?.firstResponder is NSTextView {
            return false
        }
        if paletteController.isPresented || activePeekRequest != nil {
            return true
        }
        if activePicker != nil || canDismissAskDrawerOnEscape() {
            return true
        }
        return isReaderFocusMode || activeFindPage != nil
    }

    private func handleOrderedEscape() {
        if paletteController.isPresented {
            paletteController.dismiss()
        } else if activePeekRequest != nil {
            dismissActivePeek()
        } else if let activePicker {
            activePicker.escape()
        } else if canDismissAskDrawerOnEscape() {
            closeAskDrawer()
        } else if isReaderFocusMode {
            setReaderFocusMode(false)
        } else if let findPage = activeFindPage {
            findPage.dismissFind()
        }
    }

    private func dismissActivePeek() {
        guard let request = activePeekRequest else { return }
        if let peekPage = model.pages.peekPage {
            model.pages.returnFocus(fromPeek: peekPage)
        }
        _ = transientBrowsing.dismissPeek(request)
    }

    private var sidebarTitlebar: Bool {
        stylesWindow && layout.showsSidebar && showsSidebar && !isContentFullscreen && !isReaderFocusMode
    }

    private var toolbarAccent: BrowserTabIconAccent? {
        guard usesToolbar, layout.inline, !model.selectedSpaceIsLocked, !model.browser.isPrivateBrowsing,
            model.browser.shownTab?.surface.showsPage == true,
            let accent = model.pages.activePage?.toolbarAccent
        else { return nil }
        return accent
    }

    private var shellWithDrawerModifiers: some View {
        let accent = toolbarAccent
        let tint = accent.map { Color(red: $0.red, green: $0.green, blue: $0.blue) }
        return
            rootShellStack
            .environment(model)
            .frame(minWidth: stylesWindow ? minimumWidth : nil, maxWidth: .infinity, maxHeight: .infinity)
            // The hosted window's titlebar is transparent and takes no toolbar background of its own.
            .background {
                (tint ?? .clear).ignoresSafeArea()
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: accent)
                TitlebarAppearance(scheme: accent?.toolbarScheme)
                if stylesWindow {
                    BrowserToolbarBridge(
                        model: model, agentBeads: agentBeads, askHeader: askHeader, update: updateToolbar)
                }
            }
            .orbitOptionDoubleTap {
                if paletteController.isPresented {
                    paletteController.dismiss()
                } else {
                    openCommandPalette(mode: .ask)
                }
            }
            .onChange(of: model.chrome.askDrawerToggleRequest) { _, _ in
                guard !paletteController.isPresented else { return }
                if isReaderFocusMode {
                    // Leaving focus brings back a drawer it tucked away; only a closed one opens.
                    let wasOpen = isAskDrawerVisible
                    setReaderFocusMode(false)
                    if wasOpen { return }
                }
                toggleAskDrawer()
            }
            .onReceive(NotificationCenter.default.publisher(for: .orbitToggleReaderFocus)) { note in
                // A window ID names one window; without one only the focused window answers.
                if let windowID = note.object as? UUID {
                    guard windowID == model.windowID else { return }
                } else {
                    guard model.isWindowFocused else { return }
                }
                setReaderFocusMode(!isReaderFocusMode)
            }
            .animation(reduceMotion ? nil : OrbitTokens.floatAppearSpring, value: quickSwitcher.isVisible)
            .onChange(of: isAskDrawerVisible, initial: true) { _, visible in
                if model.chrome.isAskDrawerPresented != visible {
                    model.chrome.isAskDrawerPresented = visible
                }
            }
            .onAppear {
                agentBeads.onSelectThread = { threadID in
                    handleStatusThreadClick(threadID: threadID)
                }
                agentBeads.onOpenInDrawer = { threadID in
                    openAskInDrawer(threadID: threadID)
                }
                agentBeads.onOpenInTab = { threadID in
                    openAskInTab(threadID: threadID)
                }
            }
            // Remember the last drawer thread per web tab cleanly.
            .onChange(of: activeDrawerThreadID) { _, newID in
                if let newID, let tabID = model.browser.shownTab?.id, model.browser.shownTab?.nativeView != .ask {
                    lastDrawerThreadByTabID[tabID] = newID
                }
            }
            // An agent's tab comes with the chat that works in it, so the person sees both at once.
            .onChange(of: model.browser.shownTab?.id) { _, _ in
                guard let owner = model.browser.shownTab?.agentID, activeDrawerThreadID != owner else { return }
                openAskInDrawer(threadID: owner)
            }
            // The full Ask tab owns its conversation while it is selected.
            .onChange(of: model.isShowingAskSurface) { _, showingAsk in
                if showingAsk && showsAskDrawer {
                    closeAskDrawer(restorePageFocus: false)
                }
            }
            .onChange(of: model.chrome.columnVisibility) { _, _ in
                if isReaderFocusMode { setReaderFocusMode(false) }
            }
    }

    // MARK: - Root Shell Stack

    private var rootShellStack: some View {
        ZStack {
            if isContentFullscreen, let fullscreenPage = model.pages.activePage {
                BrowserPlatformWebView(
                    page: fullscreenPage,
                    isPageActive: true,
                    focusRestorationGate: .suppressed
                )
                .environment(\.browserPagePresentationWindowID, model.pages.windowID)
                .modifier(BrowserPagePermissionPrompts(page: fullscreenPage))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
                .ignoresSafeArea()
            } else {
                standardShell
            }

            // Quiet transient toast notice tucked in top-trailing of the web canvas.
            if let notice = model.chrome.notices.shown, !isContentFullscreen {
                OrbitNoticeToastView(notice: notice) { model.chrome.notices.dismiss(notice) }
                    .padding(10)
                    .allowsHitTesting(notice.action != nil)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .transition(reduceMotion ? .opacity : .orbitFluidPop(anchor: .topTrailing))
                    .zIndex(50)
            }

            // Held ⌃Tab recent-tab switcher (commits when Control is released).
            if quickSwitcher.isVisible, !isContentFullscreen {
                OrbitQuickTabSwitcherOverlay(model: model, controller: quickSwitcher)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(reduceMotion ? .opacity : .orbitFluidPop(anchor: .center))
                    .zIndex(110)
            }

            palette(fieldOnly: false)
                .ignoresSafeArea(.container, edges: layout.showsSidebar ? .top : [])
                .zIndex(100)
        }
        .coordinateSpace(name: shellSpace)
    }

    // MARK: - Actions - Window layout

    private var usesToolbar: Bool {
        stylesWindow && !isContentFullscreen && !isReaderFocusMode && !layout.showsSidebar
    }

    /// How narrow the page may get beside Ask.
    private var minimumPageWidth: CGFloat {
        usesToolbar ? BrowserToolbarState.minimumPageWidth(besideSidebar: showsSidebar) : 0
    }

    /// How narrow the window may get: with Ask open, no narrower than leaves the address readable above the page.
    private var minimumWidth: CGFloat {
        let minimum = BrowserMacWindowKind.browserMinimumContentSize.width
        guard usesToolbar, isAskDrawerVisible else { return minimum }
        let sidebar = showsSidebar ? max(Self.minimumSidebarWidth, detailFrame.minX) : 0
        return max(minimum, sidebar + minimumPageWidth + 1 + Self.minimumAskWidth)
    }

    private func updateToolbar(_ state: BrowserToolbarState, _ actions: BrowserToolbarState.Actions) {
        actions.toggleSidebar = toggleSidebarLayout
        actions.setLayout = { layout = $0 }
        actions.ask = toggleAskDrawer
        actions.askTab = openAskTab
        actions.editor = { palette(fieldOnly: true) }
        state.ohm = ohm
        state.windows = windows
        // AppKit centers the native traffic lights in its unified titlebar. In the vertical layout the page
        // draws through it, and the only visible navigation controls live in the sidebar.
        state.set(\.style, usesToolbar ? .items : (sidebarTitlebar ? .titleBar : .none))
        state.set(\.layout, layout)
        state.set(\.showsSidebar, showsSidebar)
        state.set(\.isEditing, paletteController.isPresented)
        state.set(\.hasAsk, !model.browser.isPrivateBrowsing && ohm != nil)
        state.set(\.canShowAsk, canShowAskDrawer)
        state.set(\.activeDrawerThreadID, activeDrawerThreadID)
        state.set(\.pageWidth, detailFrame.width)
    }

    private func palette(fieldOnly: Bool) -> OrbitCommandPaletteOverlay {
        OrbitCommandPaletteOverlay(
            model: model,
            controller: paletteController,
            onOpenInTab: { threadID in openAskInTab(threadID: threadID) },
            onOpenInDrawer: { threadID in openAskInDrawer(threadID: threadID) },
            onRunInBackground: {
                model.chrome.showNotice(
                    BrowserNotice(
                        message: String(localized: "Running in background"),
                        systemImage: "sparkles"
                    )
                )
            },
            onToggleSidebar: { toggleSidebarLayout() },
            onOpenSettings: { destination in openSettingsDestination(destination) }, fieldOnly: fieldOnly,
            usesToolbar: usesToolbar,
            verticalPage: layout.showsSidebar && !isContentFullscreen ? detailFrame : nil
        )
    }

    private var standardShell: some View {
        ZStack(alignment: .topLeading) {
            NavigationSplitView(columnVisibility: columns) {
                VStack(spacing: 0) {
                    if layout.showsSidebar { sidebarNavigation }
                    OrbitSidebarView(model: model, editingLocation: paletteController.isPresented)
                    if layout.showsSidebar { sidebarActions }
                }
                .ignoresSafeArea(.container, edges: layout.showsSidebar ? .top : [])
                .frame(minWidth: layout.showsSidebar ? 256 : Self.minimumSidebarWidth)
                .navigationSplitViewColumnWidth(
                    min: layout.showsSidebar ? 256 : Self.minimumSidebarWidth, ideal: 256, max: 420)
            } detail: {
                browserDetail
            }
            .navigationSplitViewStyle(.balanced)
            .ignoresSafeArea(.container, edges: layout.showsSidebar ? .top : [])

            if layout.showsSidebar && !showsSidebar && !isReaderFocusMode {
                CollapsedSidebarControls(show: toggleSidebarLayout)
                    .ignoresSafeArea(.container, edges: .top)
            }

            // Reader Focus Mode's hover-revealed exit pill, tucked into the empty top band.
            if isReaderFocusMode {
                OrbitReaderFocusExitPill { setReaderFocusMode(false) }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .allowsHitTesting(!paletteController.isPresented)
                    .transition(.opacity)
            }

            // Held ⌃Tab recent-tab switcher (IME, sheets and modals keep their keys).
            OrbitShellKeyMonitor(
                isPalettePresented: paletteController.isPresented,
                allowsTabSwitcher: !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked,
                switcher: quickSwitcher,
                recentItems: { model.browser.recentTabItems() },
                onCommitRecent: { item in
                    guard model.browser.showRecentTab(item) else { return }
                    model.pages.select()
                }
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func navigationButton(_ title: LocalizedStringKey, symbol: String, action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
                .contentShape(OrbitSidebarMetrics.rowShape)
        }
        .buttonStyle(SidebarActionStyle())
        .help(Text(title))
    }

    private var sidebarNavigation: some View {
        HStack(spacing: 2) {
            Color.clear.frame(width: OrbitTokens.trafficLightsSpacerWidth + 14)
            navigationButton("Hide Sidebar", symbol: "sidebar.left", action: toggleSidebarLayout)
                .contextMenu { BrowserLayoutPicker(layout: $layout) }
            Spacer(minLength: 0)
            ForEach([BrowserHistoryDirection.back, .forward], id: \.symbol) { direction in
                BrowserHistoryButton(
                    model: model, direction: direction, symbolSize: 14, frameSize: CGSize(width: 30, height: 30))
            }
            BrowserReloadButton(model: model, symbolSize: 14, frameSize: CGSize(width: 30, height: 30))
        }
        .padding(.trailing, 8)
        .frame(height: 52)
    }

    private var sidebarActions: some View {
        VStack(alignment: .leading, spacing: 0) {
            WebKitExtensionActions(model: model).buttonStyle(.borderless).padding(.horizontal, 12)
            sidebarFooter
        }
    }

    private var sidebarFooter: some View {
        HStack(spacing: 6) {
            OrbitDownloadsButton(model: model, arrowEdge: .top).buttonStyle(.borderless)
            SidebarSpaceIndicators(model: model).frame(maxWidth: .infinity)
            if canShowAskDrawer {
                OrbitAgentBeadsButton(
                    ohm: ohm, controller: agentBeads, activeDrawerThreadID: activeDrawerThreadID,
                    currentSpaceID: model.browser.shownSpace?.id, isOnAskTab: false)
                navigationButton("Open Ask in Tab", symbol: "sparkles", action: openAskTab)
                navigationButton("Ask", symbol: "sidebar.right", action: toggleAskDrawer)
                    .help("Toggle Ask Sidebar (⌥⌘A)")
            }
        }
        .padding(8)
    }

    private var browserDetail: some View {
        let shellSpace = shellSpace
        let tabs = OrbitTopbarView(model: model, compact: false)
        let searching = layout.showsSidebar && paletteController.isPresented && !model.selectedSpaceIsLocked
        return VStack(spacing: 0) {
            if !isReaderFocusMode && tabs.needsStrip
                && layout.hasSeparateStrip(supportsInlineEditing: tabs.supportsInlineEditing)
            {
                tabs
                Divider()
            }
            HStack(spacing: 0) {
                OrbitWebContentSurface(
                    model: model,
                    transientBrowsing: transientBrowsing,
                    isOverlayActive: paletteController.isPresented || activePeekRequest != nil,
                    isCommandPalettePresented: paletteController.isPresented,
                    onAskAboutSelection: canShowAskDrawer ? { askAboutSelection($0) } : nil,
                    onOpenCommandPalette: { model.chrome.openLocation() },
                    onOpenSettings: { destination in openSettingsDestination(destination) },
                    onDockAskToSidebar: eligibleDockWebTab != nil
                        ? { threadID in dockAskTabToSidebar(threadID: threadID) }
                        : nil
                )
                .environment(\.browserPagePresentationWindowID, model.pages.windowID)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                BrowserExtensionSidePanelColumn(host: model.extensionSidePanel)
            }
            .modifier(SidebarPageCard(enabled: layout.showsSidebar && showsSidebar && !isReaderFocusMode))
            .frame(maxWidth: isReaderFocusMode ? 1120 : .infinity)
            .overlay(alignment: .bottom) {
                if let picker = activePicker {
                    BrowserElementPickerBar(picker: picker).id(ObjectIdentifier(picker))
                }
            }
        }
        .blur(radius: searching && !reduceTransparency ? 12 : 0)
        .overlay {
            if searching && reduceTransparency { Color.black.opacity(0.22) }
        }
        .ignoresSafeArea(.container, edges: layout.showsSidebar ? .top : [])
        .allowsHitTesting(!paletteController.isPresented || usesToolbar)
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named(shellSpace))
        } action: {
            detailFrame = $0
        }
        .inspector(isPresented: inspector) {
            if canShowAskDrawer {
                OrbitAskTabView(
                    boundThreadID: $drawerSelectedThreadID,
                    isDrawerPresented: isAskDrawerVisible,
                    focusRequest: askFocusRequest,
                    header: askHeader,
                    usesWindowToolbar: usesToolbar,
                    onOpenSettings: openSettingsDestination,
                    onCloseDrawer: { closeAskDrawer() }
                )
                .ignoresSafeArea(.container, edges: layout.showsSidebar ? .top : [])
                .inspectorColumnWidth(min: Self.minimumAskWidth, ideal: askDrawerWidth, max: 640)
                .accessibilityIdentifier("orbit-ask-drawer")
                .background {
                    OrbitShellDrawerAnchorView { askDrawerAnchor.view = $0 }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    // MARK: - Actions - Page selection

    /// Opens Ask beside the page with the passage attached and its field
    /// focused. Nothing is sent until the person asks.
    private func askAboutSelection(_ passage: BrowserAskPageContext) {
        guard canShowAskDrawer, let ask = ohm?.activate().ask else { return }
        if !isAskDrawerVisible { toggleAskDrawer() }
        ask.setAttachedPage(passage, for: drawerSelectedThreadID)
        askFocusRequest &+= 1
    }

    private func setReaderFocusMode(_ isOn: Bool) {
        guard isOn != isReaderFocusMode else { return }
        if isOn {
            deferredDownloadsTask?.cancel()
            deferredDownloadsTask = nil
            paletteController.dismiss()
            model.chrome.dismissCommandPalette()
            model.chrome.isDownloadsPresented = false
            agentBeads.closeCard()
            agentBeads.dismissUrgentPopover()
        }
        withAnimation(paneAnimation) {
            isReaderFocusMode = isOn
        }
    }

    private func toggleSidebarLayout() {
        if isReaderFocusMode { setReaderFocusMode(false) }
        withAnimation(paneAnimation) {
            model.chrome.columnVisibility = showsSidebar ? .detailOnly : .all
        }
    }

    private func openCommandPalette(mode: OrbitCommandBarMode?, opensInNewTab: Bool = false) {
        guard !model.selectedSpaceIsLocked else { return }
        let resolved = mode ?? BrowserDeviceAppearanceStore.shared.defaultCommandBarMode
        if resolved == .ask && canUseAsk {
            model.chrome.openAsk(attachingPage: model.pages.activePage != nil)
        } else if mode == .search {
            model.chrome.openSearch(opensInNewTab: opensInNewTab)
        } else if opensInNewTab {
            model.chrome.presentCommandPalette()
        } else {
            model.chrome.toggleCommandBar()
        }
    }

    private func spaceIDForTab(_ tabID: UUID) -> UUID? {
        model.browser.core.state.spaceID(forTab: tabID)
    }

    /// Opens or closes the drawer beside a page that is laid out once for it.
    private func moveAskDrawer(toShown shown: Bool) {
        guard askDrawerTarget ?? showsAskDrawer != shown else { return }
        guard !reduceMotion, let page = model.pages.activePage, model.browser.shownCards.count == 1,
            model.browser.shownTab?.nativeView == nil
        else {
            showsAskDrawer = shown
            return
        }
        let width = detailFrame.width
        let change: CGFloat
        if shown {
            change = max(minimumPageWidth, width - askDrawerWidth - 1) - width
        } else {
            let ask = askDrawerAnchor.view.map { Double($0.bounds.width) } ?? askDrawerWidth
            // A window with no room for Ask's own width says nothing about the width the person wants.
            if ask >= Self.minimumAskWidth, width > minimumPageWidth + 1 { askDrawerWidth = ask }
            change = ask + 1
        }
        askDrawerTarget = shown
        Task {
            await page.settle(widthChange: change) {
                showsAskDrawer = shown
                askDrawerTarget = nil
            }
        }
    }

    private func toggleAskDrawer() {
        guard canShowAskDrawer else { return }
        if askDrawerTarget ?? isAskDrawerVisible {
            closeAskDrawer()
        } else {
            let ask = ohm?.activate().ask
            let lockedIDs = model.lockedSpaceIDs
            let isSpaceLocked: (UUID) -> Bool = { lockedIDs.contains($0) }
            // Reopen the conversation previously associated with this web tab,
            // or open a clean draft (`nil`) without inserting a phantom "New Chat" into the sidebar.
            if let tabID = model.browser.shownTab?.id {
                if let remembered = lastDrawerThreadByTabID[tabID],
                    ask?.visibleThread(
                        id: remembered, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab
                    ) != nil
                {
                    drawerSelectedThreadID = remembered
                } else if let bound = ask?.thread(
                    boundToTab: tabID, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab),
                    !bound.turns.isEmpty
                {
                    drawerSelectedThreadID = bound.id
                } else {
                    drawerSelectedThreadID = nil
                }
            } else {
                drawerSelectedThreadID = nil
            }
            moveAskDrawer(toShown: true)
            agentBeads.closeCard()
        }
    }

    private func handleStatusThreadClick(threadID: UUID) {
        let lockedIDs = model.lockedSpaceIDs
        let isSpaceLocked: (UUID) -> Bool = { lockedIDs.contains($0) }
        guard !model.browser.isPrivateBrowsing,
            !model.selectedSpaceIsLocked,
            ohm?.intelligence?.ask.visibleThread(
                id: threadID, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab
            ) != nil
        else { return }
        if model.isShowingAskSurface {
            ohm?.activate().ask.selectThread(
                threadID, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
            agentBeads.closeCard()
            agentBeads.dismissUrgentPopover()
            return
        }
        if activeDrawerThreadID == threadID {
            closeAskDrawer()
            return
        }
        openAskInDrawer(threadID: threadID)
    }

    private func openAskInDrawer(threadID: UUID) {
        let lockedIDs = model.lockedSpaceIDs
        let isSpaceLocked: (UUID) -> Bool = { lockedIDs.contains($0) }
        guard canShowAskDrawer,
            ohm?.intelligence?.ask.visibleThread(
                id: threadID, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab
            ) != nil
        else { return }
        if isReaderFocusMode { setReaderFocusMode(false) }
        _ = ohm?.activate()
        model.chrome.dismissCommandPalette()
        drawerSelectedThreadID = threadID
        moveAskDrawer(toShown: true)
        agentBeads.closeCard()
        agentBeads.dismissUrgentPopover()
    }

    private func isResponderInsideAskDrawer(_ responder: NSResponder?, in window: NSWindow?) -> Bool {
        guard let view = responder as? NSView,
            let anchor = askDrawerAnchor.view,
            !anchor.bounds.isEmpty,
            let anchorWindow = anchor.window,
            anchorWindow === window,
            view.window === window
        else { return false }
        return anchor.convert(anchor.bounds, to: nil)
            .intersects(view.convert(view.bounds, to: nil))
    }

    /// Evaluates Escape ownership live at key-down time when a non-text responder inside Ask Side has focus.
    private func canDismissAskDrawerOnEscape() -> Bool {
        guard isAskDrawerVisible,
            let anchor = askDrawerAnchor.view,
            let window = anchor.window,
            window.isKeyWindow
        else { return false }
        return isResponderInsideAskDrawer(NSApp.keyWindow?.firstResponder, in: window)
    }

    private func closeAskDrawer(restorePageFocus: Bool = true) {
        let shouldRestorePageFocus: Bool
        if restorePageFocus, let page = model.pages.activePage, let window = page.nativeView.window,
            window.isKeyWindow, window.attachedSheet == nil, NSApp.modalWindow == nil
        {
            let responder = window.firstResponder
            let hasNoViewFocus = !(responder is NSView)
            shouldRestorePageFocus = hasNoViewFocus || isResponderInsideAskDrawer(responder, in: window)
        } else {
            shouldRestorePageFocus = false
        }
        if let id = drawerSelectedThreadID,
            let tabID = model.browser.shownTab?.id, model.browser.shownTab?.nativeView != .ask
        {
            lastDrawerThreadByTabID[tabID] = id
        }
        if restorePageFocus {
            moveAskDrawer(toShown: false)
        } else {
            // Another surface takes the page's place at once.
            showsAskDrawer = false
        }
        if shouldRestorePageFocus, let page = model.pages.activePage {
            page.focusRestoration.requestPageFocus()
        }
    }

    private func openAskTab() {
        guard canUseAsk else { return }
        model.chrome.dismissCommandPalette()
        if isAskDrawerVisible {
            promoteDrawerToFullTab()
        } else {
            model.browser.openAsk()
            model.pages.select()
        }
    }

    private func promoteDrawerToFullTab() {
        let targetID = drawerSelectedThreadID
        closeAskDrawer(restorePageFocus: false)
        if let targetID {
            openAskInTab(threadID: targetID)
        } else {
            guard canUseAsk else { return }
            let locked = model.lockedSpaceIDs
            ohm?.activate().ask.selectThread(nil, isSpaceLocked: { locked.contains($0) }, spaceIDForTab: spaceIDForTab)
            model.browser.openAsk()
            model.pages.select()
        }
    }

    private func dockAskTabToSidebar(threadID: UUID) {
        guard let webTab = eligibleDockWebTab else { return }
        model.browser.selectTab(webTab.id)
        model.pages.select()
        openAskInDrawer(threadID: threadID)
    }

    private func openAskInTab(threadID: UUID) {
        let lockedIDs = model.lockedSpaceIDs
        let isSpaceLocked: (UUID) -> Bool = { lockedIDs.contains($0) }
        guard canUseAsk,
            ohm?.intelligence?.ask.visibleThread(
                id: threadID, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab
            ) != nil
        else { return }
        if showsAskDrawer { closeAskDrawer(restorePageFocus: false) }
        ohm?.activate().ask.selectThread(
            threadID, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
        if !model.isShowingAskSurface {
            model.browser.openAsk()
            model.pages.select()
        }
        model.chrome.dismissCommandPalette()
    }

    private func openSettingsDestination(_ destination: BrowserSettingsDestination?) {
        model.chrome.dismissCommandPalette()
        guard let space = model.browser.shownSpace else { return }
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        windows?.openSettings(destination ?? .general, for: assignment, in: model.windowID)
    }
}

// MARK: - Ask Side Anchor

@MainActor
private final class OrbitShellDrawerAnchor {
    weak var view: NSView?
}

private struct OrbitShellDrawerAnchorView: NSViewRepresentable {
    let onAttach: @MainActor (NSView) -> Void

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        onAttach(view)
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        onAttach(nsView)
    }

    @MainActor
    final class AnchorView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// The page keeps its top-left links when the sidebar is hidden. Approach either
/// window edge to reveal the real window buttons and the sidebar toggle.
/// Draws the titlebar's controls for the color behind them, or for the window's own without one.
private struct TitlebarAppearance: NSViewRepresentable {
    let scheme: ColorScheme?

    final class Reader: NSView {
        var scheme: ColorScheme? { didSet { if scheme != oldValue { apply() } } }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        private func apply() {
            guard let titlebar = window?.standardWindowButton(.closeButton)?.superview?.superview else { return }
            titlebar.appearance = scheme.map { NSAppearance(named: $0 == .dark ? .darkAqua : .aqua) } ?? nil
        }
    }

    func makeNSView(context: Context) -> Reader { Reader() }
    func updateNSView(_ view: Reader, context: Context) { view.scheme = scheme }
}

/// Beside a vertical sidebar the page is a card on the sidebar's own ground.
private struct SidebarPageCard: ViewModifier {
    let enabled: Bool
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: enabled ? 10 : 0, style: .continuous)
        content
            .clipShape(shape)
            .shadow(color: enabled ? OrbitTokens.webCardShadow(for: colorScheme) : .clear, radius: 4, y: 1)
            .padding(enabled ? [.vertical, .trailing] : [], 8)
            .background {
                if enabled { OrbitVisualEffectRepresentable(material: .sidebar, blendingMode: .behindWindow) }
            }
    }
}

private struct CollapsedSidebarControls: View {
    let show: () -> Void
    @State private var revealed = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    var body: some View {
        let visible = revealed || voiceOver
        Button("Show Sidebar", systemImage: "sidebar.left", action: show)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .padding(.leading, 76)
            .frame(width: 114, height: 34)
            .background(.regularMaterial, in: UnevenRoundedRectangle(bottomTrailingRadius: 10))
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .background {
                CornerTrackingArea(visible: visible, revealed: $revealed)
            }
    }

    private struct CornerTrackingArea: NSViewRepresentable {
        let visible: Bool
        @Binding var revealed: Bool

        func makeNSView(context: Context) -> TrackingView {
            TrackingView()
        }

        func updateNSView(_ view: TrackingView, context: Context) {
            view.revealed = $revealed
            view.hidesButtons = !visible
        }

        static func dismantleNSView(_ view: TrackingView, coordinator: ()) {
            view.hidesButtons = false
        }

        final class TrackingView: NSView {
            var revealed: Binding<Bool>?
            var hidesButtons = false { didSet { updateButtons() } }
            override var isFlipped: Bool { true }
            override func hitTest(_ point: NSPoint) -> NSView? { nil }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                updateButtons()
            }

            override func viewWillMove(toWindow newWindow: NSWindow?) {
                if window !== newWindow { restoreButtons() }
                super.viewWillMove(toWindow: newWindow)
            }

            override func updateTrackingAreas() {
                super.updateTrackingAreas()
                for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
                addTrackingArea(
                    NSTrackingArea(
                        rect: .zero,
                        options: [
                            .activeInKeyWindow, .mouseEnteredAndExited,
                            .mouseMoved, .inVisibleRect,
                        ], owner: self))
            }

            override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
            override func mouseMoved(with event: NSEvent) {
                let point = convert(event.locationInWindow, from: nil)
                if point.x < 6 || point.y < 6 { revealed?.wrappedValue = true }
            }
            override func mouseExited(with event: NSEvent) { revealed?.wrappedValue = false }

            private var hiddenButtons: [NSButton] = []

            private func updateButtons() {
                guard hidesButtons, let window, !window.styleMask.contains(.fullScreen) else {
                    restoreButtons()
                    return
                }
                for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                    if let button = window.standardWindowButton(type), !button.isHidden {
                        hiddenButtons.append(button)
                        button.isHidden = true
                    }
                }
            }

            private func restoreButtons() {
                for button in hiddenButtons { button.isHidden = false }
                hiddenButtons.removeAll()
            }
        }
    }
}
