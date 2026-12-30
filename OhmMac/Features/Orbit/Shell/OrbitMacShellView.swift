import AppKit
import OhmAgentRuntime
import SwiftUI

/// The window owns the chrome. The same page stays mounted when either pane changes.
struct OrbitMacShellView: View {
    // MARK: - Static Variables

    private static let minimumAskWidth: CGFloat = 270
    private static let maximumAskWidth: CGFloat = 640
    private static let maximumSidebarWidth: CGFloat = 420
    private static let downloadQuickLookTag = "download"
    /// The least the sidebar takes, and what it takes at first.
    private static let sidebarWidth: CGFloat = 256
    private static let sidebarWidthStorageKey = "ohm.sidebar.width"
    /// What the line between the page and Ask takes from the page.
    private static var dividerWidth: CGFloat { if #available(macOS 26, *) { 0 } else { 1 } }

    // MARK: - Variables

    let model: BrowserRootModel
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    let shortcuts: BrowserShortcutStore?

    @Environment(\.browserRootStylesWindow) private var stylesWindow
    @Environment(\.browserMacWindows) private var windows
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(BrowserSoftwareUpdateService.self) private var softwareUpdates: BrowserSoftwareUpdateService?

    @AppStorage(BrowserTabLayout.storageKey) private var layout = BrowserTabLayout.standard
    @State private var isWindowFullScreen = false
    @State private var windowButtonsRevealed = false
    @Namespace private var shellSpace
    @State private var detail = OrbitShellDetail()
    @State private var windowWidth: CGFloat = .infinity
    @State private var showsAskDrawer = false
    /// Reopening the sidebar before AppKit has hidden the inspector grows a narrow window by a sidebar.
    @State private var waitsForDrawerToHide = false
    /// Whether Ask's sidebar has been open. A window makes it then, and keeps it for the next time.
    @State private var hasAskDrawer = false
    @AppStorage("ohm.ask.drawerWidth") private var askDrawerWidth = 380.0
    @AppStorage(OrbitAskTabView.hidesChatListKey) private var hidesChatList = false
    @AppStorage(Self.sidebarWidthStorageKey) private var storedSidebarWidth = 0.0
    /// The Space and tab the drawer last took up with, so the person can close it beside an agent's tab.
    @State private var drawerPlace: [UUID?] = []
    /// Final content width and anchor held while a pane slides so native cards lay out once.
    @State private var settling: OrbitShellSettling?
    @State private var settleTask: Task<Void, Never>?
    @State private var askDrawerAnchor = OrbitShellDrawerAnchor()
    @State private var sidebarAnchor = OrbitShellDrawerAnchor()
    @State private var toolbarSplitAnchor = BrowserToolbarSplitAnchor.Handle()
    /// Whether the sidebar opens again once it has closed. AppKit turns one around that is opening, but has one that is
    /// closing jump open.
    @State private var reopensSidebar = false
    /// The hidden sidebar over the page, while the pointer is there for it.
    @State private var sidebarPeek = EdgePeek.away
    /// Ask over the page while its sidebar is closed, for as long as the pointer or the keyboard is in it.
    @State private var askPeek = EdgePeek.away
    @State private var askPeekChats = OrbitAskChatState()
    @State private var paletteController = OrbitCommandPaletteController()
    /// Counts the times the person opened Ask's sidebar, each of which focuses its field. One that comes with an
    /// agent's tab leaves the keyboard where it is.
    @State private var askFocusRequest = 0
    @State private var agentBeads = OrbitAgentBeadsController()
    @State private var askDrawerChats = OrbitAskChatState()
    /// What the full Agents tab shares with the vertical sidebar, which lists its chats.
    @State private var agentsChats = OrbitAskChatState()
    @State private var isReaderFocusMode = false
    @State private var deferredDownloadsTask: Task<Void, Never>?
    @State private var quickSwitcher = OrbitQuickTabSwitcherController()
    @State private var deviceDock = OrbitDeviceDockState()
    @State private var quickLookPreview = OrbitQuickLookPreview()

    /// Whether the window's sidebar is open, which only vertical tabs have. Whatever `chrome.columnVisibility` says, a
    /// window with its tabs at the top never shows it.
    private var showsSidebar: Bool {
        layout.showsSidebar && model.chrome.columnVisibility != .detailOnly && !drawerNeedsSidebarSpace
    }

    /// On a narrow split-screen window, opening Ask temporarily borrows the sidebar's space.
    private var drawerNeedsSidebarSpace: Bool {
        layout.showsSidebar && (isAskDrawerVisible || waitsForDrawerToHide)
            && windowWidth < Self.sidebarWidth + OrbitPageNavigation.minimumWidth(showsSidebar: true)
                + Self.minimumAskWidth + 2 * Self.dividerWidth
    }

    /// The room around the page's card, beside a vertical sidebar, Ask's or both. With neither, the page has the
    /// whole window.
    private var pageCardInsets: EdgeInsets? {
        isReaderFocusMode ? nil : pageCardInsets(besideSidebar: showsSidebar, besideAsk: isAskDrawerVisible)
    }

    /// Whether the pointer can bring a hidden vertical sidebar over the page.
    private var canPeekSidebar: Bool {
        layout.showsSidebar && !showsSidebar && !isReaderFocusMode && !isContentFullscreen
    }

    /// Whether the pointer can bring Ask over the page.
    private var canPeekAsk: Bool {
        canShowAskDrawer && !isAskDrawerVisible && !isReaderFocusMode && !isContentFullscreen
    }

    private var aiEnabled: Bool {
        OhmAIFeatures.shared.isEnabled
    }

    private var canUseAsk: Bool {
        aiEnabled && !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked && ohm != nil
    }

    private var canShowAskDrawer: Bool {
        canUseAsk && !model.isShowingAskSurface
    }

    private var isAskDrawerVisible: Bool {
        (showsAskDrawer || arrivingThreadID != nil) && canShowAskDrawer
    }

    private var pendingChat: [UUID]? {
        guard aiEnabled, let ask = ohm?.intelligence?.ask, ask.notificationWindowID == model.windowID,
            let target = ask.notificationDestination, let chat = ask.chat(for: target),
            let space = ask.spaceID(of: chat)
        else { return nil }
        return [target.sessionID, chat.id, space] + ask.lockedSpaces(of: chat)
    }

    /// The chat that works in the agent's tab the person just chose. It shows in the same update as the tab, so the
    /// page is laid out once, beside it. A Space the person comes back to is as they left it, open or closed.
    private var arrivingThreadID: UUID? {
        let place = shownPlace
        guard canShowAskDrawer, drawerPlace.first == place[0], drawerPlace != place,
            let owner = model.browser.shownTab?.agentID, let ask = ohm?.intelligence?.ask,
            let chat = ask.shellVisibleSummary(owner), ask.shellSpaceID(of: chat) == place[0]
        else { return nil }
        return owner
    }

    /// Saved widths are preferences. Keep the page usable when restoring either pane.
    private var sidebarLimit: CGFloat {
        guard sidebarTitlebar else { return Self.maximumSidebarWidth }
        let drawer = isAskDrawerVisible ? Self.minimumAskWidth + Self.dividerWidth : 0
        let room = windowWidth - OrbitPageNavigation.minimumWidth(showsSidebar: true) - drawer - Self.dividerWidth
        return min(Self.maximumSidebarWidth, max(Self.sidebarWidth, room))
    }

    private var drawerLimit: CGFloat {
        guard sidebarTitlebar else { return Self.maximumAskWidth }
        let sidebar = showsSidebar ? clampedSidebarWidth + Self.dividerWidth : 0
        let room = windowWidth - minimumPageWidth - sidebar - Self.dividerWidth
        return min(Self.maximumAskWidth, max(Self.minimumAskWidth, room))
    }

    private var clampedAskDrawerWidth: CGFloat {
        min(drawerLimit, max(Self.minimumAskWidth, CGFloat(askDrawerWidth)))
    }

    private var clampedSidebarWidth: CGFloat {
        let fallback = model.windowState?.state.sidebarWidth.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let raw = storedSidebarWidth > 0 ? storedSidebarWidth : (fallback ?? Double(Self.sidebarWidth))
        return min(sidebarLimit, max(Self.sidebarWidth, CGFloat(raw)))
    }

    /// The final width and edge alignment held while a pane opens or closes so content lays out once.
    private var activeSettling: OrbitShellSettling? {
        if arrivingThreadID != nil, !showsAskDrawer {
            let base = detail.paneWidth > 0 ? detail.paneWidth : detail.frame.width
            let change = cardChange(toSidebar: showsSidebar, ask: true)
            let inset = change.leading + change.trailing
            let width = max(minimumPageWidth, base - clampedAskDrawerWidth - Self.dividerWidth - inset)
            return OrbitShellSettling(width: width, alignment: .leading)
        }
        return settling
    }

    /// The chat the Space shows, beside its pages or in its Ask tab.
    private var currentChatID: UUID? {
        ohm?.intelligence?.ask.shellCurrentSummary(in: model.browser.shownSpace?.id)?.id
    }
    private var activeDrawerThreadID: UUID? { isAskDrawerVisible ? arrivingThreadID ?? currentChatID : nil }
    private var shownPlace: [UUID?] {
        guard !model.browser.isClosed else { return [nil, nil] }
        return [model.browser.shownSpace?.id, model.browser.shownTab?.id]
    }

    private var paneAnimation: Animation? {
        reduceMotion ? nil : OrbitTokens.paneMotion
    }

    private var columns: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { showsSidebar && !isReaderFocusMode ? model.chrome.columnVisibility : .detailOnly },
            set: {
                if layout.showsSidebar && !isReaderFocusMode && !drawerNeedsSidebarSpace {
                    model.chrome.columnVisibility = $0
                }
            }
        )
    }

    private var inspector: Binding<Bool> {
        Binding(
            get: { isAskDrawerVisible && !isReaderFocusMode },
            set: { if !$0 && !isReaderFocusMode && showsAskDrawer { closeAskDrawer() } }
        )
    }

    /// The page the person used last, which a full Ask tab can move beside.
    private var dockableTab: TabStateModel? {
        guard !model.browser.isPrivateBrowsing, !model.selectedSpaceIsLocked else { return nil }
        return model.browser.shownSpace?.tabs.models
            .filter { $0.nativeView != .ask && !$0.isStartPage && $0.placement.isPersons }
            .max { $0.lastActivatedAt < $1.lastActivatedAt }
    }

    /// Whether the full Ask tab shows and can move beside a page.
    private var canDockAsk: Bool { model.isShowingAskSurface && dockableTab != nil }
    private var offersAskSidebar: Bool { canShowAskDrawer || canDockAsk }

    private var isContentFullscreen: Bool {
        model.pages.activePage?.isContentFullscreen == true
    }

    /// Whether another Mac's page or screen lies over this window's page.
    /// Remote simulators open in the side device panel instead of the full-window overlay.
    private var showsLiveSession: Bool {
        guard let ask = ohm?.intelligence?.ask, let session = ask.liveSession, !session.opensInDevicePanel else {
            return false
        }
        return ask.takeover.isShowing(session, in: model.windowID)
    }

    private var shellWithCoreModifiers: some View {
        shellWithDrawerModifiers
            .onChange(of: model.selectedSpaceIsLocked, initial: true) { _, isLocked in
                quickSwitcher.cancel()
                if isLocked {
                    quickSwitcher.forgetSnapshots(of: quickSwitcher.staleSnapshots(in: model))
                    putAwayDownloads()
                    agentBeads.close()
                    model.chrome.dismissDownloadPreview()
                    model.chrome.dismissCommandPalette()
                    if paletteController.isPresented { paletteController.dismiss(restoreFocus: false) }
                }
            }
            .onChange(of: aiEnabled) { _, enabled in
                guard !enabled else { return }
                if showsAskDrawer { closeAskDrawer(restorePageFocus: false) }
                deviceDock.close()
                agentBeads.close()
                if paletteController.mode == .ask { paletteController.mode = .search }
            }
            .onChange(of: isContentFullscreen) { _, fullscreen in
                if fullscreen { putAwayDownloads() }
            }
            .background {
                OrbitShellEventBridge(
                    model: model,
                    transientBrowsing: transientBrowsing,
                    paletteController: paletteController,
                    quickSwitcher: quickSwitcher,
                    agentBeads: agentBeads,
                    canUseAsk: canUseAsk,
                    isAskDrawerVisible: isAskDrawerVisible,
                    isAskPeekShown: askPeek == .shown,
                    isReaderFocusMode: isReaderFocusMode,
                    isContentFullscreen: isContentFullscreen,
                    onPutAwayDownloads: putAwayDownloads,
                    onExitReaderFocus: { setReaderFocusMode(false) },
                    onCloseAskDrawer: { closeAskDrawer() },
                    onCloseAskPeek: closeAskPeek,
                    onAskAboutElement: askAboutElement,
                    onAskAboutSelection: askAboutSelection,
                    canDismissAskDrawerOnEscape: canDismissAskDrawerOnEscape
                )
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }

    var body: some View {
        shellWithCoreModifiers
            .onChange(of: layout) { _, newLayout in
                model.chrome.columnVisibility = newLayout.initialColumns
            }
            .onChange(of: layout.newTabPosition, initial: true) { _, position in
                let preferences = BrowserAppPreferenceStore.shared
                if preferences.newTabPosition != position { preferences.newTabPosition = position }
            }
            .onChange(of: controlActiveState, initial: true) { _, state in
                model.isWindowFocusedBinding.wrappedValue = (state == .key)
            }
            .onDisappear {
                settleTask?.cancel()
                settleTask = nil
                deferredDownloadsTask?.cancel()
                deferredDownloadsTask = nil
                agentBeads.onOpenInDrawer = nil
                agentBeads.onOpenInTab = nil
                model.chrome.previewDownload = nil
                quickLookPreview.disconnect()
            }
    }

    private var sidebarTitlebar: Bool {
        stylesWindow && layout.showsSidebar && !isContentFullscreen && !isReaderFocusMode
    }

    /// A full chat puts the same navigation controls beside its own title and actions.
    private var agentNavigation: OrbitPageNavigation? {
        guard sidebarTitlebar, model.browser.shownSpace.map(model.isShowingAgents) == true else { return nil }
        return pageNavigation
    }

    private var pageNavigation: OrbitPageNavigation {
        OrbitPageNavigation(
            model: model, showsSidebar: showsSidebar, reservesButtons: !isWindowFullScreen || windowButtonsRevealed,
            toggle: toggleSidebarLayout)
    }

    private var sidebarListsChats: Bool {
        showsSidebar && !isReaderFocusMode
            && model.browser.shownSpace.map(model.isShowingAgents) == true
    }

    private var shellWithDrawerModifiers: some View {
        // Only changes that can constrain the vertical panes need to invalidate the shell.
        let limit =
            layout.showsSidebar
            ? Self.maximumSidebarWidth + OrbitPageNavigation.minimumWidth(showsSidebar: true)
                + Self.maximumAskWidth + 2 * Self.dividerWidth
            : 0
        return
            rootShellStack
            .frame(minWidth: minimumWidth, maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: CGFloat.self) {
                min($0.size.width, limit)
            } action: {
                windowWidth = $0
            }
            // The split is wider than the window while its sidebar opens, and carries what lies with it to the left.
            .overlay(alignment: .topLeading) { sidebarPeekHost }
            .modifier(
                WindowButtonsOverlapObserver(
                    windowID: model.windowID, isActive: sidebarTitlebar && isWindowFullScreen,
                    overlap: { [self] window in buttonsOverlapSidebar(in: window) },
                    onChange: { revealed in if windowButtonsRevealed != revealed { windowButtonsRevealed = revealed } }
                )
            )
            .overlay(alignment: .topTrailing) { askPeekHost }
            .environment(model)
            .environment(agentsChats)
            .environment(\.liveSessionWindowID, model.windowID)
            .environment(\.orbitQuickLookPreview, quickLookPreview)
            .background {
                OrbitToolbarAccentTitlebar(model: model, enabled: usesToolbar && layout.inline)
                if stylesWindow {
                    BrowserToolbarBridge(
                        model: model, agentBeads: agentBeads, askHeader: askDrawerChats.header,
                        splitAnchor: toolbarSplitAnchor, update: updateToolbar)
                }
            }
            .orbitOptionDoubleTap {
                if paletteController.isPresented {
                    paletteController.dismiss()
                } else {
                    openAskField()
                }
            }
            .onChange(of: pendingChat, initial: true) { openNotification() }
            .onChange(of: model.chrome.askDrawerRequest, initial: true) { _, request in
                model.chrome.askDrawerRequest = nil
                if case .show(let threadID) = request { openAskInDrawer(threadID, focuses: true) }
                guard request == .toggle, !paletteController.isPresented else { return }
                if isReaderFocusMode {
                    // Leaving focus brings back a drawer it tucked away; only a closed one opens.
                    let wasOpen = isAskDrawerVisible
                    setReaderFocusMode(false)
                    if wasOpen { return }
                }
                if focusesOpenAskDrawer() { askFocusRequest &+= 1 } else { toggleAskDrawer() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .orbitToggleAgents)) { note in
                if note.object as? UUID == model.windowID { toggleAsk(in: .tab) }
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
            .modifier(
                OrbitDiagnosticsNotificationBridge(
                    isWindowFocused: model.isWindowFocused,
                    onFixSite: diagnoseActiveSite,
                    onOpenHealth: { windows?.openHealthCheck() }
                )
            )
            .onChange(of: isAskDrawerVisible, initial: true) { _, visible in
                if model.chrome.isAskDrawerPresented != visible {
                    model.chrome.isAskDrawerPresented = visible
                }
            }
            .onAppear {
                // A launch can bring an agent's tab back. Its chat slides in beside it once the window is up.
                let isLaunch = drawerPlace.isEmpty
                drawerPlace = shownPlace
                if isLaunch, aiEnabled, let owner = model.browser.shownTab?.agentID {
                    Task {
                        for _ in 0..<40 where model.pages.activePage?.nativeView.window?.isVisible != true {
                            try? await Task.sleep(for: .milliseconds(50))
                        }
                        guard model.browser.shownTab?.agentID == owner else { return }
                        _ = ohm?.activate()
                        openAskInDrawer(owner)
                    }
                }
                agentBeads.onOpenInDrawer = { openAskInDrawer($0, focuses: true) }
                agentBeads.onOpenInTab = openAskInTab
                quickLookPreview.connect { selected, items in
                    presentQuickLook(selected, in: items)
                }
                model.chrome.previewDownload = { url in
                    if let url {
                        presentQuickLook(url, in: [url], tag: Self.downloadQuickLookTag)
                    } else {
                        (windows?.window(for: model.windowID) as? BrowserMacWindow)?.quickLook.dismiss(
                            tag: Self.downloadQuickLookTag)
                    }
                }
                shareAskFolder()
                prefetchAskDrawerChat()
            }
            // An agent's tab comes with the chat that works in it, which stays until the person closes it.
            .onChange(of: shownPlace) { left, place in
                // A notification records its own selection synchronously. Any other move supersedes the tap.
                if drawerPlace != place {
                    ohm?.intelligence?.ask.clearNotificationDestination(in: model.windowID)
                }
                if left[0] == place[0] { keepChat(besideTab: left[1]) }
                if let owner = arrivingThreadID {
                    if let arrival = activeSettling {
                        settling = arrival
                        scheduleSettleClear()
                    }
                    openAskInDrawer(owner, slides: false)
                }
                drawerPlace = place
                prefetchAskDrawerChat()
            }
            .onChange(of: canShowAskDrawer) { _, canShow in
                if canShow { prefetchAskDrawerChat() }
            }
            // The full Ask tab owns its conversation while it is selected.
            .onChange(of: model.isShowingAskSurface) { _, showingAsk in
                if showingAsk && showsAskDrawer {
                    closeAskDrawer(restorePageFocus: false)
                }
            }
            .onChange(of: model.chrome.sidebarToggles) { toggleSidebarLayout() }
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

            if !isContentFullscreen {
                // Compact live Device Simulator preview anchored bottom-right of Ask (or window when Ask is closed).
                OrbitDevicePreviewOverlayHost(
                    model: model,
                    state: deviceDock,
                    isAskDrawerVisible: isAskDrawerVisible && !isReaderFocusMode
                )
                .zIndex(60)

                // Held ⌃Tab recent-tab switcher (commits when Control is released).
                OrbitQuickTabSwitcherHost(model: model, controller: quickSwitcher)
                    .zIndex(110)
            }

            palette(fieldOnly: false)
                .ignoresSafeArea(.container, edges: layout.showsSidebar ? .top : [])
                .zIndex(100)
        }
        .coordinateSpace(name: shellSpace)
        .onAppear { isWindowFullScreen = windows?.window(for: model.windowID)?.styleMask.contains(.fullScreen) == true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
            if (note.object as? BrowserMacWindow)?.windowID == model.windowID { isWindowFullScreen = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { note in
            if (note.object as? BrowserMacWindow)?.windowID == model.windowID {
                isWindowFullScreen = false
                windowButtonsRevealed = false
            }
        }
    }

    // MARK: - Actions - Window layout

    private var usesToolbar: Bool {
        stylesWindow && !isContentFullscreen && !isReaderFocusMode && !layout.showsSidebar
    }

    /// How narrow the page may get beside Ask.
    private var minimumPageWidth: CGFloat {
        if usesToolbar { return BrowserToolbarState.minimumPageWidth }
        guard sidebarTitlebar else { return 0 }
        return OrbitPageNavigation.minimumWidth(showsSidebar: showsSidebar)
    }

    /// How narrow the window may get: with Ask open, no narrower than leaves the address readable above the page.
    private var minimumWidth: CGFloat? {
        guard stylesWindow else { return nil }
        let base = BrowserMacWindowKind.browserMinimumContentSize.width
        if sidebarTitlebar {
            guard isAskDrawerVisible else { return base }
            let page = OrbitPageNavigation.minimumWidth(showsSidebar: false)
            return max(base, page + Self.minimumAskWidth + Self.dividerWidth)
        }
        guard usesToolbar, isAskDrawerVisible else { return base }
        return max(base, minimumPageWidth + 1 + Self.minimumAskWidth)
    }

    private func updateToolbar(_ state: BrowserToolbarState, _ actions: BrowserToolbarState.Actions) {
        actions.askTab = openAskTab
        actions.toggleAsk = toggleAsk
        actions.editor = { palette(fieldOnly: true) }
        state.ohm = ohm
        state.softwareUpdates = softwareUpdates
        state.windows = windows
        state.paletteController = paletteController
        // Keep native traffic lights centered above both vertical layouts.
        state.set(\.style, usesToolbar ? .items : (sidebarTitlebar ? .titleBar : .none))
        state.set(\.layout, layout)
        state.set(\.verticalPageMinimum, sidebarTitlebar ? minimumPageWidth : 0)
        state.set(\.hasAsk, aiEnabled && !model.browser.isPrivateBrowsing && ohm != nil)
        state.set(\.canUseAsk, canUseAsk)
        state.set(\.canShowAsk, canShowAskDrawer)
        state.set(\.offersAskSidebar, offersAskSidebar)
        state.set(\.activeDrawerThreadID, activeDrawerThreadID)
    }

    private func palette(fieldOnly: Bool) -> OrbitCommandPaletteOverlay {
        OrbitCommandPaletteOverlay(
            model: model,
            controller: paletteController,
            onOpenInTab: openAskInTab,
            onOpenInDrawer: { openAskInDrawer($0, focuses: true) },
            onRunInBackground: {
                model.chrome.showNotice(
                    BrowserNotice(
                        message: String(localized: "Running in background"),
                        systemImage: "sparkles"
                    )
                )
            },
            onToggleSidebar: toggleSidebarLayout,
            onOpenSettings: openSettingsDestination,
            fieldOnly: fieldOnly,
            usesToolbar: usesToolbar,
            verticalPage: layout.showsSidebar && !isContentFullscreen ? detail : nil
        )
    }

    private var standardShell: some View {
        ZStack(alignment: .topLeading) {
            NavigationSplitView(columnVisibility: columns) {
                VStack(spacing: 0) {
                    if layout.showsSidebar {
                        sidebarNavigation()
                        sidebar
                        sidebarActions()
                    }
                }
                .modifier(SidebarInk())
                .ignoresSafeArea(.container, edges: layout.showsSidebar ? .top : [])
                .frame(minWidth: Self.sidebarWidth)
                .background { OrbitWindowGround().ignoresSafeArea() }
                .background {
                    OrbitShellDrawerAnchorView(
                        hidesDivider: layout.showsSidebar, opensOnHover: false, width: Double(clampedSidebarWidth),
                        onHide: sidebarClosed, onResize: { rememberSidebarWidth($0) }
                    ) {
                        sidebarAnchor.view = $0
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .navigationSplitViewColumnWidth(
                    min: Self.sidebarWidth, ideal: clampedSidebarWidth, max: sidebarLimit)
            } detail: {
                browserDetail
            }
            .navigationSplitViewStyle(.balanced)
            .ignoresSafeArea(.container, edges: layout.showsSidebar ? .top : [])

            // Reader Focus Mode's hover-revealed exit pill, tucked into the empty top band.
            if isReaderFocusMode {
                OrbitReaderFocusExitPillHost(controller: paletteController) { setReaderFocusMode(false) }
                    .transition(.opacity)
            }

            // Held ⌃Tab recent-tab switcher (IME, sheets and modals keep their keys).
            OrbitShellKeyMonitor(
                isPalettePresented: { paletteController.isPresented },
                allowsTabSwitcher: !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked
                    && !showsLiveSession,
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

    private var sidebar: OrbitSidebarView {
        OrbitSidebarView(
            model: model, paletteController: paletteController, showAgents: openAskTab)
    }

    private var sidebarPeekHost: some View {
        EdgePeekHost(
            edge: .leading, peek: $sidebarPeek, isAvailable: canPeekSidebar, width: clampedSidebarWidth,
            // The window's buttons have the corner.
            topInset: OrbitTokens.titlebarHeight, paletteController: paletteController,
            lightGround: SidebarPageCard.lightGround
        ) { margin in
            sidebarNavigation(margin: margin)
            sidebar
            sidebarActions()
        }
        .ignoresSafeArea(.container, edges: .top)
    }

    private var askPeekHost: some View {
        EdgePeekHost(
            edge: .trailing, peek: Binding(get: { askPeek }, set: moveAskPeek), isAvailable: canPeekAsk,
            width: clampedAskDrawerWidth, paletteController: paletteController,
            closesOnClick: {
                // Ask's own buttons are outside the page, and a click that picks an element is for Ask.
                (detail.frame.minX...detail.frame.maxX).contains($0.x)
                    && model.pages.activePage?.isPickingElement != true
            },
            keepsMounted: ohm?.intelligence?.ask != nil,
            onApproach: prefetchAskDrawerChat
        ) { _ in
            askPeekControls
            OrbitAskTabView(
                isDrawerPresented: askPeek == .shown,
                chats: askPeekChats,
                // The row above stands in for the header, whose sidebar button would close Ask.
                usesWindowToolbar: true,
                onOpenSettings: openSettingsDestination,
                onMove: { openAskTab() },
                onCloseDrawer: closeAskPeek
            )
            .accessibilityIdentifier("orbit-ask-peek")
        }
        .ignoresSafeArea(.container, edges: layout.showsSidebar ? .top : [])
    }

    private var askPeekControls: some View {
        HStack(spacing: 0) {
            Button("New Chat", systemImage: "square.and.pencil") { askPeekChats.header.content?.newThread() }
                .help("New Chat")
                .modifier(OrbitTabStripSurface(isShown: true, isInteractive: true))
            Spacer(minLength: 8)
            HStack(spacing: 0) { OrbitAskPlaceButtons(shown: nil, offersSidebar: true, toggle: toggleAsk) }
                .modifier(OrbitTabStripSurface(isShown: true, isInteractive: true))
        }
        .labelStyle(.iconOnly).buttonStyle(BrowserFieldButtonStyle.titlebar)
        .padding(.horizontal, 8)
        .frame(height: OrbitTokens.titlebarHeight)
    }

    /// The row beside the window's buttons, which come down with it when the sidebar floats `margin` from the window's
    /// edges.
    private func sidebarNavigation(margin: CGFloat = 0) -> some View {
        HStack(spacing: 0) {
            let reservesButtons = !isWindowFullScreen || windowButtonsRevealed
            let title: LocalizedStringKey = showsSidebar ? "Hide Sidebar" : "Show Sidebar"
            Color.clear.frame(width: reservesButtons ? OrbitTokens.titlebarControlsInset - margin : 8)
                .animation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion), value: reservesButtons)
            OrbitSpacePickerView(model: model, style: .sidebarHeader)
            Button(title, systemImage: "sidebar.left", action: toggleSidebarLayout)
                .labelStyle(.iconOnly).buttonStyle(
                    BrowserFieldButtonStyle(
                        symbolSize: 16,
                        size: CGSize(width: 34, height: 34))
                )
                .contextMenu { BrowserLayoutPicker(layout: $layout).labelStyle(.titleAndIcon) }
                .help(title)
        }
        .padding(.trailing, 8)
        .frame(height: OrbitTokens.titlebarHeight)
        // Only where it floats, as two of these would each have the buttons their own way.
        .background { if margin > 0, !isWindowFullScreen { WindowButtonsDrop(distance: margin) } }

    }

    private func buttonsOverlapSidebar(in window: NSWindow) -> Bool {
        guard let button = window.standardWindowButton(.closeButton), let host = button.window,
            host.isVisible, !button.isHiddenOrHasHiddenAncestor, button.alphaValue > 0
        else { return false }
        let frame = host.convertToScreen(button.convert(button.bounds, to: nil))
        return window.frame.intersects(frame)
    }

    private func sidebarActions() -> some View {
        OrbitSidebarFooterView(
            model: model, ohm: ohm, softwareUpdates: softwareUpdates, agentBeads: agentBeads,
            canShowAskDrawer: canShowAskDrawer, reduceMotion: reduceMotion,
            settings: { openSettingsDestination(.general) })
    }

    private var pageToolbar: some View {
        let actions = model.commandActions(windows: windows, layoutDirection: layoutDirection)
        let extensions = WebKitExtensionActions(model: model)
        let items = extensions.items
        let pinned = items.filter(\.isPinned)
        return OrbitPageToolbar(navigation: pageNavigation, palette: paletteController) {
            BrowserLocationButton(model: model, floating: true)
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .named(shellSpace))
                } action: {
                    detail.address = $0
                }
                .onDisappear { detail.address = nil }
        } actions: {
            if !model.selectedSpaceIsLocked, actions.hasCommandPage || canUseAsk || !items.isEmpty {
                ViewThatFits(in: .horizontal) {
                    if !pinned.isEmpty {
                        HStack(spacing: 0) {
                            pageActions(actions, extensions: extensions, items: items.filter { !$0.isPinned })
                            ForEach(pinned) { item in extensions.button(for: item) }
                        }
                        .fixedSize()
                    }
                    HStack(spacing: 0) { pageActions(actions, extensions: extensions, items: items) }
                        .fixedSize()
                    Menu(String(localized: "More"), systemImage: "ellipsis") {
                        pageActions(actions, extensions: extensions, items: items).labelStyle(.titleAndIcon)
                    }
                    .menuStyle(.button).menuIndicator(.hidden)
                    .background { extensionAnchors(items) }
                }
            }
        }
    }

    /// Point popups at the visible menu when an extension has no button of its own.
    private func extensionAnchors(_ items: [WebKitExtensionActions.Item]) -> some View {
        ZStack {
            ForEach(items) { item in BrowserExtensionAnchor(extensionID: item.extensionID) }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func pageActions(
        _ actions: BrowserCommandActions, extensions: WebKitExtensionActions, items: [WebKitExtensionActions.Item]
    ) -> some View {
        if actions.hasCommandPage {
            Button(String(localized: "Share"), systemImage: "square.and.arrow.up") { actions.perform(.sharePage) }
                .help(String(localized: "Share"))
        }
        if canUseAsk {
            OrbitAskPlaceButtons(
                shown: model.isShowingAskSurface ? .tab : isAskDrawerVisible ? .sidebar : nil,
                offersSidebar: offersAskSidebar, toggle: toggleAsk)
        }
        if !items.isEmpty {
            Menu(String(localized: "Extensions"), systemImage: "puzzlepiece.extension") {
                ForEach(items) { item in
                    Menu {
                        WebKitExtensionOverflowMenu(actions: extensions, item: item).labelStyle(.titleAndIcon)
                    } label: {
                        Label {
                            Text(verbatim: extensions.title(of: item))
                        } icon: {
                            if let icon = extensions.icon(for: item) {
                                Image(nsImage: icon)
                            } else {
                                Image(systemName: "puzzlepiece.extension")
                            }
                        }
                    }
                }
                .labelStyle(.titleAndIcon)
            }
            .menuIndicator(.hidden).menuStyle(.button).help(String(localized: "Extensions"))
            .background { extensionAnchors(items) }
        }
    }

    private var browserDetail: some View {
        let shellSpace = shellSpace
        return VStack(spacing: 0) {
            if sidebarTitlebar, agentNavigation == nil {
                pageToolbar
            } else if !isReaderFocusMode && !layout.showsSidebar {
                OrbitSeparateStripHost(model: model, layout: layout, usesToolbar: usesToolbar)
            }
            HStack(spacing: 0) {
                OrbitWebContentSurface(
                    model: model,
                    transientBrowsing: transientBrowsing,
                    isOverlayActive: showsLiveSession,
                    isCommandPalettePresented: false,
                    onAskAboutSelection: canShowAskDrawer ? { askAboutSelection($0) } : nil,
                    onOpenCommandPalette: { model.chrome.openLocation() },
                    onOpenSettings: openSettingsDestination,
                    onDockAskToSidebar: canDockAsk ? { dockAskTabToSidebar() } : nil
                )
                .environment(\.browserPagePresentationWindowID, model.pages.windowID)
                .environment(\.agentNavigation, agentNavigation)
                .environment(\.sidebarListsChats, sidebarListsChats)
                .modifier(OrbitShellPane(detail: detail, settling: activeSettling, onSettled: clearSettling))
                .overlay { OrbitLiveSessionHost(model: model) }
                .overlay(alignment: .top) { OrbitNoticeToastHost(model: model) }
                .onChange(of: softwareUpdates?.status) { _, _ in
                    guard controlActiveState == .key, let message = softwareUpdates?.consumePendingUpdateNotice()
                    else { return }
                    model.chrome.showNotice(BrowserNotice(message: message, systemImage: "arrow.up.circle"))
                }
                BrowserExtensionSidePanelColumn(host: model.extensionSidePanel)
                OrbitDeviceDockHost(
                    model: model, state: deviceDock, onSendScreenshotToAsk: attachDeviceScreenshotToAsk)
            }
            .modifier(
                SidebarPageCard(
                    insets: pageCardInsets, isSplit: model.browser.shownCards.count > 1, animation: paneAnimation)
            )
            .frame(maxWidth: isReaderFocusMode ? 1120 : .infinity)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .bottom) {
                OrbitElementPickerBarHost(model: model)
            }
        }
        .frame(minWidth: sidebarTitlebar ? minimumPageWidth : nil)
        .modifier(OrbitPaletteHitTestingModifier(controller: paletteController, usesToolbar: usesToolbar))
        .ignoresSafeArea(.container, edges: layout.showsSidebar ? .top : [])
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named(shellSpace))
        } action: {
            if detail.frame != $0 { detail.frame = $0 }
            if waitsForDrawerToHide, $0.width >= windowWidth - 1 {
                withAnimation(paneAnimation) { waitsForDrawerToHide = false }
            }
        }
        // The hosted window's titlebar is transparent and takes no toolbar background of its own. The page's color stays
        // with the page, or a sidebar's glass would show it too.
        .background {
            // The page card's ground extends behind the toolbar, below its controls.
            if sidebarTitlebar { OrbitWindowGround().ignoresSafeArea() }
            OrbitToolbarAccentBackground(
                model: model,
                enabled: usesToolbar && layout.inline,
                reduceMotion: reduceMotion
            )
            if usesToolbar { OrbitStartPageToolbarBackground(model: model) }
            BrowserToolbarSplitAnchor(handle: toolbarSplitAnchor)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .onChange(of: isAskDrawerVisible, initial: true) { _, isVisible in
            if isVisible { hasAskDrawer = true }
        }
        .inspector(isPresented: inspector) {
            Group {
                if canShowAskDrawer, hasAskDrawer || isAskDrawerVisible {
                    OrbitAskTabView(
                        isDrawerPresented: isAskDrawerVisible,
                        focusRequest: askFocusRequest,
                        chats: askDrawerChats,
                        usesWindowToolbar: usesToolbar,
                        onOpenSettings: openSettingsDestination,
                        onMove: { openAskTab() },
                        onCloseDrawer: { closeAskDrawer() }
                    )
                    .ignoresSafeArea(.container, edges: layout.showsSidebar ? .top : [])
                    .accessibilityIdentifier("orbit-ask-drawer")
                    .background { OrbitWindowGround().ignoresSafeArea() }
                    .background {
                        OrbitShellDrawerAnchorView(
                            hidesDivider: pageCardInsets != nil, width: Double(clampedAskDrawerWidth),
                            onResize: { rememberAskDrawerWidth($0) }
                        ) {
                            askDrawerAnchor.view = $0
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
            }
            .inspectorColumnWidth(min: Self.minimumAskWidth, ideal: clampedAskDrawerWidth, max: drawerLimit)
        }
        // What comes with a tab is there with it. Sliding in instead has the toolbar make room again and again.
        .transaction { if arrivingThreadID != nil { $0.disablesAnimations = true } }
    }

    // MARK: - Actions - Page selection

    /// Opens Ask beside the page with the passage attached and its field
    /// focused. Nothing is sent until the person asks.
    private func askAboutSelection(_ passage: BrowserAskPageContext) {
        guard canShowAskDrawer, let ask = ohm?.activate().ask else { return }
        if !isAskDrawerVisible { toggleAskDrawer() }
        ask.setAttachedPage(passage, for: currentChatID ?? model.browser.shownSpace?.id)
        askFocusRequest &+= 1
    }

    private func presentQuickLook(_ selected: URL, in items: [URL], tag: String? = nil) {
        let window =
            (windows?.window(for: model.windowID) as? BrowserMacWindow) ?? (NSApp.keyWindow as? BrowserMacWindow)
        window?.quickLook.present(selected, in: items, from: window, tag: tag)
    }

    /// Tells pages which folder a Space's chat works in, so their menus offer its elements to Ask.
    private func shareAskFolder() {
        BrowserPage.askFolder = { [weak ohm] spaceID in
            guard let ask = ohm?.intelligence?.ask else { return nil }
            return ask.localFolder(of: ask.shellCurrentSummary(in: spaceID)?.id ?? spaceID)
        }
    }

    /// Opens Ask beside the page with the element the person picked there. Its field takes the keyboard once they have
    /// picked their last, since the page has it until then.
    private func askAboutElement(_ asked: BrowserPage.ElementForAsk) {
        guard canShowAskDrawer, let ask = ohm?.activate().ask else { return }
        guard case .picked(let element) = asked else {
            if case .takenBack(let id) = asked {
                ask.detachElement(id, for: currentChatID ?? model.browser.shownSpace?.id)
            }
            return
        }
        if !isAskDrawerVisible { toggleAskDrawer() }
        ask.attach(element, for: currentChatID ?? model.browser.shownSpace?.id)
        if model.pages.activePage?.isPickingElement != true { askFocusRequest &+= 1 }
    }

    private func setReaderFocusMode(_ isOn: Bool) {
        guard isOn != isReaderFocusMode else { return }
        if isOn {
            putAwayDownloads()
            paletteController.dismiss()
            model.chrome.dismissCommandPalette()
            agentBeads.close()
        }
        withAnimation(paneAnimation) {
            isReaderFocusMode = isOn
        }
    }

    /// Opens or closes the sidebar the window has: its own with vertical tabs, and otherwise the Agents tab's list of
    /// chats, if that tab shows and has room for it.
    private func toggleSidebarLayout() {
        guard layout.showsSidebar else {
            if model.isShowingAskSurface, let isShown = model.chrome.showsChatList { hidesChatList = isShown }
            return
        }
        if isReaderFocusMode { setReaderFocusMode(false) }
        if drawerNeedsSidebarSpace {
            closeAskDrawer()
            model.chrome.columnVisibility = .all
            return
        }
        let opens = !showsSidebar
        if opens, sidebarAnchor.view?.isHiddenOrHasHiddenAncestor == false {
            reopensSidebar.toggle()
            return
        }
        let sign: CGFloat = opens ? 1 : -1
        let width = sidebarAnchor.view.map(\.bounds.width) ?? 0
        var change = cardChange(toSidebar: opens, ask: isAskDrawerVisible)
        change.leading += sign * (width > 0 ? width : clampedSidebarWidth)
        settlePages(insetBy: change)
        beginSettling(insetBy: change, alignment: .trailing)
        let pins = opens && sidebarPeek == .shown
        withAnimation(paneAnimation) {
            sidebarPeek = pins ? .pinning : .away
            model.chrome.columnVisibility = opens ? .all : .detailOnly
        }
    }

    private func sidebarClosed() {
        guard reopensSidebar else { return }
        reopensSidebar = false
        // The split is in the middle of closing it here.
        Task { if !showsSidebar { toggleSidebarLayout() } }
    }

    private func pageCardInsets(besideSidebar: Bool, besideAsk: Bool) -> EdgeInsets? {
        guard layout.showsSidebar, besideSidebar || besideAsk else { return nil }
        let margin = SidebarPageCard.margin
        // The sidebar's own rows end that far from the page.
        return EdgeInsets(top: 0, leading: besideSidebar ? 0 : margin, bottom: margin, trailing: margin)
    }

    /// What the page's card takes from the page, or gives back, once the sidebars are as given.
    private func cardChange(toSidebar sidebar: Bool, ask: Bool) -> EdgeInsets {
        let old = pageCardInsets ?? EdgeInsets()
        let new = pageCardInsets(besideSidebar: sidebar, besideAsk: ask) ?? EdgeInsets()
        return EdgeInsets(
            top: new.top - old.top, leading: new.leading - old.leading, bottom: new.bottom - old.bottom,
            trailing: new.trailing - old.trailing)
    }

    /// Holds web pages once for a sidebar or drawer move, using column shares for mixed splits.
    private func settlePages(insetBy change: EdgeInsets) {
        guard !reduceMotion else { return }
        let cards = model.browser.shownCards
        guard !cards.isEmpty else { return }
        let pagesByID = Dictionary(
            uniqueKeysWithValues: cards.compactMap { card -> (UUID, BrowserPage)? in
                guard card.nativeView == nil, let page = model.pages.residentPage(ofTab: card.id) else { return nil }
                return (card.id, page)
            })
        guard !pagesByID.isEmpty else { return }
        let totalChange = change.leading + change.trailing
        var left = layoutDirection == .rightToLeft ? change.trailing : change.leading
        if pagesByID.count == cards.count {
            let pages = pagesByID.values
                .map { (page: $0, place: $0.nativeView.convert($0.nativeView.bounds, to: nil)) }
                .sorted { $0.place.minX < $1.place.minX }
            let width = pages.map(\.place.width).reduce(0, +)
            guard width > 0 else { return }
            for (page, place) in pages {
                let right = totalChange * place.width / width - left
                page.settle(insetBy: NSEdgeInsets(top: change.top, left: left, bottom: change.bottom, right: right))
                left = -right
            }
            return
        }
        var ordered = Array(zip(cards, splitShares(for: cards)))
        if layoutDirection == .rightToLeft { ordered.reverse() }
        for (card, share) in ordered {
            let right = totalChange * share - left
            pagesByID[card.id]?.settle(
                insetBy: NSEdgeInsets(top: change.top, left: left, bottom: change.bottom, right: right))
            left = -right
        }
    }

    private func splitShares(for cards: [TabStateModel]) -> [CGFloat] {
        guard cards.count > 1 else { return cards.isEmpty ? [] : [1] }
        if let spaceID = model.browser.shownSpace?.id,
            let settled = model.browser.windowModel?.cards(in: spaceID),
            settled.columnShares.count == cards.count
        {
            let values = settled.columnShares.map { CGFloat($0) }
            let sum = values.reduce(0, +)
            if sum > 0.01 { return values.map { $0 / sum } }
        }
        return Array(repeating: 1 / CGFloat(cards.count), count: cards.count)
    }

    private func beginSettling(insetBy change: EdgeInsets, alignment: Alignment) {
        guard !reduceMotion, model.browser.shownCards.contains(where: { $0.nativeView != nil }) else { return }
        let base = settling?.width ?? detail.paneWidth
        guard base > 0 else { return }
        let target = max(minimumPageWidth, base - (change.leading + change.trailing))
        settling = OrbitShellSettling(width: target, alignment: alignment)
        scheduleSettleClear()
    }

    private func scheduleSettleClear() {
        settleTask?.cancel()
        settleTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            clearSettling()
        }
    }

    private func clearSettling() {
        settleTask?.cancel()
        settleTask = nil
        if settling != nil { settling = nil }
    }

    private func prefetchAskDrawerChat() {
        guard canShowAskDrawer, let ask = ohm?.intelligence?.ask, let spaceID = model.browser.shownSpace?.id
        else { return }
        let target =
            model.browser.shownTab.flatMap { ask.chat(besideTab: $0.id, in: spaceID)?.id }
            ?? ask.shellCurrentSummary(in: spaceID)?.id
        if let target { ask.prefetchThread(target) }
    }

    /// The address field asking Ask, or searching where Ask isn't there to answer.
    private func openAskField() {
        guard !model.selectedSpaceIsLocked else { return }
        if canUseAsk {
            model.chrome.openAsk(attachingPage: model.pages.activePage != nil)
        } else {
            model.chrome.toggleCommandBar()
        }
    }

    private func putAwayDownloads() {
        deferredDownloadsTask?.cancel()
        deferredDownloadsTask = nil
        model.chrome.isDownloadsPresented = false
    }

    /// Keeps the width the person dragged Ask to. No other width is theirs: a small window can squeeze it.
    private func rememberAskDrawerWidth(_ width: Double) {
        askDrawerWidth = min(Double(Self.maximumAskWidth), max(Double(Self.minimumAskWidth), width.rounded()))
    }

    private func rememberSidebarWidth(_ measured: Double? = nil) {
        guard showsSidebar else { return }
        let raw = measured ?? sidebarAnchor.view.map { Double($0.bounds.width) }
        guard let raw, raw.isFinite, raw > 0 else { return }
        let clamped = min(
            Double(Self.maximumSidebarWidth), max(Double(Self.sidebarWidth), raw.rounded()))
        if abs(storedSidebarWidth - clamped) >= 1 { storedSidebarWidth = clamped }
    }

    private func moveAskDrawer(toShown shown: Bool) {
        guard showsAskDrawer != shown else { return }
        var change = cardChange(toSidebar: showsSidebar, ask: shown)
        if shown {
            change.trailing += min(
                detail.frame.width - minimumPageWidth, clampedAskDrawerWidth + Self.dividerWidth)
        } else {
            let ask = askDrawerAnchor.view.map { Double($0.bounds.width) } ?? Double(clampedAskDrawerWidth)
            change.trailing -= ask + Self.dividerWidth
        }
        settlePages(insetBy: change)
        beginSettling(insetBy: change, alignment: .leading)
        showsAskDrawer = shown
    }

    /// Whether ⌥⌘A goes to an Ask sidebar that is open while the keyboard is elsewhere, rather than closing it. The
    /// menu's own item, clicked, does what it says.
    private func focusesOpenAskDrawer() -> Bool {
        guard isAskDrawerVisible, let window = askDrawerAnchor.view?.window else { return false }
        let isClick = NSApp.currentEvent.map { [.leftMouseDown, .leftMouseUp].contains($0.type) } == true
        return !isClick && !isResponderInsideAskDrawer(window.firstResponder, in: window)
    }

    /// Shows Ask in `place`, or puts it away where it already shows.
    private func toggleAsk(in place: OrbitAskPlace) {
        if place == .sidebar {
            if model.isShowingAskSurface { dockAskTabToSidebar() } else { toggleAskDrawer() }
        } else if model.isShowingAskSurface {
            leaveAskTab()
        } else {
            openAskTab()
        }
    }

    private func toggleAskDrawer() {
        guard canShowAskDrawer else { return }
        if isAskDrawerVisible {
            closeAskDrawer()
        } else {
            if askPeek != .shown { showChatBesidePage() }
            moveAskDrawer(toShown: true)
            askFocusRequest &+= 1
            agentBeads.close()
        }
    }

    private func showChatBesidePage() {
        ohm?.activate().ask.showChat(besideTab: model.browser.shownTab?.id, in: model.browser.shownSpace?.id)
    }

    /// Ask leaves the edge into its sidebar when that is what opened.
    private func moveAskPeek(to place: EdgePeek) {
        if place == .shown {
            showChatBesidePage()
            agentBeads.close()
        } else if canPeekAsk {
            keepChat(besideTab: model.browser.shownTab?.id)
        }
        askPeek = askPeek == .shown && isAskDrawerVisible ? .pinning : place
    }

    private func closeAskPeek() {
        let page = model.pages.activePage
        let hasKeyboard = page?.nativeView.window?.firstResponder is NSTextView
        moveAskPeek(to: .away)
        if hasKeyboard { page?.focusRestoration.requestPageFocus() }
    }

    private func keepChat(besideTab tabID: UUID?) {
        if showsAskDrawer || askPeek == .shown {
            ohm?.intelligence?.ask.keepChat(besideTab: tabID, in: model.browser.shownSpace?.id)
        }
    }

    private func openNotification() {
        guard aiEnabled, !model.browser.isPrivateBrowsing, let ask = ohm?.intelligence?.ask,
            ask.notificationWindowID == model.windowID, let target = ask.notificationDestination,
            let chat = ask.chat(for: target), let space = ask.spaceID(of: chat)
        else { return }
        // The sync and a manual selection can arrive in the same view update.
        guard drawerPlace.isEmpty || drawerPlace == shownPlace else {
            return ask.clearNotificationDestination(in: model.windowID)
        }
        if let locked = ask.lockedSpaces(of: chat).first {
            if model.browser.shownSpace?.id != locked {
                model.browser.selectSpace(locked)
                model.pages.select()
            }
            drawerPlace = shownPlace
            return
        }
        guard ask.isVisible(chat) else { return }
        defer { drawerPlace = shownPlace }
        let preferred = ask.preferredPlacement(for: chat.id)
        let preferFullScreenAsk =
            switch preferred {
            case .tab: true
            case .sidebar: false
            case nil: model.isShowingAskSurface
            }
        if space != model.browser.shownSpace?.id {
            model.browser.selectSpace(space)
            model.pages.select()
        }
        guard canUseAsk, model.browser.shownSpace?.id == space else { return }
        if preferFullScreenAsk || (preferred == nil && model.isShowingAskSurface) {
            ask.show(chat.id)
            openAskTab()
            askFocusRequest &+= 1
            return
        }
        if let tab = chat.boundTabID,
            model.browser.core.state.spaceID(forTab: tab) == space
        {
            model.browser.selectTab(tab)
            model.pages.select()
        } else if preferred == .sidebar, model.isShowingAskSurface, let webTab = dockableTab {
            model.browser.selectTab(webTab.id)
            model.pages.select()
        }
        // The notification chose the chat, even if this tab belongs to another agent.
        openAskInDrawer(chat.id, focuses: true)
        // The visible Ask surface consumes the destination once it shows this chat.
    }

    /// Shows chat `threadID` in its Space, where the full Ask tab has it if that is what shows and the sidebar has it
    /// otherwise, sliding in unless it comes with a page of its own. Its field takes the keyboard only when the person
    /// asked for it.
    private func openAskInDrawer(_ threadID: UUID, slides: Bool = true, focuses: Bool = false) {
        let wasShowingAskSurface = model.isShowingAskSurface
        guard goToChat(threadID, keepFullScreenAsk: wasShowingAskSurface) else { return }
        if wasShowingAskSurface || model.isShowingAskSurface {
            if !model.isShowingAskSurface { openAskTab() }
            if focuses { askFocusRequest &+= 1 }
            return
        }
        if isReaderFocusMode { setReaderFocusMode(false) }
        if slides {
            moveAskDrawer(toShown: true)
        } else {
            withTransaction(\.disablesAnimations, true) { showsAskDrawer = true }
        }
        if focuses { askFocusRequest &+= 1 }
    }

    /// Makes chat `threadID` the one its Space shows and goes to that Space, on the chat's own page when it wasn't the
    /// one on screen.
    private func goToChat(_ threadID: UUID, keepFullScreenAsk: Bool = false) -> Bool {
        guard !model.browser.isPrivateBrowsing, let ask = ohm?.activate().ask,
            let chat = ask.shellVisibleSummary(threadID),
            let spaceID = ask.shellSpaceID(of: chat)
        else { return false }
        if let target = ask.notificationDestination, ask.chat(for: target)?.id != threadID {
            ask.clearNotificationDestination(in: model.windowID)
        }
        ask.show(threadID)
        if spaceID != model.browser.shownSpace?.id {
            model.browser.selectSpace(spaceID)
            if !keepFullScreenAsk, let tabID = chat.boundTabID,
                model.browser.core.state.spaceID(forTab: tabID) == spaceID
            {
                model.browser.selectTab(tabID)
            }
            model.pages.select()
        }
        model.chrome.dismissCommandPalette()
        agentBeads.close()
        return model.browser.shownSpace?.id == spaceID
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
        keepChat(besideTab: model.browser.shownTab?.id)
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
        waitsForDrawerToHide = drawerNeedsSidebarSpace && detail.frame.width < windowWidth - 1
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
        if showsAskDrawer { closeAskDrawer(restorePageFocus: false) }
        if askPeek == .shown { moveAskPeek(to: .away) }
        model.browser.openAsk()
        model.pages.select()
        agentsChats.requestFocus()
    }

    /// Goes back to what the window showed before the full Ask tab, which stays open. A window that has shown nothing
    /// else since it opened goes to the page the person used last.
    private func leaveAskTab() {
        guard let askTab = model.browser.shownTab else { return }
        model.browser.selectDismissalFallback(afterDismissing: askTab.id)
        if model.browser.shownTab == nil, let dockableTab { model.browser.selectTab(dockableTab.id) }
        model.pages.select()
        // The person put Ask away, so an agent's tab comes back without its chat.
        drawerPlace = shownPlace
    }

    /// Goes back to the page the person used last, with Ask beside it on the chat its tab had, or on a new one.
    private func dockAskTabToSidebar() {
        guard let dockableTab else { return }
        let threadID = currentChatID
        model.browser.selectTab(dockableTab.id)
        model.pages.select()
        // The person chose what goes beside the tab, whoever works in it.
        drawerPlace = shownPlace
        if let threadID { return openAskInDrawer(threadID, focuses: true) }
        guard let ask = ohm?.activate().ask, canShowAskDrawer else { return }
        ask.clearNotificationDestination(in: model.windowID)
        ask.showNew(in: model.browser.shownSpace?.id)
        moveAskDrawer(toShown: true)
        askFocusRequest &+= 1
        agentBeads.close()
    }

    /// Opens chat `threadID` in its Space's full Ask tab.
    private func openAskInTab(_ threadID: UUID) {
        guard goToChat(threadID) else { return }
        openAskTab()
    }

    private func diagnoseActiveSite() {
        guard !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked,
            let ask = ohm?.activate().ask,
            ask.readiness(of: nil).canSend
        else {
            windows?.openHealthCheck()
            return
        }
        let spaceID = model.browser.shownSpace?.id
        let thread = ask.startThread(in: spaceID, select: false)
        let activePage = model.pages.activePage
        let pageContext = BrowserAskPageContext(
            link: activePage?.linkToCopy,
            title: activePage?.live.title ?? "",
            tabID: model.browser.shownTab?.id,
            spaceID: spaceID
        )
        openAskInDrawer(thread.id)
        ask.send(
            "This page isn’t loading or working properly. Inspect it with ohm_diagnose and propose the safest fix.",
            in: thread.id,
            page: pageContext
        )
    }

    private func openSettingsDestination(_ destination: BrowserSettingsDestination?) {
        model.chrome.dismissCommandPalette()
        guard let space = model.browser.shownSpace else { return }
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        windows?.openSettings(destination ?? .general, for: assignment, in: model.windowID)
    }

    private func attachDeviceScreenshotToAsk(_ shot: OhmDeviceScreenshotResult) async -> Bool {
        guard canUseAsk, let ask = ohm?.activate().ask else {
            model.chrome.showNotice(
                BrowserNotice(
                    message: String(localized: "Agents aren’t available in this Space."),
                    systemImage: "exclamationmark.triangle"
                )
            )
            return false
        }
        let ext = shot.format == .png ? "png" : "jpg"
        let data = shot.data
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "Ohm Ask Attachments/\(UUID().uuidString)", directoryHint: .isDirectory)
        let file = folder.appending(path: "Device Screenshot.\(ext)")
        let spaceID = model.browser.shownSpace?.id
        let chatID = currentChatID ?? spaceID
        let wrote = await Task.detached(priority: .userInitiated) { () -> Bool in
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try data.write(to: file, options: .atomic)
                return true
            } catch {
                try? FileManager.default.removeItem(at: folder)
                return false
            }
        }.value
        guard wrote else {
            model.chrome.showNotice(
                BrowserNotice(
                    message: String(localized: "Couldn’t save simulator screenshot."),
                    systemImage: "exclamationmark.triangle"
                )
            )
            return false
        }
        guard canUseAsk, model.browser.shownSpace?.id == spaceID else {
            Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: folder) }
            return false
        }
        if canShowAskDrawer, !isAskDrawerVisible { toggleAskDrawer() }
        ask.setAttachments(ask.attachments(for: chatID) + [BrowserAskAttachment(fileURL: file)], for: chatID)
        askFocusRequest &+= 1
        return true
    }
}

// MARK: - Notifications

extension Notification.Name {
    /// Goes to the Agents tab of a window's Space, or back from it (`object`: the window's `UUID`).
    static let orbitToggleAgents = Notification.Name("ohm.agents.toggle")
    /// Toggles the single-window Device Simulator dock. Optional `object`: target window `UUID`.
    static let orbitDeviceDockToggle = Notification.Name("ohm.deviceDock.toggle")
    /// Opens the Device Simulator dock for a device ID (`object: String`, optional `userInfo["windowID"]`).
    static let orbitDeviceDockOpen = Notification.Name("ohm.deviceDock.open")
}

// MARK: - Isolated Shell Observers

/// Observes transient palette, peek, download, and Escape triggers outside `OrbitMacShellView.body`
/// so pressing `Cmd-L` / `Cmd-T` / `Esc`, toggling Find, or opening Peek never cascades through
/// the entire shell, sidebar, topbar, or web content surface.
private struct OrbitShellEventBridge: View {
    let model: BrowserRootModel
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    let paletteController: OrbitCommandPaletteController
    let quickSwitcher: OrbitQuickTabSwitcherController
    let agentBeads: OrbitAgentBeadsController
    let canUseAsk: Bool
    let isAskDrawerVisible: Bool
    let isAskPeekShown: Bool
    let isReaderFocusMode: Bool
    let isContentFullscreen: Bool
    let onPutAwayDownloads: () -> Void
    let onExitReaderFocus: () -> Void
    let onCloseAskDrawer: () -> Void
    let onCloseAskPeek: () -> Void
    let onAskAboutElement: (BrowserPage.ElementForAsk) -> Void
    let onAskAboutSelection: (BrowserAskPageContext) -> Void
    let canDismissAskDrawerOnEscape: () -> Bool

    @State private var editingTabID: UUID?

    private var activePeekRequest: BrowserPeekRequest? {
        model.orbitActivePeekRequest(in: transientBrowsing)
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

    /// The page the person is pointing at an element of, for Ask.
    private var elementPage: BrowserPage? {
        guard let page = model.pages.activePage, page.isPickingElement else { return nil }
        return page
    }

    private var activeReaderPage: BrowserPage? {
        guard let page = model.pages.activePage, page.readerModeState.isActive else { return nil }
        return page
    }

    private var hasEscapeDismissTarget: Bool {
        paletteController.isPresented
            || activePicker != nil
            || elementPage != nil
            || activeFindPage != nil
            || activePeekRequest != nil
            || isAskDrawerVisible
            || isAskPeekShown
            || isReaderFocusMode
            || activeReaderPage != nil
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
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
                    case .newTab:
                        paletteController.open(canUseAsk: canUseAsk, opensInNewTab: true)
                    case .commandBar:
                        paletteController.open(canUseAsk: canUseAsk, attachPage: model.pages.activePage != nil)
                    case .editLocation(let text):
                        if sameTab, paletteController.isPresented, paletteController.mode == .search {
                            paletteController.reselectLocation()
                            return
                        }
                        paletteController.open(mode: .search, canUseAsk: canUseAsk, initialQuery: text)
                    case .ask(let attachingPage):
                        paletteController.open(mode: .ask, canUseAsk: canUseAsk, attachPage: attachingPage)
                    }
                } else if paletteController.isPresented {
                    paletteController.dismiss()
                }
            }
            .onChange(of: model.chrome.askModeSwitchRequest) { _, request in
                guard let request, paletteController.isPresented, !model.selectedSpaceIsLocked else { return }
                paletteController.attachesActivePage = request.attachPage
                paletteController.setMode(.ask, canUseAsk: canUseAsk)
            }
            .onChange(of: paletteController.isPresented) { _, isPresented in
                if isPresented {
                    quickSwitcher.cancel()
                    agentBeads.close()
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
                quickSwitcher.cancel()
                model.chrome.dismissDownloadPreview()
            }
            // ⌃Tab shows each tab as it was left.
            .onChange(of: model.pages.presentedTabIDs) { left, shown in
                for tabID in left where !shown.contains(tabID) { quickSwitcher.capture(tabID, in: model) }
            }
            .onChange(of: model.browser.sessionRevision) { _, _ in
                quickSwitcher.forgetSnapshots(of: quickSwitcher.staleSnapshots(in: model))
            }
            .onChange(of: model.browser.shownSpace?.profileID) { _, _ in model.chrome.dismissDownloadPreview() }
            .onChange(of: model.chrome.isDownloadsPresented) { _, isPresented in
                guard isPresented else { return }
                guard !model.selectedSpaceIsLocked, !isContentFullscreen else {
                    onPutAwayDownloads()
                    return
                }
                if isReaderFocusMode {
                    onPutAwayDownloads()
                    onExitReaderFocus()
                    let targetSpaceID = model.browser.shownSpace?.id
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(180))
                        guard !Task.isCancelled,
                            !isReaderFocusMode,
                            !isContentFullscreen,
                            !model.selectedSpaceIsLocked,
                            model.browser.shownSpace?.id == targetSpaceID
                        else { return }
                        model.chrome.isDownloadsPresented = true
                    }
                }
            }
            .onChange(of: model.pages.activePage?.elementForAsk) { _, element in
                guard let element else { return }
                model.pages.activePage?.elementForAsk = nil
                onAskAboutElement(element)
            }
            .onChange(of: model.pages.activePage?.selectionForAsk) { _, passage in
                guard let passage else { return }
                model.pages.activePage?.selectionForAsk = nil
                onAskAboutSelection(passage)
            }
            .onChange(of: transientBrowsing.orphanedPeeks(in: model.browser), initial: true) {
                transientBrowsing.reconcilePeeks(in: model.browser)
            }
            .onChange(of: transientBrowsing.peekRequests, initial: true) {
                model.pages.retainPeekPages(for: transientBrowsing.peekRequests)
            }
            .orbitEscapeMonitor(
                isActive: hasEscapeDismissTarget,
                shouldHandle: canHandleOrderedEscape,
                perform: handleOrderedEscape
            )
    }

    private func canHandleOrderedEscape() -> Bool {
        let responder = NSApp.keyWindow?.firstResponder
        // The live viewer closes with Escape itself, or sends it to the other Mac.
        if isContentFullscreen || responder is TakeoverNSView { return false }
        if (responder as? OrbitDeviceSurfaceHostView)?.sendsKeysToRemote == true { return false }
        // Words selected in a chat leave Escape to the peek around them. A field has its own use for it.
        if responder is NSTextView, !(isAskPeekShown && responder is OrbitAskTextView) { return false }
        if paletteController.isPresented || activePeekRequest != nil {
            return true
        }
        if activePicker != nil || elementPage != nil || isAskPeekShown || canDismissAskDrawerOnEscape() {
            return true
        }
        return isReaderFocusMode || activeFindPage != nil || activeReaderPage != nil
    }

    private func handleOrderedEscape() {
        if paletteController.isPresented {
            paletteController.dismiss()
        } else if activePeekRequest != nil {
            dismissActivePeek()
        } else if let activePicker {
            activePicker.escape()
        } else if let elementPage {
            elementPage.cancelElementPicking()
        } else if isAskPeekShown {
            onCloseAskPeek()
        } else if canDismissAskDrawerOnEscape() {
            onCloseAskDrawer()
        } else if let findPage = activeFindPage {
            findPage.dismissFind()
        } else if isReaderFocusMode {
            onExitReaderFocus()
        } else if let activeReaderPage {
            activeReaderPage.toggleReaderMode()
        }
    }

    private func dismissActivePeek() {
        guard let request = activePeekRequest else { return }
        if let peekPage = model.pages.peekPage {
            model.pages.returnFocus(fromPeek: peekPage)
        }
        _ = transientBrowsing.dismissPeek(request)
    }
}

