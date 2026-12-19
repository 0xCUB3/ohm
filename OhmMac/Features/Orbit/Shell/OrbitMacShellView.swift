import AppKit
import SwiftUI

/// Root macOS Orbit Browser shell:
/// - Full-bleed behind-window frosted desktop vibrancy (`OrbitWindowBackgroundView`)
/// - Signature `Topbar <-> Sidebar` spring morph (`OrbitTokens.morphSpring`) with
///   shared `matchedGeometryEffect` tab identity (`@Namespace private var orbitTabsNamespace`)
/// - Uniform `5 pt` frosted bezel framing `10.5 pt` concentric rounded WebView cards
/// - Native traffic lights aligned dead-center at `y = 20 pt` inside the `40 pt` band
/// - Unified `OrbitCommandPaletteOverlay` (Search + URL + Commands + inline Ask)
/// - Reader Focus Mode (`⌃⌘R` or `.orbitToggleReaderFocus`) and the held `⌃Tab` recent-tab switcher
struct OrbitMacShellView: View {
    let model: BrowserRootModel
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    let shortcuts: BrowserShortcutStore?

    @Environment(\.browserRootStylesWindow) private var stylesWindow
    @Environment(\.browserMacWindows) private var windows
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?

    @Namespace private var orbitTabsNamespace
    @AppStorage("orbit.mac.showsSidebar") private var showsSidebar = false
    @State private var showsAskDrawer = false
    /// Independent thread selection for the Companion Ask Drawer (never collides with the full Ask tab).
    @State private var drawerSelectedThreadID: UUID?
    /// Remembers the last drawer thread per web tab so closing a drawer auto-settles
    /// idle chats while reopening on the same tab brings that conversation right back.
    @State private var lastDrawerThreadByTabID: [UUID: UUID] = [:]
    @State private var paletteController = OrbitCommandPaletteController()
    @State private var selectionDot = OrbitSelectionDotController()
    @State private var agentBeads = OrbitAgentBeadsController()
    @State private var isFullScreen = false
    /// Calm reading layout: chrome and bezel hidden, the active web card centered.
    @State private var isReaderFocusMode = false
    @State private var quickSwitcher = OrbitQuickTabSwitcherController()

    private var canShowAskDrawer: Bool {
        !model.browser.isPrivateBrowsing
            && !model.selectedSpaceIsLocked
            && model.browser.shownTab?.nativeView != .ask
            && ohm != nil
    }

    private var isAskDrawerVisible: Bool {
        showsAskDrawer && canShowAskDrawer
    }

    /// Single derived source of truth for which thread is currently open in the Ask Drawer.
    private var activeDrawerThreadID: UUID? {
        isAskDrawerVisible ? drawerSelectedThreadID : nil
    }

    private var askDrawerAnimation: Animation? {
        guard !reduceMotion else { return nil }
        return isAskDrawerVisible ? OrbitTokens.sidebarOpenSpring : OrbitTokens.sidebarCloseSpring
    }

    private var sidebarOnRight: Bool {
        BrowserDeviceAppearanceStore.shared.sidebarOnRight
    }

    /// The sidebar as laid out right now: Reader Focus Mode hides it without forgetting it.
    private var showsSidebarChrome: Bool {
        showsSidebar && !isReaderFocusMode
    }

    /// The drawer as laid out right now: Reader Focus Mode tucks it away until you leave.
    private var showsAskDrawerCard: Bool {
        isAskDrawerVisible && !isReaderFocusMode
    }

    private var readerFocusAnimation: Animation? {
        reduceMotion ? nil : (isReaderFocusMode ? OrbitTokens.sidebarOpenSpring : OrbitTokens.sidebarCloseSpring)
    }

    private var isContentFullscreen: Bool {
        model.pages.activePage?.isContentFullscreen == true
    }

    private var morphAnimation: Animation? {
        guard !reduceMotion else { return nil }
        return showsSidebar ? OrbitTokens.sidebarOpenSpring : OrbitTokens.sidebarCloseSpring
    }