/// Only the address pill yields its place to the palette. Keep observation out of the shell.
private struct OrbitAddressVisibility: ViewModifier {
    let palette: OrbitCommandPaletteController?

    func body(content: Content) -> some View {
        let hidden = palette?.isPresented == true
        content.opacity(hidden ? 0 : 1).allowsHitTesting(!hidden).accessibilityHidden(hidden)
    }
}

/// Keeps clicks from the page while the command palette floats over it.
private struct OrbitPaletteHitTestingModifier: ViewModifier {
    let controller: OrbitCommandPaletteController
    let usesToolbar: Bool

    func body(content: Content) -> some View {
        content.allowsHitTesting(!controller.isPresented || usesToolbar)
    }
}

private struct OrbitReaderFocusExitPillHost: View {
    let controller: OrbitCommandPaletteController
    let onExit: () -> Void

    var body: some View {
        OrbitReaderFocusExitPill(onExit: onExit)
            .frame(maxWidth: .infinity, alignment: .center)
            .allowsHitTesting(!controller.isPresented)
    }
}

/// The window's notice, at the top of the page in the middle. It keeps below a find bar, which it would reach in a
/// narrow page.
private struct OrbitNoticeToastHost: View {
    // MARK: - Static Variables

    private static let inset: CGFloat = 10
    /// What the find bar takes from the top of a page.
    private static let findBarHeight: CGFloat = 40