    var body: some View {
        ZStack {
            if isContentFullscreen, let fullscreenPage = model.pages.activePage {
                BrowserPlatformWebView(
                    page: fullscreenPage,
                    isPageActive: true,
                    focusRestorationGate: .suppressed
                )
                .environment(\.browserPagePresentationWindowID, model.pages.windowID)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
                .ignoresSafeArea()
            } else {
                standardShell
            }

            // Window focus tracking keeps page focus restoration and notices accurate.
            OrbitWindowFocusBridge(isFocused: model.isWindowFocusedBinding)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            // Align real native macOS traffic lights at x = 14, y = 20 inside the 40 pt header band.
            if stylesWindow {
                OrbitTrafficLightsHost(
                    alignToRightSidebar: showsSidebarChrome && sidebarOnRight,
                    sidebarWidth: OrbitTokens.sidebarWidth,
                    isVisible: !isContentFullscreen,
                    onFullScreenChanged: { fullScreen in
                        if isFullScreen != fullScreen { isFullScreen = fullScreen }
                    }
                )
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }

            // Quiet transient toast notice tucked in top-trailing of the page area.
            if let notice = model.chrome.notices.shown, !isContentFullscreen {
                OrbitNoticeToastView(notice: notice)
                    .padding(.top, (showsSidebarChrome ? OrbitTokens.bezel : OrbitTokens.topbarHeight) + 10)
                    .padding(
                        .trailing,
                        (showsSidebarChrome && sidebarOnRight ? OrbitTokens.sidebarWidth : OrbitTokens.bezel) + 10
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .allowsHitTesting(false)
                    .transition(
                        .orbitFluidPop(
                            anchor: .topTrailing, appearScale: 0.86, dismissScale: 0.80, appearBlur: 4, dismissBlur: 5)
                    )
                    .zIndex(50)
            }

            // Borderless-safe, window-clamped Agent status overlay (hidden on Ask full tab, private windows, locked Spaces).
            if !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked {
                OrbitAgentBeadsCardOverlay(
                    ohm: ohm,
                    controller: agentBeads,
                    showsSidebar: showsSidebarChrome,
                    sidebarOnRight: sidebarOnRight,
                    activeDrawerThreadID: activeDrawerThreadID,
                    currentSpaceID: model.browser.shownSpace?.id,
                    isAskDrawerVisible: showsAskDrawerCard,
                    isOnAskTab: model.browser.shownTab?.nativeView == .ask,
                    isPalettePresented: paletteController.isPresented,
                    onOpenInSplit: { threadID in openAskInDrawer(threadID: threadID) },
                    onOpenInTab: { threadID in openAskInTab(threadID: threadID) }
                )
                .zIndex(75)
            }

            // Held ⌃Tab recent-tab switcher (commits when Control is released).
            if quickSwitcher.isVisible, !isContentFullscreen {
                OrbitQuickTabSwitcherOverlay(model: model, controller: quickSwitcher)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(
                        .orbitFluidPop(
                            anchor: .center, appearScale: 0.92, dismissScale: 0.9, appearBlur: 4, dismissBlur: 5)
                    )
                    .zIndex(110)
            }

            // Minimal two-mode center Command Bar (`Search` | `Ask`).
            OrbitCommandPaletteOverlay(
                model: model,
                controller: paletteController,
                onOpenInTab: { threadID in openAskInTab(threadID: threadID) },
                onOpenInSplit: { threadID in openAskInDrawer(threadID: threadID) },
                onToggleSidebar: { toggleSidebarLayout() },
                onOpenSettings: { destination in openSettingsDestination(destination) }
            )
            .zIndex(100)
        }
        .environment(model)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: .top)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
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
            syncInitialColumnVisibility()
            agentBeads.onSelectThread = { threadID in
                handleStatusThreadClick(threadID: threadID)
            }
        }
        // Opening a thread in the drawer marks it read cleanly in the single Ask state machine.
        .onChange(of: activeDrawerThreadID) { _, newID in
            if let newID {
                ohm?.intelligence?.ask.markRead(newID)
            }
            if let newID, let tabID = model.browser.shownTab?.id, model.browser.shownTab?.nativeView != .ask {
                lastDrawerThreadByTabID[tabID] = newID
            }
        }
        // Switching to the full Ask tab closes the side drawer cleanly without settling.
        .onChange(of: model.browser.shownTab?.nativeView) { _, nativeView in
            if nativeView == .ask && showsAskDrawer {
                withAnimation(reduceMotion ? nil : OrbitTokens.sidebarCloseSpring) {
                    showsAskDrawer = false
                }
            }
        }
        // Sync ⌘S / menu-bar toggleSidebar (`chrome.columnVisibility`) with Orbit's spring morph.
        .onChange(of: model.chrome.columnVisibility) { _, visibility in
            if isReaderFocusMode { setReaderFocusMode(false) }
            let targetShowsSidebar = (visibility != .detailOnly)
            guard targetShowsSidebar != showsSidebar else { return }
            withAnimation(morphAnimation) {
                showsSidebar = targetShowsSidebar
            }
        }
        // Sync ⌘L / ⌘T / ⌘K / Ask menu commands (`chrome.commandPaletteMode`) -> `paletteController`.
        .onChange(of: model.chrome.commandPaletteMode) { _, mode in
            let canUseAsk = !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked && ohm != nil
            if let mode {
                switch mode {
                case .newTab:
                    paletteController.open(
                        mode: nil,
                        canUseAsk: canUseAsk,
                        opensInNewTab: true
                    )
                case .editLocation(let text):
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
            guard let request, paletteController.isPresented else { return }
            let canUseAsk = !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked && ohm != nil
            paletteController.attachesActivePage = request.attachPage
            paletteController.setMode(request.isAsk ? .ask : .search, canUseAsk: canUseAsk)
        }
        // Sync `paletteController` dismissal back to `chrome.dismissCommandPalette()`.
        .onChange(of: paletteController.isPresented) { _, isPresented in
            if isPresented {
                quickSwitcher.cancel()
                selectionDot.hideDotIfCollapsed()
                agentBeads.isCardPresented = false
            } else if model.chrome.isCommandPalettePresented {
                model.chrome.dismissCommandPalette()
            }
        }
        .onChange(of: model.browser.shownTab?.id) { _, _ in _ = selectionDot.promote() }
        .onChange(of: model.browser.shownSpace?.id) { _, _ in
            showsAskDrawer = false
            quickSwitcher.cancel()
        }
        .onChange(of: activePageBaseURL) { _, _ in _ = selectionDot.promote() }
        .onChange(of: canShowAskDrawer) { _, allowed in if !allowed { _ = selectionDot.promote() } }
        .onChange(of: model.selectedSpaceIsLocked) { _, _ in quickSwitcher.cancel() }
        .onChange(of: transientBrowsing.orphanedPeeks(in: model.browser), initial: true) {
            transientBrowsing.reconcilePeeks(in: model.browser)
        }
        .onChange(of: transientBrowsing.peekRequests, initial: true) {
            model.pages.retainPeekPages(for: transientBrowsing.peekRequests)
        }
    }

    // MARK: - Standard Shell (Topbar <-> Sidebar Spring Morph)

    private var standardShell: some View {
        ZStack(alignment: .topLeading) {
            // 1. Behind-window frosted desktop vibrancy sheet.
            OrbitWindowBackgroundView()

            // 2. Sidebar clipped in exact lockstep with the sliding WebView so ⌘S reveals & covers
            //    populated Sidebar content at 100% opacity with ZERO empty grey panel!
            HStack(spacing: 0) {
                if sidebarOnRight { Spacer(minLength: 0) }
                OrbitSidebarView(
                    model: model,
                    tabsNamespace: orbitTabsNamespace,
                    isFullScreen: isFullScreen,
                    sidebarOnRight: sidebarOnRight,
                    onToggleSidebar: toggleSidebarLayout,
                    onOpenCommandPalette: { openCommandPalette(mode: nil, opensInNewTab: true) },
                    agentBeads: agentBeads,
                    activeDrawerThreadID: activeDrawerThreadID
                )
                .opacity(showsSidebarChrome ? 1.0 : 0.50)
                .offset(x: showsSidebarChrome ? 0 : (sidebarOnRight ? 6 : -6))
                .frame(
                    width: showsSidebarChrome ? OrbitTokens.sidebarWidth : 0,
                    alignment: sidebarOnRight ? .trailing : .leading
                )
                .clipped()
                .allowsHitTesting(showsSidebarChrome && !paletteController.isPresented)
                .accessibilityHidden(!showsSidebarChrome)
                if !sidebarOnRight { Spacer(minLength: 0) }
            }

            // Split pages keep their widths when the inspector opens.
            let split = model.browser.shownCards.count > 1
            ZStack(alignment: .trailing) {
                ZStack {
                    OrbitWebContentSurface(
                        model: model,
                        transientBrowsing: transientBrowsing,
                        onOpenCommandPalette: { openCommandPalette(mode: nil, opensInNewTab: true) },
                        onOpenSettings: { destination in openSettingsDestination(destination) },
                        onDockAskToSidebar: { threadID in dockAskTabToSidebar(threadID: threadID) }
                    )
                    .environment(\.browserPagePresentationWindowID, model.pages.windowID)

                    // Quiet Aside-simple selection dot + bare caret card inside page bounds (0 bezel dependency).
                    if !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked {
                        OrbitSelectionDotOverlay(
                            controller: selectionDot,
                            ohm: ohm,
                            spaceID: model.browser.shownSpace?.id,
                            onOpenInSplit: { threadID in openAskInDrawer(threadID: threadID) }
                        )
                        .zIndex(20)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.trailing, showsAskDrawerCard && !split ? OrbitTokens.askDrawerWidth + OrbitTokens.bezel : 0)

                if showsAskDrawerCard {
                    OrbitAskDrawerCard(
                        boundThreadID: $drawerSelectedThreadID,
                        isPresented: isAskDrawerVisible,
                        isPalettePresented: paletteController.isPresented,
                        isSelectionDotExpanded: selectionDot.isExpanded,
                        onOpenSettings: { destination in openSettingsDestination(destination) },
                        onExpandToFullTab: { promoteDrawerToFullTab() },
                        onCloseDrawer: { closeAskDrawer() }
                    )
                    .padding(split ? 8 : 0)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(x: 10)))
                }
            }
            .frame(maxWidth: isReaderFocusMode ? Self.readerFocusMaxWidth : CGFloat.infinity)
            .padding(.top, isReaderFocusMode || !showsSidebar ? OrbitTokens.topbarHeight : OrbitTokens.bezel)
            .padding(.leading, webColumnLeadingInset)
            .padding(.trailing, webColumnTrailingInset)
            .padding(.bottom, isReaderFocusMode ? Self.readerFocusVerticalInset : OrbitTokens.bezel)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(!paletteController.isPresented)
            .animation(askDrawerAnimation, value: isAskDrawerVisible)

            // Reader Focus Mode's quiet way out, tucked into the empty top band.
            if isReaderFocusMode {
                OrbitReaderFocusExitPill { setReaderFocusMode(false) }
                    .frame(height: OrbitTokens.topbarHeight)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .allowsHitTesting(!paletteController.isPresented)
                    .transition(.opacity)
            }

            // Held ⌃Tab switcher, Reader Focus toggle, and its Escape (IME, sheets and modals keep their keys).
            OrbitShellKeyMonitor(
                isPalettePresented: paletteController.isPresented,
                isReaderFocusMode: isReaderFocusMode,
                isEscapeClaimed: selectionDot.isExpanded,
                allowsTabSwitcher: !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked,
                switcher: quickSwitcher,
                recentItems: { model.browser.recentTabItems() },
                onCommitRecent: { item in
                    guard model.browser.showRecentTab(item) else { return }
                    model.pages.select()
                },
                onToggleReaderFocus: { setReaderFocusMode(!isReaderFocusMode) },
                onToggleCommandBar: {
                    if paletteController.isPresented {
                        paletteController.dismiss()
                    } else {
                        openCommandPalette(mode: nil, opensInNewTab: false)
                    }
                },
                onOpenAskFullTab: {
                    openAskFullTab()
                },
                onToggleAskSidebar: {
                    toggleAskDrawer()
                }
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            // On-demand mouse-up selection probe (zero idle polling, zero AI on highlight).
            if !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked {
                OrbitSelectionDotMonitor(
                    isPalettePresented: paletteController.isPresented,
                    isDotExpanded: selectionDot.isExpanded,
                    onMouseUpInWebContent: { probeSelectionForDot() },
                    onEscape: { selectionDot.dismiss() }
                )
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }

            // 4. Topbar (`40 pt`) cleanly cross-fading when Sidebar is hidden.
            if !showsSidebar && !isReaderFocusMode {
                OrbitTopbarView(
                    model: model,
                    tabsNamespace: orbitTabsNamespace,
                    isFullScreen: isFullScreen,
                    onToggleSidebar: toggleSidebarLayout,
                    onOpenCommandPalette: { openCommandPalette(mode: nil, opensInNewTab: true) },
                    onOpenAskTab: { openAskFullTab() },
                    onToggleAskDrawer: { toggleAskDrawer() },
                    isAskDrawerVisible: showsAskDrawerCard,
                    agentBeads: agentBeads,
                    activeDrawerThreadID: activeDrawerThreadID
                )
                .allowsHitTesting(!paletteController.isPresented)
                .transition(.opacity)
            }
        }
        .animation(morphAnimation, value: showsSidebar)
        .animation(morphAnimation, value: sidebarOnRight)
        .animation(readerFocusAnimation, value: isReaderFocusMode)
    }

    // MARK: - Reader Focus Layout

    private static let readerFocusMaxWidth: CGFloat = 1120
    private static let readerFocusVerticalInset: CGFloat = 20

    private var webColumnLeadingInset: CGFloat {
        if isReaderFocusMode { return Self.readerFocusVerticalInset }
        return showsSidebar && !sidebarOnRight ? OrbitTokens.sidebarWidth : OrbitTokens.bezel
    }

    private var webColumnTrailingInset: CGFloat {
        if isReaderFocusMode { return Self.readerFocusVerticalInset }
        return showsSidebar && sidebarOnRight ? OrbitTokens.sidebarWidth : OrbitTokens.bezel
    }

    // MARK: - Actions

    private var activePageBaseURL: String? {
        guard let url = model.pages.activePage?.live.documentURL else { return nil }
        var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        comps?.fragment = nil
        return comps?.string
    }

    private func probeSelectionForDot() {
        guard canShowAskDrawer, !selectionDot.isExpanded,
            !paletteController.isPresented,
            let tab = model.browser.shownTab,
            let page = model.pages.activePage
        else { return }

        let tabID = tab.id
        let copiedLink = page.linkToCopy
        let pageTitle = page.live.title
        Task { @MainActor in
            let hit = await OrbitSelectionProbe.probe(in: page)
            guard canShowAskDrawer, model.browser.shownTab?.id == tabID, page === model.pages.activePage,
                copiedLink == page.linkToCopy, !paletteController.isPresented
            else { return }
            if let hit {
                selectionDot.showDot(
                    anchor: OrbitSelectionDotController.Anchor(
                        exact: hit.exact,
                        tabID: tabID,
                        copiedLink: copiedLink,
                        pageTitle: pageTitle,
                        dotNormalizedX: hit.dotNormalizedX,
                        dotNormalizedY: hit.dotNormalizedY,
                        columnRightNormalized: hit.columnRightNormalized
                    ))
            } else {
                selectionDot.hideDotIfCollapsed()
            }
        }
    }

    private func setReaderFocusMode(_ isOn: Bool) {
        guard isOn != isReaderFocusMode else { return }
        OrbitHaptics.alignment()
        if isOn {
            paletteController.dismiss()
            model.chrome.dismissCommandPalette()
            agentBeads.closeCard()
            agentBeads.dismissUrgentPopover()
        }
        withAnimation(reduceMotion ? nil : (isOn ? OrbitTokens.sidebarOpenSpring : OrbitTokens.sidebarCloseSpring)) {
            isReaderFocusMode = isOn
        }
    }

    private func syncInitialColumnVisibility() {
        if showsSidebar, model.chrome.columnVisibility == .detailOnly {
            model.chrome.showSidebar()
        } else if !showsSidebar, model.chrome.columnVisibility != .detailOnly {
            model.chrome.hideSidebar()
        }
    }

    private func toggleSidebarLayout() {
        if isReaderFocusMode {
            setReaderFocusMode(false)
            if showsSidebar { return }
        }
        let next = !showsSidebar
        OrbitHaptics.alignment()
        let anim: Animation? =
            reduceMotion ? nil : (next ? OrbitTokens.sidebarOpenSpring : OrbitTokens.sidebarCloseSpring)
        withAnimation(anim) {
            showsSidebar = next
            if next {
                model.chrome.showSidebar()
            } else {
                model.chrome.hideSidebar()
            }
        }
    }

    private func openCommandPalette(mode: OrbitCommandBarMode?, opensInNewTab: Bool = false) {
        let canUseAsk = !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked && ohm != nil
        let resolved = mode ?? BrowserDeviceAppearanceStore.shared.defaultCommandBarMode
        if resolved == .ask && canUseAsk {
            model.chrome.openAsk(attachingPage: model.pages.activePage != nil)
        } else {
            model.chrome.presentCommandPalette()
        }
        paletteController.open(
            mode: mode,
            canUseAsk: canUseAsk,
            opensInNewTab: opensInNewTab,
            attachPage: model.pages.activePage != nil
        )
    }

    private func toggleAskDrawer() {
        guard canShowAskDrawer else { return }
        if isAskDrawerVisible {
            closeAskDrawer()
        } else {
            let ask = ohm?.activate().ask
            // Reopen the conversation previously associated with this web tab (even if auto-settled on close),
            // or open a clean draft (`nil`) without inserting a phantom "New Thread" into the sidebar.
            if let tabID = model.browser.shownTab?.id {
                if let remembered = lastDrawerThreadByTabID[tabID], ask?.thread(remembered) != nil {
                    drawerSelectedThreadID = remembered
                } else if let bound = ask?.thread(boundToTab: tabID), !bound.turns.isEmpty {
                    drawerSelectedThreadID = bound.id
                } else {
                    drawerSelectedThreadID = nil
                }
            } else {
                drawerSelectedThreadID = nil
            }
            if let id = drawerSelectedThreadID {
                ask?.markRead(id)
            }
            OrbitHaptics.alignment()
            withAnimation(reduceMotion ? nil : OrbitTokens.sidebarOpenSpring) {
                showsAskDrawer = true
                agentBeads.closeCard()
            }
        }
    }

    private func handleStatusThreadClick(threadID: UUID) {
        guard !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked else { return }
        if model.browser.shownTab?.nativeView == .ask {
            ohm?.activate().ask.selectThread(threadID)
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
        guard canShowAskDrawer else { return }
        if isReaderFocusMode { setReaderFocusMode(false) }
        let ask = ohm?.activate().ask
        ask?.markRead(threadID)
        if let tabID = model.browser.shownTab?.id, model.browser.shownTab?.nativeView != .ask {
            lastDrawerThreadByTabID[tabID] = threadID
        }
        if selectionDot.activeThreadID == threadID { _ = selectionDot.promote() }
        OrbitHaptics.alignment()
        paletteController.dismiss()
        model.chrome.dismissCommandPalette()
        withAnimation(reduceMotion ? nil : OrbitTokens.sidebarOpenSpring) {
            drawerSelectedThreadID = threadID
            showsAskDrawer = true
            agentBeads.closeCard()
            agentBeads.dismissUrgentPopover()
        }
    }

    private func closeAskDrawer() {
        if let id = drawerSelectedThreadID {
            if let tabID = model.browser.shownTab?.id, model.browser.shownTab?.nativeView != .ask {
                lastDrawerThreadByTabID[tabID] = id
            }
            // Idle, unpinned drawer conversations auto-settle on close so Active and top-bar status stay clean,
            // while reopening on the same tab brings that conversation right back.
            ohm?.intelligence?.ask.settleIfIdleFromDrawer(id)
        }
        OrbitHaptics.alignment()
        withAnimation(reduceMotion ? nil : OrbitTokens.sidebarCloseSpring) {
            showsAskDrawer = false
        }
    }

    private func promoteDrawerToFullTab() {
        let targetID = drawerSelectedThreadID ?? ohm?.intelligence?.ask.selectedThreadID
        // Handing off to the full Ask tab intentionally does NOT settle the thread.
        withAnimation(reduceMotion ? nil : OrbitTokens.sidebarCloseSpring) {
            showsAskDrawer = false
        }
        if let targetID {
            openAskInTab(threadID: targetID)
        } else {
            _ = model.browser.openAsk()
            model.pages.select()
        }
    }

    private func openAskFullTab() {
        guard !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked else { return }
        if showsAskDrawer {
            withAnimation(reduceMotion ? nil : OrbitTokens.sidebarCloseSpring) {
                showsAskDrawer = false
            }
        }
        _ = model.browser.openAsk()
        model.pages.select()
        paletteController.dismiss()
        model.chrome.dismissCommandPalette()
    }

    private func dockAskTabToSidebar(threadID: UUID) {
        guard !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked else { return }
        if let space = model.browser.shownSpace {
            let webTab =
                space.tabs.models
                .filter { $0.nativeView != .ask && !$0.isStartPage }
                .max(by: { $0.lastActivatedAt < $1.lastActivatedAt })
            if let webTab {
                model.browser.selectTab(webTab.id)
                model.pages.select()
            } else if let newTabID = model.browser.openNewTab() {
                model.browser.selectTab(newTabID)
                model.pages.select()
            }
        }
        openAskInDrawer(threadID: threadID)
    }

    private func openAskInTab(threadID: UUID) {
        if showsAskDrawer {
            withAnimation(reduceMotion ? nil : OrbitTokens.sidebarCloseSpring) {
                showsAskDrawer = false
            }
        }
        if selectionDot.activeThreadID == threadID { _ = selectionDot.promote() }
        ohm?.activate().ask.selectThread(threadID)
        _ = model.browser.openAsk()
        model.pages.select()
        paletteController.dismiss()
        model.chrome.dismissCommandPalette()
    }

    private func openSettingsDestination(_ destination: BrowserSettingsDestination?) {
        paletteController.dismiss()
        model.chrome.dismissCommandPalette()
        guard let space = model.browser.shownSpace else { return }
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        if let destination {
            windows?.openSettings(destination, for: assignment, in: model.windowID)
        } else {
            windows?.openSettings(.general, for: assignment, in: model.windowID)
        }
    }
}

// MARK: - Self-Contained Key-Window Focus Bridge & Notice Toast

private struct OrbitWindowFocusBridge: NSViewRepresentable {
    @Binding var isFocused: Bool

    func makeNSView(context: Context) -> FocusView {
        FocusView { focused in
            if isFocused != focused { isFocused = focused }
        }
    }

    func updateNSView(_ nsView: FocusView, context: Context) {
        nsView.onChange = { focused in
            if isFocused != focused { isFocused = focused }
        }
    }

    static func dismantleNSView(_ nsView: FocusView, coordinator: ()) {
        nsView.stopObserving()
    }

    @MainActor
    final class FocusView: NSView {
        var onChange: (Bool) -> Void
        private var observers: [NSObjectProtocol] = []

        init(onChange: @escaping (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== window { stopObserving() }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopObserving()
            guard let window else { return }
            onChange(window.isKeyWindow)
            let names: [Notification.Name] = [
                NSWindow.didBecomeKeyNotification,
                NSWindow.didResignKeyNotification,
            ]
            observers = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, let window = self.window else { return }
                        self.onChange(window.isKeyWindow)
                    }
                }
            }
        }

        func stopObserving() {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
            observers.removeAll()
        }
    }
}

private struct OrbitNoticeToastView: View {
    let notice: BrowserNotice
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: notice.systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(OrbitTokens.primaryInk(for: colorScheme))
            Text(verbatim: notice.message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(OrbitTokens.primaryInk(for: colorScheme))
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .orbitGlassSurface(in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5)
        }
        .orbitElevatedShadow(colorScheme: colorScheme, prominence: .pill)
    }
}

private struct OrbitAskDrawerCard: View {
    @Binding var boundThreadID: UUID?
    let isPresented: Bool
    let isPalettePresented: Bool
    let isSelectionDotExpanded: Bool
    let onOpenSettings: (BrowserSettingsDestination?) -> Void
    let onExpandToFullTab: () -> Void
    let onCloseDrawer: () -> Void

    @State private var isSourcePickerPresented = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        OrbitAskTabView(
            boundThreadID: $boundThreadID,
            isDrawerPresented: isPresented,
            isSourcePickerPresented: $isSourcePickerPresented,
            onOpenSettings: onOpenSettings,
            onExpandToFullTab: onExpandToFullTab,
            onCloseDrawer: onCloseDrawer
        )
        .frame(width: OrbitTokens.askDrawerWidth)
        .frame(maxHeight: .infinity)
        .background {
            OrbitDrawerEscapeMonitor(
                isPresented: isPresented,
                isBlocked: isPalettePresented || isSelectionDotExpanded,
                isSourcePickerPresented: isSourcePickerPresented,
                onDismissSourcePicker: { isSourcePickerPresented = false },
                onClose: onCloseDrawer
            )
        }
        .onChange(of: isPresented) { _, presented in
            if !presented {
                isSourcePickerPresented = false
            }
        }
        .background {
            if colorScheme == .dark {
                OrbitVisualEffectRepresentable(material: .sidebar, blendingMode: .withinWindow, state: .active)
            } else {
                Color(nsColor: .controlBackgroundColor)
            }
        }
        // Concentric with the adjacent web card so the two read as one native surface family without shadow bleed.
        .clipShape(RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .shadow(color: OrbitTokens.webCardShadow(for: colorScheme), radius: 4, y: 1)
        .accessibilityIdentifier("orbit-ask-drawer")
    }
}