    // MARK: - Variables

    let model: BrowserRootModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var showsFindBar: Bool {
        model.pages.activePage?.isFindPresented == true || model.pages.commandPage?.isFindPresented == true
    }

    // MARK: - Body

    var body: some View {
        let notices = model.chrome.notices
        ZStack {
            if let notice = notices.shown {
                OrbitNoticeToastView(notice: notice) { notices.dismiss(notice) }
                    .allowsHitTesting(notice.action != nil)
                    .transition(reduceMotion ? .opacity : .orbitFluidPop(anchor: .top))
            }
        }
        .padding(.horizontal, Self.inset)
        .padding(.top, Self.inset + (showsFindBar ? Self.findBarHeight : 0))
        .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: notices.shown)
    }
}

/// Lays another Mac's page or screen over the browser page of the window that asked for it, and of no other.
private struct OrbitLiveSessionHost: View {
    // MARK: - Static Variables

    private static let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    private static let margin: CGFloat = 12

    // MARK: - Variables

    let model: BrowserRootModel
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.browserMacWindows) private var windows
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var ask: AskSessionStore? { ohm?.intelligence?.ask }
    private var shownSession: AskLiveSession? {
        guard let ask, let session = ask.liveSession, ask.takeover.isShowing(session, in: model.windowID) else {
            return nil
        }
        return session
    }
    private var isInFront: Bool {
        guard let windows else { return model.isWindowFocused }
        return NSApp.orderedWindows.lazy.compactMap(windows.browserWindowID).first == model.windowID
    }

    // MARK: - Body

    var body: some View {
        let shown = shownSession
        let overlaySession = shown.flatMap { $0.opensInDevicePanel ? nil : $0 }
        ZStack {
            if let ask, let overlaySession {
                OrbitAskTakeoverView(
                    session: overlaySession, controller: ask.takeover, ask: ask, browser: model.browser,
                    spaceAccess: model.spaceAccess
                ) { ask.dismiss(overlaySession) }
                .id(overlaySession.id)
                .clipShape(Self.shape)
                .orbitHairlineRim(in: Self.shape)
                .padding(Self.margin)
                .onDisappear { ask.dismiss(overlaySession) }
                .transition(reduceMotion ? .opacity : OhmMotion.inPlaceTransition)
            }
        }
        .animation(OhmMotion.resolved(OhmMotion.morph, reduceMotion: reduceMotion), value: overlaySession?.id)
        .onChange(of: ask?.liveSession?.id, initial: true) {
            guard let ask, let session = ask.liveSession else { return }
            ask.takeover.claim(session, for: model.windowID, isInFront: isInFront)
        }
        // Settings asks from a window of its own.
        .onChange(of: shown?.id) { _, id in if id != nil { windows?.bringForward(model.windowID) } }
        .onChange(of: ask?.takeover.returnRequests) {
            if shown != nil { windows?.bringForward(model.windowID) }
        }
    }
}