/// Drawer-scoped Escape handler: dismisses an open source picker first (regardless of focus),
/// otherwise closes the Ask drawer ONLY when focus (`firstResponder`) is inside the drawer's
/// own frame, never during IME composition, and never when a webpage, modal, command palette,
/// or selection-dot card owns Escape.
private struct OrbitDrawerEscapeMonitor: NSViewRepresentable {
    let isPresented: Bool
    let isBlocked: Bool
    let isSourcePickerPresented: Bool
    let onDismissSourcePicker: () -> Void
    let onClose: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        let v = MonitorView()
        update(v)
        return v
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        update(nsView)
    }

    private func update(_ v: MonitorView) {
        v.isPresented = isPresented
        v.isBlocked = isBlocked
        v.isSourcePickerPresented = isSourcePickerPresented
        v.onDismissSourcePicker = onDismissSourcePicker
        v.onClose = onClose
    }

    final class MonitorView: NSView {
        var isPresented = false
        var isBlocked = false
        var isSourcePickerPresented = false
        var onDismissSourcePicker: (() -> Void)?
        var onClose: (() -> Void)?
        nonisolated(unsafe) private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let win = self.window, event.window === win else { return event }
                guard self.isPresented, !self.isBlocked,
                    event.keyCode == 53,
                    event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
                else { return event }
                if let tv = win.firstResponder as? NSTextView, tv.hasMarkedText() {
                    return event
                }
                if self.isSourcePickerPresented {
                    self.onDismissSourcePicker?()
                    return nil
                }
                guard let responderView = win.firstResponder as? NSView else { return event }
                // Verify the focused responder lies geometrically inside this Ask Drawer card
                // so WKWebView modals, video, autocomplete, and the selection card keep Escape.
                let drawerRectInWindow = self.convert(self.bounds, to: nil)
                let responderRectInWindow = responderView.convert(responderView.bounds, to: nil)
                guard drawerRectInWindow.intersects(responderRectInWindow) else { return event }
                self.onClose?()
                return nil
            }
        }

        private func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}