private struct OrbitQuickTabSwitcherHost: View {
    let model: BrowserRootModel
    let controller: OrbitQuickTabSwitcherController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if controller.isVisible {
                OrbitQuickTabSwitcherOverlay(model: model, controller: controller)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(reduceMotion ? .opacity : .orbitFluidPop(anchor: .center))
            }
        }
        .animation(reduceMotion ? nil : OrbitTokens.floatAppearSpring, value: controller.isVisible)
    }
}

private struct OrbitElementPickerBarHost: View {
    let model: BrowserRootModel

    var body: some View {
        if !model.selectedSpaceIsLocked, let page = model.pages.activePage, page.elementPicker.isActive {
            let picker = page.elementPicker
            BrowserElementPickerBar(picker: picker).id(ObjectIdentifier(picker))
        }
    }
}

/// Single owner for Device Simulator presentation state (compact floating preview vs expanded trailing dock)
/// so `OrbitMacShellView.body` never invalidates when opening, collapsing, expanding, resizing, or closing.
@Observable
@MainActor
private final class OrbitDeviceDockState {
    // MARK: - Types

    enum Mode: Equatable {
        case compact
        case expanded
    }

    // MARK: - Variables

    var isPresented = false
    var mode: Mode = .compact
    /// Presentation mode for a remote simulator session opened from a chat card.
    var remoteMode: Mode = .expanded
    var activeDevice: OhmDeviceInfo?
    var requestedDeviceID: String?
    var openError: (deviceID: String, message: String)?
    var hasAgentLease = false
    private var openGeneration: UInt64 = 0