// MARK: - Reader Focus Mode

extension Notification.Name {
    /// Toggles Orbit's Reader Focus Mode. Pass a window ID as the object to
    /// name one window; with none, the focused window answers.
    static let orbitToggleReaderFocus = Notification.Name("app.ohm.browser.orbitToggleReaderFocus")
}

/// The subtle floating way out of Reader Focus Mode, quiet until the pointer reaches it.
private struct OrbitReaderFocusExitPill: View {
    let onExit: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        Button(action: onExit) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: 9.5, weight: .semibold))
                Text("Exit Focus")
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .orbitGlassSurface(in: Capsule(), interactive: true)
            .overlay {
                Capsule().strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(isHovered ? 1 : 0.55)
        .onHover { hovering in
            withAnimation(OrbitTokens.selectorSpring) { isHovered = hovering }
        }
        .help("Exit Focus (Esc)")
        .accessibilityIdentifier("orbit-reader-focus-exit")
    }
}

// MARK: - Held ⌃Tab Recent-Tab Switcher

/// State for the held `⌃Tab` switcher: the window's recent tabs as the core orders them, which one
/// is chosen, and whether the strip shows yet (a quick tap switches without ever flashing it).
@Observable
@MainActor
final class OrbitQuickTabSwitcherController {
    // MARK: - Static Variables