    // MARK: - Actions

    func open(deviceID: String?, mode targetMode: Mode, openedByAgent: Bool = false) {
        let previousID = activeDevice?.id
        openGeneration &+= 1
        let generation = openGeneration
        openError = nil
        requestedDeviceID = deviceID?.isEmpty == false ? deviceID : nil
        if openedByAgent { hasAgentLease = true }
        mode = targetMode
        isPresented = true
        guard let deviceID = requestedDeviceID else { return }
        let shared = OhmDeviceController.shared
        Task {
            if let previousID, previousID != deviceID {
                await shared.releaseLease(deviceID: previousID, owner: OrbitDeviceDockView.leaseOwner)
            }
            do {
                let result = try await shared.openOrAttach(
                    id: deviceID, owner: OrbitDeviceDockView.leaseOwner, asViewer: true)
                if isPresented, openGeneration == generation {
                    activeDevice = result.device
                    requestedDeviceID = nil
                } else {
                    await shared.releaseLease(deviceID: result.device.id, owner: OrbitDeviceDockView.leaseOwner)
                }
            } catch {
                if isPresented, openGeneration == generation {
                    requestedDeviceID = nil
                    openError = (deviceID, error.localizedDescription)
                }
            }
        }
    }

    func expand() {
        guard isPresented else { return }
        mode = .expanded
    }

    func collapse() {
        guard isPresented else { return }
        mode = .compact
    }

    func close() {
        openGeneration &+= 1
        let previousDeviceID = activeDevice?.id
        isPresented = false
        mode = .compact
        activeDevice = nil
        requestedDeviceID = nil
        openError = nil
        hasAgentLease = false
        if let previousDeviceID {
            Task {
                await OhmDeviceController.shared.releaseLease(
                    deviceID: previousDeviceID, owner: OrbitDeviceDockView.leaseOwner)
            }
        }
    }

    func refreshAgentLease() async {
        guard isPresented, let id = activeDevice?.id else { return }
        let report = await OhmDeviceController.shared.listDevices(forceRefresh: true)
        guard !Task.isCancelled, isPresented, activeDevice?.id == id else { return }
        hasAgentLease = report.activeLeases[id]?.contains(where: { $0 != OrbitDeviceDockView.leaseOwner }) == true
    }
}

/// Floating bottom-right compact live preview card shown over Ask (or the browser window when Ask is closed).
private struct OrbitDevicePreviewOverlayHost: View {
    let model: BrowserRootModel
    let state: OrbitDeviceDockState
    let isAskDrawerVisible: Bool

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var ask: AskSessionStore? { ohm?.intelligence?.ask }

    private var remoteContext: OrbitDeviceRemoteContext? {
        guard OhmAIFeatures.shared.isEnabled, !model.selectedSpaceIsLocked,
            let ask, let session = ask.liveSession, let device = session.remoteDevice,
            ask.takeover.isShowing(session, in: model.windowID)
        else { return nil }
        return OrbitDeviceRemoteContext(
            sessionID: session.id, controller: ask.takeover, device: device, hostName: session.hostName)
    }

    private var showsRemoteCompactCard: Bool {
        remoteContext != nil && state.remoteMode == .compact
    }

    private var showsLocalCompactCard: Bool {
        remoteContext == nil && OhmAIFeatures.shared.isEnabled && state.isPresented && state.mode == .compact
            && !model.selectedSpaceIsLocked
    }

    private var showsCompactCard: Bool { showsRemoteCompactCard || showsLocalCompactCard }

    var body: some View {
        GeometryReader { proxy in
            let clearsComposer = isAskDrawerVisible || (model.isShowingAskSurface && proxy.size.width < 1100)
            ZStack(alignment: .bottomTrailing) {
                Color.clear
                if showsCompactCard {
                    let activeRemote = showsRemoteCompactCard ? remoteContext : nil
                    OrbitDeviceCompactPreviewCard(
                        controller: OhmDeviceController.shared,
                        activeDevice: state.activeDevice,
                        remote: activeRemote,
                        isVisible: showsCompactCard,
                        hasAgentLease: state.hasAgentLease,
                        pendingRequestedDeviceID: state.requestedDeviceID,
                        openError: state.openError,
                        onRetryOpen: {
                            state.open(deviceID: $0, mode: .compact, openedByAgent: state.hasAgentLease)
                        },
                        onExpand: {
                            withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring) {
                                if activeRemote != nil { state.remoteMode = .expanded } else { state.expand() }
                            }
                        },
                        onClose: {
                            withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring) {
                                if let activeRemote, let ask, let session = ask.liveSession,
                                    session.id == activeRemote.sessionID
                                {
                                    state.remoteMode = .expanded
                                    ask.dismiss(session)
                                } else {
                                    state.close()
                                }
                            }
                        }
                    )
                    .padding(.trailing, 14)
                    .padding(.bottom, clearsComposer ? 104 : 16)
                    .transition(reduceMotion ? .opacity : .orbitFluidPop(anchor: .bottomTrailing))
                }
            }
            .animation(reduceMotion ? nil : OrbitTokens.morphSpring, value: showsCompactCard)
        }
        .allowsHitTesting(showsCompactCard)
        .task(id: showsLocalCompactCard ? state.activeDevice?.id : nil) {
            if showsLocalCompactCard { await state.refreshAgentLease() }
        }
    }
}

/// Hosts the trailing Device Simulator dock outside `OrbitMacShellView.body` so closing it keeps
/// zero controllers, surface views, or timers allocated and never invalidates the shell.
/// Also owns starting and stopping any remote simulator session claimed by this window.
private struct OrbitDeviceDockHost: View {
    // MARK: - Static Variables

    private static let defaultDockWidth = 340.0
    private static let dockWidths: ClosedRange<Double> = 280...620

    // MARK: - Variables

    let model: BrowserRootModel
    let state: OrbitDeviceDockState
    let onSendScreenshotToAsk: (OhmDeviceScreenshotResult) async -> Bool

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.browserMacWindows) private var windows
    @AppStorage("ohm.deviceDock.width") private var storedWidth = defaultDockWidth
    @State private var liveWidth: Double?

    private var ask: AskSessionStore? { ohm?.intelligence?.ask }

    private var remoteSession: AskLiveSession? {
        guard OhmAIFeatures.shared.isEnabled, !model.selectedSpaceIsLocked,
            let ask, let session = ask.liveSession, session.opensInDevicePanel,
            ask.takeover.isShowing(session, in: model.windowID)
        else { return nil }
        return session
    }

    private var remoteContext: OrbitDeviceRemoteContext? {
        guard let ask, let session = remoteSession, let device = session.remoteDevice else { return nil }
        return OrbitDeviceRemoteContext(
            sessionID: session.id, controller: ask.takeover, device: device, hostName: session.hostName)
    }

    private var displayedWidth: CGFloat {
        let clamped = min(Self.dockWidths.upperBound, max(Self.dockWidths.lowerBound, storedWidth))
        return CGFloat(liveWidth ?? clamped)
    }

    private var showsRemoteDock: Bool { remoteContext != nil && state.remoteMode == .expanded }
    private var showsLocalDock: Bool {
        remoteContext == nil && OhmAIFeatures.shared.isEnabled && state.isPresented && state.mode == .expanded
            && !model.selectedSpaceIsLocked
    }
    private var showsExpandedDock: Bool { showsRemoteDock || showsLocalDock }

    var body: some View {
        HStack(spacing: 0) {
            if showsExpandedDock {
                let activeRemote = showsRemoteDock ? remoteContext : nil
                Divider()
                    .overlay { dockResizeSeam }
                    .zIndex(1)
                OrbitDeviceDockView(
                    controller: OhmDeviceController.shared,
                    activeDevice: Binding(get: { state.activeDevice }, set: { state.activeDevice = $0 }),
                    remote: activeRemote,
                    isVisible: showsExpandedDock,
                    pendingRequestedDeviceID: state.requestedDeviceID,
                    openError: state.openError,
                    onRetryOpen: {
                        state.open(deviceID: $0, mode: .expanded, openedByAgent: state.hasAgentLease)
                    },
                    onSendScreenshotToAsk: onSendScreenshotToAsk,
                    onAgentLeaseChange: { state.hasAgentLease = $0 },
                    onCollapse: {
                        withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring) {
                            if activeRemote != nil { state.remoteMode = .compact } else { state.collapse() }
                        }
                    },
                    onClose: {
                        withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring) {
                            if let activeRemote {
                                closeRemoteSession(id: activeRemote.sessionID)
                            } else {
                                state.close()
                            }
                        }
                    }
                )
                .frame(width: displayedWidth)
            }
        }
        .task(id: remoteSession?.id) {
            guard let ask, let session = remoteSession else { return }
            state.remoteMode = .expanded
            ask.takeover.start(session)
        }
        .onReceive(NotificationCenter.default.publisher(for: .orbitDeviceDockToggle)) { note in
            guard OhmAIFeatures.shared.isEnabled, matchesWindow(note.object as? UUID), !model.selectedSpaceIsLocked
            else { return }
            withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring) {
                if let remoteSession {
                    if state.remoteMode == .compact {
                        state.remoteMode = .expanded
                    } else {
                        closeRemoteSession(id: remoteSession.id)
                    }
                    return
                }
                if !state.isPresented {
                    state.open(deviceID: nil, mode: .expanded)
                } else if state.mode == .compact {
                    state.expand()
                } else {
                    state.close()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .orbitDeviceDockOpen)) { note in
            guard OhmAIFeatures.shared.isEnabled, matchesWindow(note.userInfo?["windowID"] as? UUID),
                !model.selectedSpaceIsLocked
            else { return }
            let deviceID = (note.object as? String) ?? (note.userInfo?["deviceID"] as? String)
            let targetMode: OrbitDeviceDockState.Mode =
                state.isPresented && state.mode == .expanded ? .expanded : .compact
            withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring) {
                state.open(deviceID: deviceID, mode: targetMode, openedByAgent: true)
            }
        }
        .onChange(of: state.activeDevice?.id) { _, id in
            if id != nil { state.openError = nil }
        }
        .onChange(of: model.selectedSpaceIsLocked) { _, isLocked in
            if isLocked { closeDockAndRemote() }
        }
        .onChange(of: OhmAIFeatures.shared.isEnabled) { _, enabled in
            if !enabled { closeDockAndRemote() }
        }
        .onDisappear {
            if let remoteSession { closeRemoteSession(id: remoteSession.id) }
            state.close()
        }
    }

    // MARK: - Actions

    private func closeDockAndRemote() {
        if let ask, let session = ask.liveSession, session.opensInDevicePanel,
            ask.takeover.isShowing(session, in: model.windowID)
        {
            closeRemoteSession(id: session.id)
        }
        if state.isPresented { state.close() }
    }

    private func closeRemoteSession(id: UUID) {
        state.remoteMode = .expanded
        if let ask, let session = ask.liveSession, session.id == id {
            ask.dismiss(session)
        }
    }

    private var dockResizeSeam: OrbitResizeSeam {
        let range = CGFloat(Self.dockWidths.lowerBound)...CGFloat(Self.dockWidths.upperBound)
        let evalPanel: (CGFloat, CGFloat) -> OrbitResizePhysics.PanelEvaluation = { start, translation in
            OrbitResizePhysics.evaluatePanelWidth(
                start: start, translation: -translation, range: range, defaultWidth: Self.defaultDockWidth)
        }
        let makeEval: (OrbitResizePhysics.PanelEvaluation) -> OrbitResizeSeam.DragEvaluation = { panel in
            OrbitResizeSeam.DragEvaluation(
                panel: panel, accessibilityValue: "\(Int(panel.committedWidth.rounded())) points")
        }
        let clamped = min(Self.dockWidths.upperBound, max(Self.dockWidths.lowerBound, storedWidth))
        return OrbitResizeSeam(
            restingEvaluation: makeEval(evalPanel(CGFloat(clamped), 0)),
            minimumDistance: 1,
            adjustStep: 16,
            accessibilityLabel: String(localized: "Resize Device Simulator"),
            accessibilityIdentifier: "orbit-device-dock-seam",
            anchor: { CGFloat(min(Self.dockWidths.upperBound, max(Self.dockWidths.lowerBound, storedWidth))) },
            evaluate: { anchor, translation in makeEval(evalPanel(anchor, translation)) },
            onDragChanged: { anchor, translation in liveWidth = Double(evalPanel(anchor, translation).visualWidth) },
            onDragEnded: { anchor, translation, _, reduceMotion in
                let panel = evalPanel(anchor, translation)
                let commit = {
                    liveWidth = nil
                    if storedWidth != Double(panel.committedWidth) { storedWidth = Double(panel.committedWidth) }
                }
                if panel.zone == .minLimit || panel.zone == .maxLimit {
                    withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring, commit)
                } else {
                    commit()
                }
            },
            onDragCancelled: { reduceMotion in
                guard liveWidth != nil else { return }
                withAnimation(reduceMotion ? nil : OrbitTokens.morphSpring) { liveWidth = nil }
            },
            onAdjust: { delta in
                let next = min(Self.dockWidths.upperBound, max(Self.dockWidths.lowerBound, storedWidth + Double(delta)))
                if storedWidth != next { storedWidth = next }
            },
            onDoubleClick: {
                liveWidth = nil
                storedWidth = Self.defaultDockWidth
            }
        )
    }

    private func matchesWindow(_ targetWindowID: UUID?) -> Bool {
        if let targetWindowID { return targetWindowID == model.windowID }
        if model.isWindowFocused { return true }
        guard let windows, let fallback = windows.activeBrowserWindow ?? NSApp.mainWindow else { return false }
        return windows.browserWindowID(of: fallback) == model.windowID
    }
}

private struct OrbitSeparateStripHost: View {
    let model: BrowserRootModel
    let layout: BrowserTabLayout
    let usesToolbar: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if OrbitTopbarView.showsSeparateStrip(in: model, layout: layout) {
            let scheme =
                OrbitToolbarAccentBackground.accent(in: model, enabled: usesToolbar && layout.inline)?.toolbarScheme
                ?? colorScheme
            VStack(spacing: 0) {
                OrbitTopbarView(model: model, compact: false)
                Divider()
            }
            .environment(\.colorScheme, scheme)
        }
    }
}

/// Draws the titlebar for the page's color, and reads that color again once a page redraws for another appearance.
private struct OrbitToolbarAccentTitlebar: View {
    // MARK: - Types

    private struct ShownPage: Equatable {
        let id: UUID?
        let scheme: ColorScheme
    }

    // MARK: - Variables

    let model: BrowserRootModel
    let enabled: Bool
    @Environment(\.colorScheme) private var colorScheme

    // MARK: - Body

    var body: some View {
        TitlebarAppearance(scheme: OrbitToolbarAccentBackground.accent(in: model, enabled: enabled)?.toolbarScheme)
            .onChange(of: colorScheme) { forgetTopColors() }
            .task(id: ShownPage(id: model.pages.activePage?.corePage.id, scheme: colorScheme)) { readTopColor() }
    }

    // MARK: - Actions

    /// Lets the titlebar follow the window until each page's color is read in the new appearance.
    private func forgetTopColors() {
        for page in model.pages.livePages where page.hasSampledTop {
            // The site's remembered color is the old appearance's too, so it goes from the page again.
            page.topColor.committed()
            page.sampledTopColor = nil
            page.hasSampledTop = false
        }
    }