    private static let revealDelay: Duration = .milliseconds(140)

    // MARK: - Variables

    private(set) var items: [RecentTabItem] = []
    private(set) var selectedIndex = 0
    private(set) var isActive = false
    private(set) var isVisible = false
    @ObservationIgnored private var revealTask: Task<Void, Never>?

    // MARK: - Actions - Switching

    /// Starts a held switch on the tab after the shown one (or the oldest, backward).
    /// Answers false when there is no other tab to switch to.
    func begin(with items: [RecentTabItem], backward: Bool) -> Bool {
        guard items.count > 1 else { return false }
        self.items = items
        selectedIndex = backward ? items.count - 1 : 1
        isActive = true
        revealTask?.cancel()
        revealTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.revealDelay)
            guard !Task.isCancelled, let self, self.isActive else { return }
            self.isVisible = true
        }
        return true
    }

    /// Moves the choice one stop on each further press of Tab while Control stays held.
    func advance(backward: Bool) {
        guard isActive, !items.isEmpty else { return }
        selectedIndex = (selectedIndex + (backward ? items.count - 1 : 1)) % items.count
        revealTask?.cancel()
        isVisible = true
    }

    /// Ends the switch and answers the chosen tab, or nil when the shown one stays.
    func commit() -> RecentTabItem? {
        defer { cancel() }
        guard isActive, selectedIndex != 0, items.indices.contains(selectedIndex) else { return nil }
        return items[selectedIndex]
    }

    func cancel() {
        revealTask?.cancel()
        revealTask = nil
        isActive = false
        isVisible = false
        items = []
        selectedIndex = 0
    }
}