    /// A page behind another can't be read until it is shown. One with a theme color needs no reading.
    private func readTopColor() {
        guard let page = model.pages.activePage, page.hasPaintedContent, !page.hasSampledTop, page.themeColor == nil
        else { return }
        page.topColor.settled()
    }
}

private struct OrbitToolbarAccentBackground: View {
    let model: BrowserRootModel
    let enabled: Bool
    let reduceMotion: Bool

    static func accent(in model: BrowserRootModel, enabled: Bool) -> BrowserTabIconAccent? {
        guard enabled, !model.selectedSpaceIsLocked, !model.browser.isPrivateBrowsing,
            model.browser.shownTab?.surface.showsPage == true
        else { return nil }
        return model.pages.activePage?.toolbarAccent
    }

    var body: some View {
        let accent = Self.accent(in: model, enabled: enabled)
        (accent.map { Color(red: $0.red, green: $0.green, blue: $0.blue) } ?? .clear)
            .ignoresSafeArea(.container, edges: .top)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: accent)
    }
}

/// Shows the window's controls when fullscreen reveals them over the sidebar,
/// subscribing to `NSWindow.didUpdateNotification` only while fullscreen is active.
private struct WindowButtonsOverlapObserver: ViewModifier {
    let windowID: UUID
    let isActive: Bool
    let overlap: (NSWindow) -> Bool
    let onChange: (Bool) -> Void

    @State private var observer: (any NSObjectProtocol)?

    func body(content: Content) -> some View {
        content
            .onChange(of: isActive, initial: true) { _, active in
                stop()
                guard active else { return }
                let target = NSApp.windows.first { ($0 as? BrowserMacWindow)?.windowID == windowID }
                if let target { onChange(overlap(target)) }
                observer = NotificationCenter.default.addObserver(
                    forName: NSWindow.didUpdateNotification, object: target, queue: .main
                ) { [weak target] _ in
                    MainActor.assumeIsolated {
                        guard let window = target else { return }
                        onChange(overlap(window))
                    }
                }
            }
            .onDisappear(perform: stop)
    }

    private func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }
}

/// Isolated sidebar footer so download progress, paired Mac reachability, update
/// indicators, and Space deletion counts never invalidate `OrbitMacShellView.body`.
private struct OrbitSidebarFooterView: View {
    let model: BrowserRootModel
    let ohm: OhmIntelligenceHost?
    let softwareUpdates: BrowserSoftwareUpdateService?
    let agentBeads: OrbitAgentBeadsController
    let canShowAskDrawer: Bool
    let reduceMotion: Bool
    let settings: () -> Void

    private var hasMultipleVisibleSpaces: Bool {
        model.browser.spaceModels.count { !model.browser.isDeleting($0.id) } > 1
    }

    var body: some View {
        let downloads = OrbitDownloadsButton(model: model, arrowEdge: .top, alwaysShown: true)
        let showsUpdate = softwareUpdates?.showsIndicator == true
        let isSpaceLocked = model.browser.shownSpace.map(model.spaceAccess.isLocked) ?? false
        let showsViewScreen =
            !model.browser.isPrivateBrowsing && !isSpaceLocked
            && (ohm?.intelligence?.deviceLink.pairedMacs.contains(where: \.isReachable) == true)
        let activity = OrbitAgentBeadsButton(
            ohm: ohm, controller: agentBeads, currentSpaceID: model.browser.shownSpace?.id,
            arrowEdge: .top)
        let showsActivity = canShowAskDrawer && activity.isShown
        return OrbitChromeLayout(spacing: 8) {
            if !isSpaceLocked || showsUpdate {
                HStack(spacing: 2) {
                    if showsUpdate {
                        OrbitSoftwareUpdateButton(arrowEdge: .top)
                            .buttonStyle(BrowserFieldButtonStyle.titlebar)
                            .modifier(OrbitTabStripSurface(isShown: true, isInteractive: true))
                            .transition(OhmMotion.inPlaceTransition)
                    }
                    if showsViewScreen {
                        OrbitViewScreensButton()
                            .menuStyle(.button)
                            .buttonStyle(BrowserFieldButtonStyle.titlebar)
                            .modifier(OrbitTabStripSurface(isShown: true, isInteractive: true))
                            .transition(OhmMotion.inPlaceTransition)
                    }
                    if !isSpaceLocked {
                        downloads
                        Button(
                            String(localized: "History"), systemImage: "clock.arrow.circlepath",
                            action: model.chrome.showHistory
                        )
                        .help(String(localized: "History"))
                    }
                }
                .animation(OhmMotion.resolved(OhmMotion.micro, reduceMotion: reduceMotion), value: showsUpdate)
                .animation(OhmMotion.resolved(OhmMotion.micro, reduceMotion: reduceMotion), value: showsViewScreen)
                .layoutValue(key: OrbitChromeSlot.self, value: .leading)
            }
            if hasMultipleVisibleSpaces {
                SidebarSpaceIndicators(model: model)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .clipShape(.capsule)
                    .modifier(SidebarSpaceCapsuleSurface())
                    .layoutValue(key: OrbitChromeSlot.self, value: .center)
            }
            HStack(spacing: 4) {
                if showsActivity { activity.buttonStyle(BrowserFieldButtonStyle.titlebar) }
                Button(String(localized: "Settings"), systemImage: "gearshape", action: settings)
                    .help(String(localized: "Settings")).disabled(isSpaceLocked)
            }
            .layoutValue(key: OrbitChromeSlot.self, value: .trailing)
        }
        .labelStyle(.iconOnly).buttonStyle(BrowserFieldButtonStyle.titlebar)
        .padding(8)
    }
}

/// Carries a Start Page's ground on under the toolbar, which has none of its own.
private struct OrbitStartPageToolbarBackground: View {
    let model: BrowserRootModel

    var body: some View {
        let cards = model.browser.shownCards
        let showsStartPage = cards.count == 1 ? cards[0].isStartPage : cards.isEmpty
        if showsStartPage, !model.selectedSpaceIsLocked {
            OrbitStartPageGround().ignoresSafeArea(.container, edges: .top)
        }
    }
}

// MARK: - Detail Frame

/// Where the page's pane is in the shell. It changes with every frame a sidebar moves in, and only what reads it is
/// made again.
@Observable
@MainActor
final class OrbitShellDetail {
    var frame = CGRect(x: 0, y: 0, width: 800, height: 600)
    var address: CGRect?
    @ObservationIgnored var paneWidth: CGFloat = 0
}

private struct OrbitShellSettling: Equatable {
    let width: CGFloat
    let alignment: Alignment
}

/// Lays its content out for the size it has, and never on the way to it. AppKit resizes a pane in an animation of its
/// own, and every size on the way would start another for all that is inside.
private struct OrbitShellPane: ViewModifier {
    let detail: OrbitShellDetail
    let settling: OrbitShellSettling?
    let onSettled: @MainActor () -> Void

    func body(content: Content) -> some View {
        GeometryReader { proxy in
            content
                .frame(
                    minWidth: settling?.width, idealWidth: settling?.width,
                    maxWidth: settling?.width ?? .infinity, maxHeight: .infinity
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: settling?.alignment ?? .center)
                .clipped()
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.width
                } action: { width in
                    detail.paneWidth = width
                    if let target = settling?.width, abs(width - target) < 1 { onSettled() }
                }
                .transaction(value: proxy.size) { $0.animation = nil }
        }
    }
}

// MARK: - Ask Side Anchor

@MainActor
private final class OrbitShellDrawerAnchor {
    weak var view: NSView?
}

private struct OrbitShellDrawerAnchorView: NSViewRepresentable {
    var hidesDivider = false
    var opensOnHover = true
    /// The width the person gave the pane, which it goes back to once there is room.
    var width: Double? = nil
    var onHide: @MainActor () -> Void = {}
    /// Hears the width the person drags the pane to.
    var onResize: (@MainActor (Double) -> Void)? = nil
    let onAttach: @MainActor (NSView) -> Void

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.hidesDivider = hidesDivider
        view.opensOnHover = opensOnHover
        view.wantedWidth = width
        view.onHide = onHide
        view.onResize = onResize
        onAttach(view)
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        nsView.hidesDivider = hidesDivider
        nsView.opensOnHover = opensOnHover
        nsView.wantedWidth = width
        nsView.onHide = onHide
        nsView.onResize = onResize
        onAttach(nsView)
        nsView.attachSplitObserver()
    }

    @MainActor
    final class AnchorView: NSView {
        /// Whether the split draws no line beside this pane. It can still be dragged there.
        var hidesDivider = false { didSet { if hidesDivider != oldValue { dressDivider() } } }
        /// Whether AppKit opens this pane for a pointer that rests at the window's edge, as it does from macOS 27.
        /// SwiftUI takes that for the person opening it, and it stays.
        var opensOnHover = true { didSet { if opensOnHover != oldValue { loadSpring() } } }
        var onHide: @MainActor () -> Void = {}
        var onResize: (@MainActor (Double) -> Void)? {
            didSet { attachSplitObserver() }
        }
        private weak var observedSplit: NSSplitView?
        var wantedWidth: Double?
        private var pendingWidth: Double?
        /// The width last asked for and the room there was, so that one the window has no room for isn't asked again.
        private var asked: (width: Double, room: CGFloat)?
        private var commitTask: Task<Void, Never>?

        deinit {
            commitTask?.cancel()
            NotificationCenter.default.removeObserver(self)
        }

        override func viewDidHide() {
            super.viewDidHide()
            flushPendingWidth()
            onHide()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            attachSplitObserver()
        }

        override func viewDidEndLiveResize() {
            super.viewDidEndLiveResize()
            scheduleCommit()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { flushPendingWidth() }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attachSplitObserver()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func attachSplitObserver() {
            let split = onResize == nil ? nil : enclosingSplitView()
            guard split !== observedSplit else { return }
            if let observedSplit {
                NotificationCenter.default.removeObserver(
                    self, name: NSSplitView.didResizeSubviewsNotification, object: observedSplit)
            }
            observedSplit = split
            if let split {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(splitDidResize),
                    name: NSSplitView.didResizeSubviewsNotification, object: split)
            }
            dressDivider()
            if !opensOnHover { loadSpring() }
        }

        private func loadSpring() {
            guard let split = observedSplit, let items = (split.delegate as? NSSplitViewController)?.splitViewItems,
                let index = split.arrangedSubviews.firstIndex(where: { isDescendant(of: $0) }),
                items.indices.contains(index), items[index].isSpringLoaded != opensOnHover
            else { return }
            items[index].isSpringLoaded = opensOnHover
        }

        /// AppKit draws the line in a view of its own, and hides that itself with the pane.
        private func dressDivider() {
            guard let split = observedSplit else { return }
            let alpha: CGFloat = hidesDivider ? 0 : 1
            for line in split.subviews
            where line.frame.width <= 1 && !split.arrangedSubviews.contains(line) && line.alphaValue != alpha {
                line.alphaValue = alpha
            }
        }

        private func enclosingSplitView() -> NSSplitView? {
            var current = superview
            while let view = current {
                if let split = view as? NSSplitView { return split }
                current = view.superview
            }
            return nil
        }

        /// The pane while it is open, with where it is in the split.
        private var openPane: (split: NSSplitView, pane: NSView, index: Int)? {
            guard let split = observedSplit,
                let index = split.arrangedSubviews.firstIndex(where: { isDescendant(of: $0) }),
                !split.arrangedSubviews[index].isHidden
            else { return nil }
            if let items = (split.delegate as? NSSplitViewController)?.splitViewItems,
                items.indices.contains(index), items[index].isCollapsed
            {
                return nil
            }
            return (split, split.arrangedSubviews[index], index)
        }

        @objc private func splitDidResize() {
            dressDivider()
            guard onResize != nil, let window, !window.inLiveResize, let (_, pane, _) = openPane else { return }
            // A button that opens or closes the pane acts once the mouse is up, so only a drag has it down.
            if NSEvent.pressedMouseButtons & 1 != 0, pane.frame.width > 0 {
                pendingWidth = Double(pane.frame.width)
            }
            scheduleCommit()
        }

        /// Gives the pane its own width back after a small window squeezed it.
        private func takeWantedWidth() {
            guard let wantedWidth, let window, !window.inLiveResize, let (split, pane, index) = openPane,
                abs(Double(pane.frame.width) - wantedWidth) >= 1,
                asked?.width != wantedWidth || asked?.room != split.bounds.width
            else { return }
            asked = (wantedWidth, split.bounds.width)
            guard split.arrangedSubviews.count > 1 else { return }
            if index == 0 {
                split.setPosition(wantedWidth, ofDividerAt: 0)
            } else if index == split.arrangedSubviews.count - 1 {
                split.setPosition(split.bounds.width - wantedWidth, ofDividerAt: index - 1)
            }
        }

        private func scheduleCommit() {
            commitTask?.cancel()
            commitTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, let self else { return }
                if (NSEvent.pressedMouseButtons & 1) != 0 {
                    self.scheduleCommit()
                    return
                }
                self.flushPendingWidth()
            }
        }

        private func flushPendingWidth() {
            commitTask?.cancel()
            commitTask = nil
            guard let width = pendingWidth else { return takeWantedWidth() }
            pendingWidth = nil
            wantedWidth = width
            asked = nil
            onResize?(width)
        }
    }
}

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

/// Beside a vertical sidebar, or Ask's in that layout, the page is a card on the ground they share.
private struct SidebarPageCard: ViewModifier {
    static let margin: CGFloat = 8
    /// The light sidebar's own tone, gray enough for the selected tab's white pill to stand out on it.
    static let lightGround = Color(white: 0.933)

    /// The room around the card, or nil for a page that has the whole window.
    let insets: EdgeInsets?
    /// Whether several pages share the card, with the ground between them.
    let isSplit: Bool
    let animation: Animation?
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let hasInsets = insets != nil
        let shape = RoundedRectangle(cornerRadius: hasInsets ? 10 : 0, style: .continuous)
        content
            .clipShape(shape)
            .background {
                if hasInsets {
                    shape
                        .fill(Color(nsColor: .windowBackgroundColor))
                        .shadow(color: OrbitTokens.webCardShadow(for: colorScheme), radius: 4, y: 1)
                        .overlay { if isSplit { OrbitWindowGround().clipShape(shape) } }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .animation(animation, value: hasInsets)
            .padding(insets ?? EdgeInsets())
            .transaction(value: insets) { $0.animation = nil }
    }
}

/// The sidebar's quieter words and symbols, the same in its place and over the page. The system's own are under 4.5 to 1
/// in the light, on any ground.
private struct SidebarInk: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let isLight = colorScheme == .light
        content
            .foregroundStyle(
                .primary,
                isLight ? AnyShapeStyle(Color.primary.opacity(0.65)) : AnyShapeStyle(.secondary),
                isLight ? AnyShapeStyle(Color.primary.opacity(0.45)) : AnyShapeStyle(.tertiary)
            )
            // Three styles would otherwise color a symbol's layers apart.
            .symbolRenderingMode(.monochrome)
    }
}

extension NSWindow {
    /// The close, minimize and zoom buttons, those the window has.
    fileprivate var windowButtons: [NSButton] {
        [ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { standardWindowButton($0) }
    }
}

/// Lowers the window's buttons by `distance` while it is in a window, so that they stay centered in a row that floats
/// that far from the window's top edge. AppKit places them anew with each size and toolbar of the window.
private struct WindowButtonsDrop: NSViewRepresentable {
    let distance: CGFloat

    func makeNSView(context: Context) -> DropView { DropView() }
    func updateNSView(_ view: DropView, context: Context) { view.distance = distance }
    static func dismantleNSView(_ view: DropView, coordinator: ()) { view.distance = 0 }

    final class DropView: NSView {
        var distance: CGFloat = 0 { didSet { if distance != oldValue { lower() } } }
        /// Where AppKit last put the buttons, and where they went from there.
        private var place: (own: CGFloat, lowered: CGFloat)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSView.frameDidChangeNotification, object: nil)
            for button in window?.windowButtons ?? [] {
                button.postsFrameChangedNotifications = true
                center.addObserver(
                    self, selector: #selector(buttonMoved), name: NSView.frameDidChangeNotification, object: button)
            }
            lower()
        }

        /// AppKit places the buttons one after another, and the last can still be on its way.
        @objc private func buttonMoved(_ note: Notification) {
            lower()
            Task { lower() }
        }

        private func lower() {
            let buttons = window?.windowButtons ?? []
            guard let close = buttons.first, let bar = close.superview else { return }
            let y = close.frame.minY
            let own = place.flatMap { $0.lowered == y ? $0.own : nil } ?? y
            let lowered = own + (bar.isFlipped ? distance : -distance)
            place = (own, lowered)
            for button in buttons where button.frame.minY != lowered {
                button.setFrameOrigin(NSPoint(x: button.frame.minX, y: lowered))
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if window != nil, newWindow !== window { distance = 0 }
            super.viewWillMove(toWindow: newWindow)
        }
    }
}

/// Where a hidden pane is while the pointer can bring it over the page.
private enum EdgePeek {
    case away
    /// Over the page until the pointer leaves it.
    case shown
    /// Over the pane that opens in its place, until that one is there.
    case pinning
}

/// Floats a hidden pane over the page once the pointer rests at its edge of the window.
private struct EdgePeekHost<Panel: View>: View {
    // MARK: - Static Variables

    /// How near the edge the pointer comes for the pane.
    private static var edgeWidth: CGFloat { 8 }

    // MARK: - Variables

    let edge: HorizontalEdge
    @Binding var peek: EdgePeek
    let isAvailable: Bool
    let width: CGFloat
    /// How much of the edge, from the top, brings nothing.
    var topInset: CGFloat = 0
    let paletteController: OrbitCommandPaletteController
    /// What the panel lies on in the light.
    var lightGround = Color(nsColor: .controlBackgroundColor)
    /// Whether a click outside the panel, at a point in the window, puts it away at once.
    var closesOnClick: (NSPoint) -> Bool = { _ in false }
    /// Keeps the panel mounted (hidden and non-interactive) while available so the first peek does not hitch.
    var keepsMounted = false
    /// Called when the pointer enters the trigger edge so content can prefetch before the dwell ends.
    var onApproach: () -> Void = {}
    /// The pane's rows, given how far the panel is from the window's edges.
    @ViewBuilder let panel: (CGFloat) -> Panel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    /// How much solid ground lies on the material, which alone turns gray over a page of the other appearance.
    private var groundOpacity: Double { reduceTransparency ? 1 : 0.92 }
    private var canShow: Bool { isAvailable && !paletteController.isPresented }
    private var alignment: Alignment { edge == .leading ? .topLeading : .topTrailing }

    // MARK: - Body

    var body: some View {
        let isShown = peek == .shown
        let isMounted = peek != .away || (keepsMounted && isAvailable)
        let margin = isShown ? SidebarPageCard.margin : 0
        let shape = RoundedRectangle(cornerRadius: isShown ? 16 : 0, style: .continuous)
        let ground = colorScheme == .light ? lightGround : Color(nsColor: .controlBackgroundColor)
        let hideOffset =
            peek == .away && !reduceMotion
            ? (edge == .leading ? -(width + 2 * SidebarPageCard.margin) : width + 2 * SidebarPageCard.margin)
            : 0
        ZStack(alignment: alignment) {
            if isMounted {
                // It goes to the pane's own place as that one opens, and fades once nothing moves between them.
                VStack(spacing: 0) { panel(margin) }
                    .modifier(SidebarInk())
                    .frame(width: width)
                    .frame(maxHeight: .infinity)
                    .clipShape(shape)
                    .background {
                        // The controls are glass, so what they lie on isn't.
                        OrbitVisualEffectRepresentable(material: .popover, blendingMode: .withinWindow)
                            .overlay { ground.opacity(groundOpacity) }
                            .clipShape(shape)
                            .orbitElevation(.popover)
                    }
                    .orbitHairlineRim(in: shape)
                    .padding(margin)
                    .offset(x: hideOffset)
                    .allowsHitTesting(peek != .away)
                    .accessibilityHidden(peek == .away)
                    .animation(
                        OhmMotion.resolved(
                            peek == .pinning ? OhmMotion.hoverFade.delay(0.25) : OhmMotion.hoverFade,
                            reduceMotion: reduceMotion
                        )
                    ) { $0.opacity(isShown ? 1 : 0) }
                    .transition(
                        reduceMotion
                            ? .opacity : .move(edge: edge == .leading ? .leading : .trailing).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
        .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: peek)
        .background(alignment: alignment) {
            if canShow {
                EdgePeekPointerArea(
                    isShown: isShown,
                    // A page's scroll bar is at its trailing edge, and a pointer on its way there is moving.
                    waitsForStillness: edge == .trailing, closesOnClick: closesOnClick, onApproach: onApproach
                ) { peek = $0 ? .shown : .away }
                .frame(width: isShown ? width + 2 * SidebarPageCard.margin : Self.edgeWidth)
                .padding(.top, isShown ? 0 : topInset)
                .transaction { $0.animation = nil }
            }
        }
        .onChange(of: canShow) { _, canShow in
            if !canShow, peek == .shown { peek = .away }
        }
        .task(id: peek) {
            guard peek == .pinning else { return }
            // AppKit moves the split in its own time and doesn't say when it is done.
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { peek = .away }
        }
    }
}

/// Follows the pointer at the edge, or over the pane once it shows, and takes no clicks itself.
private struct EdgePeekPointerArea: NSViewRepresentable {
    let isShown: Bool
    let waitsForStillness: Bool
    let closesOnClick: (NSPoint) -> Bool
    var onApproach: () -> Void = {}
    let show: (Bool) -> Void

    func makeNSView(context: Context) -> AreaView { AreaView() }
    func updateNSView(_ view: AreaView, context: Context) {
        view.isShown = isShown
        view.waitsForStillness = waitsForStillness
        view.closesOnClick = closesOnClick
        view.onApproach = onApproach
        view.show = show
    }
    static func dismantleNSView(_ view: AreaView, coordinator: ()) {
        view.wait?.cancel()
        view.stop()
    }

    final class AreaView: OrbitEventMonitorView {
        /// How long the pointer rests at the edge first, so that one passing by brings nothing.
        private static let dwell = Duration.milliseconds(120)
        /// How long the pane waits for a pointer that left it to come back.
        private static let grace = Duration.milliseconds(250)

        /// The pane watches for itself while it shows. A pointer that leaves while a popover has the keyboard isn't
        /// heard of.
        var isShown = false { didSet { if isShown, !oldValue { follow() } } }
        var waitsForStillness = false
        var closesOnClick: (NSPoint) -> Bool = { _ in false }
        var onApproach: () -> Void = {}
        var show: (Bool) -> Void = { _ in }
        private(set) var wait: Task<Void, Never>?

        private var hasPointer: Bool {
            guard let window, window.isKeyWindow else { return false }
            return bounds.contains(convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil))
        }

        override var events: NSEvent.EventTypeMask { [.leftMouseDown, .rightMouseDown] }

        /// Whether the pane is still needed: for a menu, a popover, a sheet, a drag, or the keyboard in its text.
        private var isInUse: Bool {
            guard let window else { return false }
            if NSEvent.pressedMouseButtons != 0 || RunLoop.main.currentMode == .eventTracking { return true }
            if window.attachedSheet != nil { return true }
            if let text = window.firstResponder as? NSTextView,
                bounds.contains(convert(text.visibleRect, from: text))
            {
                return true
            }
            let frame = window.convertToScreen(convert(bounds, to: nil))
            return window.childWindows?.contains { $0.isVisible && $0.frame.intersects(frame) } == true
        }

        override func handle(_ event: NSEvent) -> Bool {
            let point = event.locationInWindow
            if isShown, let window, event.window === window, window.contentLayoutRect.contains(point),
                !bounds.contains(convert(point, from: nil)), closesOnClick(point)
            {
                wait?.cancel()
                show(false)
            }
            return false
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
            var options: NSTrackingArea.Options = [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect]
            if hasPointer { options.insert(.assumeInside) }
            addTrackingArea(NSTrackingArea(rect: .zero, options: options, owner: self))
        }

        override func mouseEntered(with event: NSEvent) { follow() }
        override func mouseExited(with event: NSEvent) { follow() }

        private func follow() {
            wait?.cancel()
            let shows = !isShown
            guard !shows || hasPointer else { return }
            if shows { onApproach() }
            wait = Task { [weak self] in
                repeat {
                    let place = NSEvent.mouseLocation
                    try? await Task.sleep(for: shows ? Self.dwell : Self.grace)
                    guard !Task.isCancelled else { return }
                    guard let self else { return }
                    if shows, !waitsForStillness || isInUse || NSEvent.mouseLocation == place { break }
                } while self?.isInUse == true || self?.hasPointer == true
                guard let self, !shows || (hasPointer && !isInUse) else { return }
                show(shows)
            }
        }
    }
}

/// A web address or chat title between fixed groups. Narrow panes give up centering before clipping a control.
struct OrbitPageToolbar<Title: View, Actions: View>: View {
    // MARK: - Variables

    let navigation: OrbitPageNavigation
    var palette: OrbitCommandPaletteController?
    @ViewBuilder let title: () -> Title
    @ViewBuilder let actions: () -> Actions

    // MARK: - Body

    var body: some View {
        let height = OrbitSidebarMetrics.rowHeight
        OrbitChromeLayout(spacing: 6, preferredWidth: 560) {
            navigation.layoutValue(key: OrbitChromeSlot.self, value: .leading)
            title()
                .frame(maxWidth: .infinity).frame(height: height)
                .clipShape(.capsule).orbitGlassSurface(in: Capsule())
                .modifier(OrbitAddressVisibility(palette: palette))
                .layoutValue(key: OrbitChromeSlot.self, value: .center)
            HStack(spacing: 0) { actions() }
                .orbitGlassSurface(in: Capsule())
                .layoutValue(key: OrbitChromeSlot.self, value: .trailing)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(BrowserFieldButtonStyle(symbolSize: 15, size: CGSize(width: height, height: height)))
        .padding(.horizontal, 8).frame(height: OrbitTokens.titlebarHeight)
    }
}

private enum OrbitChromeSlot: LayoutValueKey {
    case leading
    case center
    case trailing
    static let defaultValue: Self = .center
}

/// Keeps the center capsule centered when room allows, and clamps it cleanly between leading and trailing
/// controls at narrow widths so nothing overlaps or crowds.
private struct OrbitChromeLayout: Layout {
    var spacing: CGFloat = 8
    var preferredWidth: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let leading = size(of: .leading, in: subviews)
        let trailing = size(of: .trailing, in: subviews)
        let center = size(of: .center, in: subviews)
        let height = max(leading.height, max(trailing.height, center.height))
        let count = [leading, center, trailing].count { $0.width > 0 }
        let naturalWidth = leading.width + center.width + trailing.width + CGFloat(max(0, count - 1)) * spacing
        return CGSize(width: proposal.width ?? naturalWidth, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let leadingSize = size(of: .leading, in: subviews)
        // Reserve room for the address when the actions can collapse into their menu.
        let proposal: ProposedViewSize =
            preferredWidth == nil
            ? .unspecified
            : ProposedViewSize(
                width: max(
                    OrbitSidebarMetrics.rowHeight,
                    bounds.width - leadingSize.width - 2 * spacing - OrbitPageNavigation.minimumAddressWidth),
                height: bounds.height)
        let trailingSize = subviews.first { $0[OrbitChromeSlot.self] == .trailing }?.sizeThatFits(proposal) ?? .zero
        let leadingWidth = leadingSize.width > 0 ? leadingSize.width + spacing : 0
        let trailingWidth = trailingSize.width > 0 ? trailingSize.width + spacing : 0
        let minCenterX = bounds.minX + leadingWidth
        let maxCenterX = bounds.maxX - trailingWidth
        let available = max(0, maxCenterX - minCenterX)

        for view in subviews {
            switch view[OrbitChromeSlot.self] {
            case .leading:
                view.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: .unspecified)
            case .trailing:
                view.place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: proposal)
            case .center:
                let ideal = view.sizeThatFits(.unspecified)
                let width = min(preferredWidth ?? ideal.width, available)
                let idealOrigin = bounds.midX - width / 2
                let clampedOrigin = max(minCenterX, min(idealOrigin, maxCenterX - width))
                view.place(
                    at: CGPoint(x: clampedOrigin + width / 2, y: bounds.midY), anchor: .center,
                    proposal: ProposedViewSize(width: width, height: ideal.height))
            }
        }
    }

    private func size(of slot: OrbitChromeSlot, in subviews: Subviews) -> CGSize {
        subviews.first { $0[OrbitChromeSlot.self] == slot }?.sizeThatFits(.unspecified) ?? .zero
    }
}

/// Glass capsule wrapping the vertical sidebar's Space dots on macOS 26+, with a subtle neutral fill on macOS 15.
private struct SidebarSpaceCapsuleSurface: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.orbitGlassSurface(in: .capsule)
        } else {
            content.background(OrbitTokens.hoverFill(for: colorScheme), in: .capsule)
        }
    }
}