/// Compact frosted strip of the window's recent tabs, newest first, shown while `⌃Tab` is held.
struct OrbitQuickTabSwitcherOverlay: View {
    let model: BrowserRootModel
    let controller: OrbitQuickTabSwitcherController

    @Environment(\.colorScheme) private var colorScheme

    private static let tileWidth: CGFloat = 132
    private static let tileSpacing: CGFloat = 4
    private static let maxStripWidth: CGFloat = 760

    private var stripWidth: CGFloat {
        let count = CGFloat(controller.items.count)
        return min(Self.maxStripWidth, count * Self.tileWidth + max(0, count - 1) * Self.tileSpacing + 16)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Self.tileSpacing) {
                    ForEach(Array(controller.items.enumerated()), id: \.offset) { index, item in
                        tile(for: item, isSelected: index == controller.selectedIndex)
                            .id(index)
                    }
                }
                .padding(8)
            }
            .frame(width: stripWidth)
            .onChange(of: controller.selectedIndex, initial: true) { _, index in
                proxy.scrollTo(index, anchor: .center)
            }
        }
        .orbitGlassSurface(
            in: RoundedRectangle(cornerRadius: OrbitTokens.peekCornerRadius, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: OrbitTokens.peekCornerRadius, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5)
        }
        .orbitElevatedShadow(colorScheme: colorScheme, prominence: .commandBar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("orbit-quick-tab-switcher")
        .accessibilityLabel("Recent tabs")
    }

    @ViewBuilder
    private func tile(for item: RecentTabItem, isSelected: Bool) -> some View {
        let tab = model.browser.spaceModel(item.spaceID)?.shownTab(item.focusedTabID)
        let title: String = {
            let resolved = tab?.shownTitle(in: model.browser.core.state) ?? ""
            return resolved.isEmpty ? String(localized: "Untitled") : resolved
        }()
        let shape = RoundedRectangle(cornerRadius: OrbitTokens.tabCornerRadius, style: .continuous)

        VStack(spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                if let tab {
                    OrbitTabFaviconView(
                        tab: tab, favicons: model.browser.core.state.favicons, size: 22, cornerRadius: 5)
                } else {
                    Image(systemName: "globe")
                        .font(.system(size: 16))
                        .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
                        .frame(width: 22, height: 22)
                }
                if item.tabIDs.count > 1 {
                    Image(systemName: "rectangle.split.2x1.fill")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
                        .offset(x: 6, y: 4)
                }
            }
            .frame(height: 24)

            Text(verbatim: title)
                .font(.system(size: 11.5, weight: isSelected ? .medium : .regular))
                .foregroundStyle(
                    isSelected ? OrbitTokens.primaryInk(for: colorScheme) : OrbitTokens.secondaryInk(for: colorScheme)
                )
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 9)
        .frame(width: Self.tileWidth)
        .background {
            if isSelected {
                shape.fill(OrbitTokens.activeTabFill(for: colorScheme))
                    .overlay { shape.strokeBorder(OrbitTokens.activeTabRim(for: colorScheme), lineWidth: 0.5) }
            }
        }
        .contentShape(shape)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Shell Key Monitor

/// Window-local key handling for Orbit's shell:
/// - Held `⌃Tab` / `⌃⇧Tab` opens the recent-tab switcher, further Tabs cycle it, and releasing
///   Control commits; Escape cancels. Private windows and locked Spaces keep the plain command.
/// - `⌃⌘R` toggles Reader Focus Mode (`⇧⌘R` stays Reload from Origin); Escape leaves it.
/// Never acts during IME composition, behind a sheet or app-modal window, or while the palette is up.
private struct OrbitShellKeyMonitor: NSViewRepresentable {
    let isPalettePresented: Bool
    let isReaderFocusMode: Bool
    /// Something else in the shell (the selection card) owns Escape right now.
    let isEscapeClaimed: Bool
    let allowsTabSwitcher: Bool
    let switcher: OrbitQuickTabSwitcherController
    let recentItems: () -> [RecentTabItem]
    let onCommitRecent: (RecentTabItem) -> Void
    let onToggleReaderFocus: () -> Void
    let onToggleCommandBar: () -> Void
    let onOpenAskFullTab: () -> Void
    let onToggleAskSidebar: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        update(view)
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        update(nsView)
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: ()) {
        nsView.stop()
    }

    private func update(_ view: MonitorView) {
        view.isPalettePresented = isPalettePresented
        view.isReaderFocusMode = isReaderFocusMode
        view.isEscapeClaimed = isEscapeClaimed
        view.allowsTabSwitcher = allowsTabSwitcher
        view.switcher = switcher
        view.recentItems = recentItems
        view.onCommitRecent = onCommitRecent
        view.onToggleReaderFocus = onToggleReaderFocus
        view.onToggleCommandBar = onToggleCommandBar
        view.onOpenAskFullTab = onOpenAskFullTab
        view.onToggleAskSidebar = onToggleAskSidebar
    }

    @MainActor
    final class MonitorView: NSView {
        private static let tabKeyCode: UInt16 = 48
        private static let escapeKeyCode: UInt16 = 53
        private static let readerFocusModifiers: NSEvent.ModifierFlags = [.command, .control]

        var isPalettePresented = false
        var isReaderFocusMode = false
        var isEscapeClaimed = false
        var allowsTabSwitcher = false
        weak var switcher: OrbitQuickTabSwitcherController?
        var recentItems: (() -> [RecentTabItem])?
        var onCommitRecent: ((RecentTabItem) -> Void)?
        var onToggleReaderFocus: (() -> Void)?
        var onToggleCommandBar: (() -> Void)?
        var onOpenAskFullTab: (() -> Void)?
        var onToggleAskSidebar: (() -> Void)?

        private var monitors: [Any] = []
        private var observers: [NSObjectProtocol] = []

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }

            if let keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
                guard let self else { return event }
                return self.handleKeyDown(event)
            } {
                monitors.append(keyMonitor)
            }

            if let flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
                guard let self, let win = self.window, event.window === win else { return event }
                if !event.modifierFlags.contains(.control) { self.commitSwitcher() }
                return event
            } {
                monitors.append(flagsMonitor)
            }

            // Losing key (Mission Control, another app) ends a held switch without switching.
            observers.append(
                NotificationCenter.default.addObserver(
                    forName: NSWindow.didResignKeyNotification, object: window, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let switcher = self?.switcher else { return }
                        switcher.cancel()
                    }
                })
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { stop() }
            super.viewWillMove(toWindow: newWindow)
        }

        func stop() {
            for monitor in monitors { NSEvent.removeMonitor(monitor) }
            monitors.removeAll()
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers.removeAll()
        }

        // MARK: - Actions - Keys

        private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
            guard let win = window, event.window === win, win.isKeyWindow else { return event }
            let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
            let isSwitching = switcher?.isActive == true

            // While a switch is held, Tab cycles, Escape cancels, and any other key ends it.
            if isSwitching {
                if event.keyCode == Self.tabKeyCode, modifiers.contains(.control) {
                    switcher?.advance(backward: modifiers.contains(.shift))
                    return nil
                }
                switcher?.cancel()
                return event.keyCode == Self.escapeKeyCode ? nil : event
            }

            guard win.attachedSheet == nil, NSApp.modalWindow == nil, !isComposing(in: win)
            else { return event }

            // `⌘K` toggles the center Command Bar in the user's configured default mode.
            if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "k", !event.isARepeat {
                onToggleCommandBar?()
                return nil
            }

            // `⇧⌘A` opens/focuses the full-screen Ask workspace tab.
            if modifiers == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "a", !event.isARepeat
            {
                onOpenAskFullTab?()
                return nil
            }

            // `⌥⌘A` toggles the right-hand Ask sidebar beside the active webpage.
            if modifiers == [.command, .option], event.charactersIgnoringModifiers?.lowercased() == "a",
                !event.isARepeat
            {
                onToggleAskSidebar?()
                return nil
            }

            guard !isPalettePresented else { return event }

            if event.keyCode == Self.tabKeyCode, modifiers == .control || modifiers == [.control, .shift] {
                guard allowsTabSwitcher, !event.isARepeat, let switcher,
                    switcher.begin(with: recentItems?() ?? [], backward: modifiers.contains(.shift))
                else { return event }
                return nil
            }

            if modifiers == Self.readerFocusModifiers, event.charactersIgnoringModifiers?.lowercased() == "r" {
                onToggleReaderFocus?()
                return nil
            }

            if isReaderFocusMode, event.keyCode == Self.escapeKeyCode, modifiers.isEmpty, !isEscapeClaimed {
                onToggleReaderFocus?()
                return nil
            }
            return event
        }

        private func commitSwitcher() {
            guard let switcher, switcher.isActive else { return }
            if let item = switcher.commit() { onCommitRecent?(item) }
        }

        private func isComposing(in window: NSWindow) -> Bool {
            (window.firstResponder as? NSTextView)?.hasMarkedText() == true
        }
    }
}
