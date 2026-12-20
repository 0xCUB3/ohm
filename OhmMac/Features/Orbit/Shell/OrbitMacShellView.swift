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
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?

    private static let sidebarWidthRange: ClosedRange<Double> = 190...420
    private static let askDrawerWidthRange: ClosedRange<Double> = 300...640
    private static let askThreadSidebarMinWidth: CGFloat = 190
    private static let minContentWidth: CGFloat = 360
    private static let edgePeekDwellDelay: Duration = .milliseconds(90)
    private static let edgePeekGraceDelay: Duration = .milliseconds(180)
    private static let edgePeekHysteresisWidth: CGFloat = 24
    private static let edgePeekOuterEdgeTolerance: CGFloat = 12

    @Namespace private var orbitTabsNamespace
    @Namespace private var peekSidebarTabsNamespace
    @AppStorage("orbit.mac.showsSidebar") private var persistedShowsSidebar = false
    @AppStorage("orbit.shell.sidebarWidth") private var storedSidebarWidth: Double = Double(OrbitTokens.sidebarWidth)
    @AppStorage("orbit.shell.askDrawerWidth") private var storedAskDrawerWidth: Double = Double(
        OrbitTokens.askDrawerWidth)
    @AppStorage("orbit.ask.showsThreadSidebar") private var askShowsThreadSidebar = true
    @AppStorage("orbit.ask.threadSidebarWidth") private var askStoredThreadSidebarWidth: Double = 248
    @State private var shellWidth: CGFloat = 0
    @State private var liveSidebarWidth: Double?
    @State private var liveAskDrawerWidth: Double?
    @State private var showsAskDrawer = false
    @State private var isEdgePeekVisible = false
    @State private var isEdgePeekHovered = false
    @State private var isEdgeTriggerHovered = false
    @State private var isEditingEdgePeekSidebar = false
    @State private var edgePeekDwellTask: Task<Void, Never>?
    @State private var edgePeekDismissTask: Task<Void, Never>?
    /// Independent thread selection for Ask Side (never collides with the full Ask tab).
    @State private var drawerSelectedThreadID: UUID?
    @State private var askDrawerAnchor = OrbitShellDrawerAnchor()
    /// Remembers the last drawer thread per web tab so reopening on the same tab brings it right back.
    @State private var lastDrawerThreadByTabID: [UUID: UUID] = [:]
    @State private var paletteController = OrbitCommandPaletteController()
    @State private var selectionDot = OrbitSelectionDotController()
    @State private var agentBeads = OrbitAgentBeadsController()
    @State private var isFullScreen = false
    /// Calm reading layout: chrome and bezel hidden, the active web card centered.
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

    private func chromeMorphAnimation(opening: Bool) -> Animation? {
        reduceMotion ? nil : (opening ? OrbitTokens.sidebarOpenSpring : OrbitTokens.sidebarCloseSpring)
    }

    private var askDrawerAnimation: Animation? {
        chromeMorphAnimation(opening: isAskDrawerVisible)
    }

    private var storedClampedSidebarWidth: CGFloat {
        CGFloat(min(Self.sidebarWidthRange.upperBound, max(Self.sidebarWidthRange.lowerBound, storedSidebarWidth)))
    }

    private var storedClampedAskDrawerWidth: CGFloat {
        CGFloat(
            min(Self.askDrawerWidthRange.upperBound, max(Self.askDrawerWidthRange.lowerBound, storedAskDrawerWidth)))
    }

    private var preferredSidebarWidth: CGFloat {
        if let live = liveSidebarWidth { return max(0, CGFloat(live)) }
        return storedClampedSidebarWidth
    }

    private var preferredAskDrawerWidth: CGFloat {
        if let live = liveAskDrawerWidth { return max(0, CGFloat(live)) }
        return storedClampedAskDrawerWidth
    }

    /// Rendered widths derived from stored preferences and `shellWidth` (excluding live drag
    /// offsets) so every resize drag captures the actual rendered width with zero dead zone.
    private var restingSidebarWidths: (sidebar: CGFloat, askDrawer: CGFloat) {
        constrainedWidths(
            prefSidebar: storedClampedSidebarWidth,
            prefDrawer: storedClampedAskDrawerWidth
        )
    }

    /// Cooperating widths derived from `shellWidth` so the Browser Sidebar, Ask Side,
    /// and Ask Thread Sidebar never starve main page content while keeping rubber-band feedback live.
    private func constrainedWidths(
        prefSidebar: CGFloat,
        prefDrawer: CGFloat
    ) -> (sidebar: CGFloat, askDrawer: CGFloat) {
        guard shellWidth > 0 else { return (prefSidebar, prefDrawer) }

        let sidebarMin = min(prefSidebar, CGFloat(Self.sidebarWidthRange.lowerBound))
        let drawerMin = min(prefDrawer, CGFloat(Self.askDrawerWidthRange.lowerBound))
        let split = model.browser.shownCards.count > 1

        if showsSidebarChrome && showsAskDrawerCard {
            let gaps = OrbitTokens.bezel + (split ? 16 : OrbitTokens.bezel)
            let budget = max(0, shellWidth - Self.minContentWidth - gaps)
            let totalPreferred = prefSidebar + prefDrawer
            guard totalPreferred > budget else { return (prefSidebar, prefDrawer) }

            let excess = totalPreferred - budget
            let sidebarSlack = max(0, prefSidebar - sidebarMin)
            let drawerSlack = max(0, prefDrawer - drawerMin)
            let totalSlack = sidebarSlack + drawerSlack

            if totalSlack > 0 {
                let reduction = min(excess, totalSlack)
                let nextSidebar = prefSidebar - reduction * (sidebarSlack / totalSlack)
                let nextDrawer = prefDrawer - reduction * (drawerSlack / totalSlack)
                return (nextSidebar, nextDrawer)
            }
            let scale = budget / max(1, sidebarMin + drawerMin)
            return (sidebarMin * scale, drawerMin * scale)
        }

        if showsSidebarChrome {
            let reservedForAskSidebar: CGFloat =
                (model.isShowingAskSurface && askShowsThreadSidebar)
                ? max(Self.askThreadSidebarMinWidth, min(CGFloat(askStoredThreadSidebarWidth), 248))
                : 0
            let budget = max(0, shellWidth - Self.minContentWidth - OrbitTokens.bezel - reservedForAskSidebar)
            if prefSidebar > budget {
                return (max(min(sidebarMin, budget), budget), prefDrawer)
            }
            return (prefSidebar, prefDrawer)
        }

        if showsAskDrawerCard {
            let gaps = OrbitTokens.bezel * 2 + (split ? 16 : OrbitTokens.bezel)
            let budget = max(0, shellWidth - Self.minContentWidth - gaps)
            if prefDrawer > budget {
                return (prefSidebar, max(min(drawerMin, budget), budget))
            }
            return (prefSidebar, prefDrawer)
        }

        return (prefSidebar, prefDrawer)
    }

    private var effectiveSidebarWidth: CGFloat {
        constrainedWidths(prefSidebar: preferredSidebarWidth, prefDrawer: preferredAskDrawerWidth).sidebar
    }

    private var effectiveAskDrawerWidth: CGFloat {
        constrainedWidths(prefSidebar: preferredSidebarWidth, prefDrawer: preferredAskDrawerWidth).askDrawer
    }

    private var noticeTrailingInset: CGFloat {
        let split = model.browser.shownCards.count > 1
        let rightSidebarInset = showsSidebarChrome && sidebarOnRight ? effectiveSidebarWidth : OrbitTokens.bezel
        let askDrawerInset = showsAskDrawerCard ? (effectiveAskDrawerWidth + (split ? 16 : OrbitTokens.bezel)) : 0
        return rightSidebarInset + askDrawerInset + 10
    }

    private var eligibleDockWebTab: TabStateModel? {
        guard !model.browser.isPrivateBrowsing,
            !model.selectedSpaceIsLocked,
            let space = model.browser.shownSpace
        else { return nil }
        return space.tabs.models
            .filter { $0.nativeView != .ask && !$0.isStartPage }
            .max(by: { $0.lastActivatedAt < $1.lastActivatedAt })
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
        chromeMorphAnimation(opening: isReaderFocusMode)
    }

    private var isContentFullscreen: Bool {
        model.pages.activePage?.isContentFullscreen == true
    }

    private var morphAnimation: Animation? {
        chromeMorphAnimation(opening: showsSidebar)
    }

    private var activeSpaceTint: Color? {
        model.activeSpaceTint
    }

    private var activePeekRequest: BrowserPeekRequest? {
        model.orbitActivePeekRequest(in: transientBrowsing)
    }

    private var activeAgentBeadsHost: OrbitAgentBeadsHost {
        if showsSidebarChrome { return .dockedSidebar }
        if allowsEdgePeek && isEdgePeekVisible { return .edgePeekSidebar }
        return .topbar
    }

    private var hasPresentedEdgePeekPopover: Bool {
        guard agentBeads.activeHost == .edgePeekSidebar, !model.isShowingAskSurface else { return false }
        if agentBeads.isCardPresented { return true }
        guard let urgentID = agentBeads.urgentApprovalThreadID,
            activeDrawerThreadID != urgentID
        else { return false }
        return agentBeads.statusThreads(in: ohm?.intelligence?.ask, currentSpaceID: model.browser.shownSpace?.id)
            .contains { $0.id == urgentID && $0.pendingApproval != nil }
    }

    private var allowsEdgePeek: Bool {
        !showsSidebar && !isReaderFocusMode && !paletteController.isPresented
    }

    private var shellWithCoreModifiers: some View {
        shellWithDrawerModifiers
            // Sync ⌘L / ⌘T / ⌘K / Ask menu commands (`chrome.commandPaletteMode`) -> `paletteController`.
            .onChange(of: model.chrome.commandPaletteMode) { _, mode in
                guard !model.selectedSpaceIsLocked else {
                    if mode != nil { model.chrome.dismissCommandPalette() }
                    if paletteController.isPresented { paletteController.dismiss(restoreFocus: false) }
                    return
                }
                if let mode {
                    switch mode {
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
                    selectionDot.hideDotIfCollapsed()
                    agentBeads.isCardPresented = false
                } else if model.chrome.isCommandPalettePresented {
                    model.chrome.dismissCommandPalette()
                }
            }
            .onChange(of: model.browser.shownTab?.id) { _, _ in _ = selectionDot.promote() }
            .onChange(of: model.browser.shownSpace?.id) { _, _ in
                if showsAskDrawer { closeAskDrawer(restorePageFocus: false) }
                quickSwitcher.cancel()
            }
            .onChange(of: activePageBaseURL) { _, _ in _ = selectionDot.promote() }
            .onChange(of: canShowAskDrawer) { _, allowed in if !allowed { _ = selectionDot.promote() } }
            .onChange(of: model.selectedSpaceIsLocked, initial: true) { _, isLocked in
                quickSwitcher.cancel()
                if isLocked {
                    deferredDownloadsTask?.cancel()
                    deferredDownloadsTask = nil
                    model.chrome.isDownloadsPresented = false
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
            .onChange(of: allowsEdgePeek) { _, allowed in
                if !allowed {
                    resetEdgePeekState()
                }
            }
            .onChange(of: isEdgePeekVisible) { _, visible in
                if !visible {
                    isEditingEdgePeekSidebar = false
                }
            }
            .onChange(of: sidebarOnRight) { _, _ in
                resetEdgePeekState()
            }
            .onChange(of: isFullScreen) { _, _ in
                resetEdgePeekState()
            }
            .onChange(of: OrbitTabDragTracker.shared.isDragging) { _, isDragging in
                if !isDragging && isEdgePeekVisible && !isEdgeTriggerHovered && !isEdgePeekHovered {
                    scheduleEdgePeekDismiss()
                }
            }
            .onChange(of: activeAgentBeadsHost, initial: true) { _, host in
                agentBeads.activeHost = host
            }
            .onChange(of: agentBeads.isCardPresented) { _, presented in
                if !presented && isEdgePeekVisible && !isEdgeTriggerHovered && !isEdgePeekHovered {
                    scheduleEdgePeekDismiss()
                }
            }
            .onChange(of: agentBeads.urgentApprovalThreadID) { _, urgentID in
                if urgentID == nil && isEdgePeekVisible && !isEdgeTriggerHovered && !isEdgePeekHovered {
                    scheduleEdgePeekDismiss()
                }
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
                resetEdgePeekState()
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

    private var hasEscapeDismissTarget: Bool {
        paletteController.isPresented
            || selectionDot.isExpanded
            || activeFindPage != nil
            || activePeekRequest != nil
            || (allowsEdgePeek && isEdgePeekVisible)
            || isAskDrawerVisible
            || isReaderFocusMode
    }

    /// Single ordered Escape stack when no text view owns focus:
    /// palette -> selection dot -> peek -> edge peek -> Ask drawer -> reader focus -> find.
    private func canHandleOrderedEscape() -> Bool {
        if NSApp.keyWindow?.firstResponder is NSTextView {
            return false
        }
        if paletteController.isPresented
            || selectionDot.isExpanded
            || activePeekRequest != nil
            || (allowsEdgePeek && isEdgePeekVisible)
        {
            return true
        }
        if canDismissAskDrawerOnEscape() {
            return true
        }
        return isReaderFocusMode || activeFindPage != nil
    }

    private func handleOrderedEscape() {
        if paletteController.isPresented {
            paletteController.dismiss()
        } else if selectionDot.isExpanded {
            selectionDot.dismiss()
        } else if activePeekRequest != nil {
            dismissActivePeek()
        } else if allowsEdgePeek && isEdgePeekVisible {
            dismissEdgePeekImmediately()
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

    private var shellWithDrawerModifiers: some View {
        rootShellStack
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
                agentBeads.activeHost = activeAgentBeadsHost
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
            // Switching to the unified New Tab / Ask surface closes the Side drawer cleanly without settling.
            .onChange(of: model.isShowingAskSurface) { _, showingAsk in
                if showingAsk && showsAskDrawer {
                    closeAskDrawer(restorePageFocus: false)
                }
            }
            // Persist sidebar visibility changes from `chrome.columnVisibility` (single source of truth).
            .onChange(of: model.chrome.columnVisibility) { _, visibility in
                if isReaderFocusMode { setReaderFocusMode(false) }
                let visible = (visibility != .detailOnly)
                if persistedShowsSidebar != visible {
                    persistedShowsSidebar = visible
                }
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
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
                .ignoresSafeArea()
            } else {
                standardShell
            }

            // Align real native macOS traffic lights at x = 14, y = 20 inside the 40 pt header band.
            if stylesWindow {
                OrbitTrafficLightsHost(
                    isVisible: !isContentFullscreen,
                    onFullScreenChanged: { fullScreen in
                        if isFullScreen != fullScreen { isFullScreen = fullScreen }
                    }
                )
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }

            // Quiet transient toast notice tucked in top-trailing of the web canvas.
            if let notice = model.chrome.notices.shown, !isContentFullscreen {
                OrbitNoticeToastView(notice: notice)
                    .padding(.top, webColumnTopInset + 10)
                    .padding(.trailing, noticeTrailingInset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .allowsHitTesting(false)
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

            // Minimal two-mode center Command Bar (`Search` | `Ask`).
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
                onOpenSettings: { destination in openSettingsDestination(destination) }
            )
            .zIndex(100)
        }
    }

    // MARK: - Standard Shell (Topbar <-> Sidebar Spring Morph)

    private var standardShell: some View {
        ZStack(alignment: .topLeading) {
            // 1. Behind-window frosted desktop vibrancy sheet.
            OrbitWindowBackgroundView(spaceTint: activeSpaceTint)

            // Reserve draggable top band above content so top-left traffic lights never overlap pages.
            if showsSidebarChrome && sidebarOnRight && !isFullScreen {
                OrbitWindowDragArea()
                    .frame(height: OrbitTokens.topbarHeight)
                    .frame(maxWidth: .infinity)
            }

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
                    onOpenCommandPalette: { openUnifiedNewTab() },
                    agentBeads: agentBeads,
                    activeDrawerThreadID: activeDrawerThreadID,
                    presentsDownloadsPopover: showsSidebarChrome
                )
                .environment(\.orbitAgentBeadsHost, .dockedSidebar)
                .frame(width: effectiveSidebarWidth)
                .opacity(showsSidebarChrome ? 1.0 : 0.50)
                .offset(x: showsSidebarChrome ? 0 : (sidebarOnRight ? 6 : -6))
                .frame(
                    width: showsSidebarChrome ? effectiveSidebarWidth : 0,
                    alignment: sidebarOnRight ? .trailing : .leading
                )
                .clipped()
                .overlay(alignment: sidebarOnRight ? .leading : .trailing) {
                    if showsSidebarChrome && !paletteController.isPresented {
                        OrbitResizeSeam(
                            width: $storedSidebarWidth,
                            currentWidth: restingSidebarWidths.sidebar,
                            range: Self.sidebarWidthRange,
                            defaultWidth: Double(OrbitTokens.sidebarWidth),
                            invertDelta: sidebarOnRight,
                            liveWidth: $liveSidebarWidth,
                            collapseThreshold: OrbitResizePhysics.collapseArmDistance,
                            onCollapse: {
                                withAnimation(chromeMorphAnimation(opening: false)) {
                                    liveSidebarWidth = nil
                                    model.chrome.hideSidebar()
                                }
                            },
                            accessibilityLabel: "Resize Sidebar"
                        )
                    }
                }
                .allowsHitTesting(showsSidebarChrome && !paletteController.isPresented)
                .accessibilityHidden(!showsSidebarChrome)
                if !sidebarOnRight { Spacer(minLength: 0) }
            }

            webAndAskDrawerColumn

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
                    onNewTab: { openUnifiedNewTab() },
                    onToggleAskDrawer: { toggleAskDrawer() },
                    isAskDrawerVisible: showsAskDrawerCard,
                    agentBeads: agentBeads,
                    activeDrawerThreadID: activeDrawerThreadID
                )
                .environment(\.orbitAgentBeadsHost, .topbar)
                .allowsHitTesting(!paletteController.isPresented)
                .transition(.opacity)
            }

            // 5. Floating Edge-Peek Sidebar trigger & frosted overlay when docked Sidebar is hidden.
            if allowsEdgePeek {
                edgePeekSidebarOverlay
                    .transition(.identity)
            }
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            shellWidth = $0
        }
        .animation(morphAnimation, value: showsSidebar)
        .animation(morphAnimation, value: sidebarOnRight)
        .animation(readerFocusAnimation, value: isReaderFocusMode)
    }

    // MARK: - Web Content & Ask Side

    private var webAndAskDrawerColumn: some View {
        let split = model.browser.shownCards.count > 1
        return ZStack(alignment: .trailing) {
            OrbitWebContentSurface(
                model: model,
                transientBrowsing: transientBrowsing,
                isOverlayActive: paletteController.isPresented || selectionDot.isExpanded
                    || activePeekRequest != nil,
                isCommandPalettePresented: paletteController.isPresented,
                selectionDot: selectionDot,
                onOpenAskInDrawer: { threadID in openAskInDrawer(threadID: threadID) },
                onOpenCommandPalette: { openCommandPalette(mode: nil, opensInNewTab: true) },
                onOpenSettings: { destination in openSettingsDestination(destination) },
                onDockAskToSidebar: eligibleDockWebTab != nil
                    ? { threadID in dockAskTabToSidebar(threadID: threadID) }
                    : nil
            )
            .environment(\.browserPagePresentationWindowID, model.pages.windowID)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.trailing, showsAskDrawerCard && !split ? effectiveAskDrawerWidth + OrbitTokens.bezel : 0)

            if canShowAskDrawer {
                OrbitAskDrawerCard(
                    width: effectiveAskDrawerWidth,
                    boundThreadID: $drawerSelectedThreadID,
                    isPresented: isAskDrawerVisible,
                    onOpenSettings: { destination in openSettingsDestination(destination) },
                    onExpandToFullTab: { promoteDrawerToFullTab() },
                    onCloseDrawer: { closeAskDrawer() }
                )
                .background {
                    OrbitShellDrawerAnchorView { view in
                        askDrawerAnchor.view = view
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .overlay(alignment: .leading) {
                    if showsAskDrawerCard && !paletteController.isPresented {
                        OrbitResizeSeam(
                            width: $storedAskDrawerWidth,
                            currentWidth: restingSidebarWidths.askDrawer,
                            range: Self.askDrawerWidthRange,
                            defaultWidth: Double(OrbitTokens.askDrawerWidth),
                            invertDelta: true,
                            liveWidth: $liveAskDrawerWidth,
                            collapseThreshold: OrbitResizePhysics.collapseArmDistance,
                            onCollapse: {
                                withAnimation(chromeMorphAnimation(opening: false)) {
                                    liveAskDrawerWidth = nil
                                    closeAskDrawer()
                                }
                            },
                            accessibilityLabel: "Resize Ask Side"
                        )
                        .offset(x: split ? 0 : -OrbitTokens.bezel / 2)
                    }
                }
                .padding(split ? 8 : 0)
                .offset(x: showsAskDrawerCard ? 0 : 24)
                .opacity(showsAskDrawerCard ? 1 : 0)
                .frame(
                    width: showsAskDrawerCard ? (effectiveAskDrawerWidth + (split ? 16 : 0)) : 0,
                    alignment: .leading
                )
                .clipped()
                .allowsHitTesting(showsAskDrawerCard)
                .accessibilityHidden(!showsAskDrawerCard)
            }
        }
        .frame(maxWidth: isReaderFocusMode ? Self.readerFocusMaxWidth : CGFloat.infinity)
        .padding(.top, webColumnTopInset)
        .padding(.leading, webColumnLeadingInset)
        .padding(.trailing, webColumnTrailingInset)
        .padding(.bottom, isReaderFocusMode ? Self.readerFocusVerticalInset : OrbitTokens.bezel)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(!paletteController.isPresented)
        .animation(askDrawerAnimation, value: showsAskDrawerCard)
    }

    // MARK: - Floating Edge-Peek Sidebar

    private var edgePeekSidebarOverlay: some View {
        let edgeAlignment: Alignment = sidebarOnRight ? .trailing : .leading
        let edge: Edge = sidebarOnRight ? .trailing : .leading
        let peekShape = RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous)

        return ZStack(alignment: edgeAlignment) {
            Color.clear
                .frame(width: 4)
                .frame(maxHeight: .infinity)
                .padding(.top, OrbitTokens.topbarHeight)
                .contentShape(Rectangle())
                .onHover { hovering in
                    isEdgeTriggerHovered = hovering
                    if hovering {
                        scheduleEdgePeekOpen()
                    } else {
                        cancelEdgePeekDwell()
                        scheduleEdgePeekDismiss()
                    }
                }

            if isEdgePeekVisible {
                OrbitEdgePeekHysteresisMonitor(
                    panelWidth: effectiveSidebarWidth,
                    hysteresisWidth: Self.edgePeekHysteresisWidth,
                    outerEdgeTolerance: Self.edgePeekOuterEdgeTolerance,
                    sidebarOnRight: sidebarOnRight,
                    onHoverChanged: { inside in
                        isEdgePeekHovered = inside
                        if inside {
                            edgePeekDismissTask?.cancel()
                            edgePeekDismissTask = nil
                        } else {
                            scheduleEdgePeekDismiss()
                        }
                    },
                    onDeactivate: {
                        dismissEdgePeekImmediately(clearTriggerHover: true)
                    }
                )
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

                OrbitSidebarView(
                    model: model,
                    tabsNamespace: peekSidebarTabsNamespace,
                    isFullScreen: isFullScreen,
                    sidebarOnRight: sidebarOnRight,
                    onToggleSidebar: toggleSidebarLayout,
                    onOpenCommandPalette: {
                        dismissEdgePeekImmediately()
                        openUnifiedNewTab()
                    },
                    agentBeads: agentBeads,
                    activeDrawerThreadID: activeDrawerThreadID,
                    presentsDownloadsPopover: false,
                    onSidebarEditingChanged: { editing in
                        isEditingEdgePeekSidebar = editing
                        if !editing && isEdgePeekVisible && !isEdgeTriggerHovered && !isEdgePeekHovered {
                            scheduleEdgePeekDismiss()
                        }
                    }
                )
                .environment(\.orbitAgentBeadsHost, .edgePeekSidebar)
                .frame(width: effectiveSidebarWidth)
                .frame(maxHeight: .infinity)
                .background {
                    if reduceTransparency {
                        Color(nsColor: .windowBackgroundColor)
                    } else {
                        OrbitVisualEffectRepresentable(
                            material: .sidebar,
                            blendingMode: .withinWindow,
                            state: .active
                        )
                    }
                }
                .clipShape(peekShape)
                .overlay {
                    peekShape
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
                .shadow(
                    color: .black.opacity(0.22),
                    radius: 14,
                    x: sidebarOnRight ? -4 : 4,
                    y: 4
                )
                .padding(OrbitTokens.bezel)
                .onDisappear {
                    isEdgePeekHovered = false
                }
                .transition(.move(edge: edge).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edgeAlignment)
        .zIndex(40)
    }

    private func scheduleEdgePeekOpen() {
        edgePeekDismissTask?.cancel()
        edgePeekDismissTask = nil
        guard allowsEdgePeek, !isEdgePeekVisible, NSEvent.pressedMouseButtons == 0 else { return }
        cancelEdgePeekDwell()
        edgePeekDwellTask = Task { @MainActor in
            try? await Task.sleep(for: Self.edgePeekDwellDelay)
            guard !Task.isCancelled,
                isEdgeTriggerHovered,
                allowsEdgePeek,
                !isEdgePeekVisible,
                NSEvent.pressedMouseButtons == 0
            else { return }
            withAnimation(chromeMorphAnimation(opening: true)) {
                isEdgePeekVisible = true
            }
        }
    }

    private func cancelEdgePeekDwell() {
        edgePeekDwellTask?.cancel()
        edgePeekDwellTask = nil
    }

    private func cancelEdgePeekTimers() {
        cancelEdgePeekDwell()
        edgePeekDismissTask?.cancel()
        edgePeekDismissTask = nil
    }

    private func scheduleEdgePeekDismiss() {
        edgePeekDismissTask?.cancel()
        edgePeekDismissTask = Task { @MainActor in
            try? await Task.sleep(for: Self.edgePeekGraceDelay)
            guard !Task.isCancelled,
                !isEdgeTriggerHovered,
                !isEdgePeekHovered,
                !OrbitTabDragTracker.shared.isDragging,
                !hasPresentedEdgePeekPopover,
                !isEditingEdgePeekSidebar
            else { return }
            withAnimation(chromeMorphAnimation(opening: false)) {
                isEdgePeekVisible = false
            }
        }
    }

    private func dismissEdgePeekImmediately(clearTriggerHover: Bool = false) {
        cancelEdgePeekTimers()
        if clearTriggerHover {
            isEdgeTriggerHovered = false
        }
        isEdgePeekHovered = false
        isEditingEdgePeekSidebar = false
        guard isEdgePeekVisible else { return }
        withAnimation(chromeMorphAnimation(opening: false)) {
            isEdgePeekVisible = false
        }
    }

    private func resetEdgePeekState() {
        dismissEdgePeekImmediately(clearTriggerHover: true)
    }

    // MARK: - Reader Focus Layout

    private static let readerFocusMaxWidth: CGFloat = 1120
    private static let readerFocusVerticalInset: CGFloat = 20

    private var webColumnTopInset: CGFloat {
        isReaderFocusMode || !showsSidebar || (sidebarOnRight && !isFullScreen)
            ? OrbitTokens.topbarHeight
            : OrbitTokens.bezel
    }

    private var webColumnLeadingInset: CGFloat {
        if isReaderFocusMode { return Self.readerFocusVerticalInset }
        return showsSidebar && !sidebarOnRight ? effectiveSidebarWidth : OrbitTokens.bezel
    }

    private var webColumnTrailingInset: CGFloat {
        if isReaderFocusMode { return Self.readerFocusVerticalInset }
        return showsSidebar && sidebarOnRight ? effectiveSidebarWidth : OrbitTokens.bezel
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
            activePeekRequest == nil,
            let tab = model.browser.shownTab,
            let page = model.pages.activePage
        else { return }

        let tabID = tab.id
        let copiedLink = page.linkToCopy
        let pageTitle = page.live.title
        Task { @MainActor in
            let hit = await OrbitSelectionProbe.probe(in: page)
            guard canShowAskDrawer, model.browser.shownTab?.id == tabID, page === model.pages.activePage,
                copiedLink == page.linkToCopy, !paletteController.isPresented, activePeekRequest == nil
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
        if isOn {
            deferredDownloadsTask?.cancel()
            deferredDownloadsTask = nil
            paletteController.dismiss()
            model.chrome.dismissCommandPalette()
            model.chrome.isDownloadsPresented = false
            agentBeads.closeCard()
            agentBeads.dismissUrgentPopover()
        }
        withAnimation(chromeMorphAnimation(opening: isOn)) {
            isReaderFocusMode = isOn
        }
    }

    private func syncInitialColumnVisibility() {
        if persistedShowsSidebar, model.chrome.columnVisibility == .detailOnly {
            model.chrome.showSidebar()
        } else if !persistedShowsSidebar, model.chrome.columnVisibility != .detailOnly {
            model.chrome.hideSidebar()
        }
    }

    private func toggleSidebarLayout() {
        if isReaderFocusMode {
            setReaderFocusMode(false)
            if showsSidebar { return }
        }
        let next = !showsSidebar
        if next && isEdgePeekVisible {
            // Single-transaction dock swap: drop the floating peek instantaneously as the docked sidebar opens.
            cancelEdgePeekTimers()
            isEdgeTriggerHovered = false
            isEdgePeekHovered = false
            withAnimation(chromeMorphAnimation(opening: true)) {
                isEdgePeekVisible = false
                model.chrome.showSidebar()
            }
            return
        }
        dismissEdgePeekImmediately()
        withAnimation(chromeMorphAnimation(opening: next)) {
            if next {
                model.chrome.showSidebar()
            } else {
                model.chrome.hideSidebar()
            }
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
        for workspace in model.browser.core.state.workspaces.values {
            for space in workspace.spaces.models where space.tabs.model(tabID) != nil {
                return space.id
            }
        }
        return nil
    }

    private func toggleAskDrawer() {
        guard canShowAskDrawer else { return }
        if isAskDrawerVisible {
            closeAskDrawer()
        } else {
            let ask = ohm?.activate().ask
            let lockedIDs = model.lockedSpaceIDs
            let isSpaceLocked: (UUID) -> Bool = { lockedIDs.contains($0) }
            // Reopen the conversation previously associated with this web tab,
            // or open a clean draft (`nil`) without inserting a phantom "New Thread" into the sidebar.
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
            withAnimation(chromeMorphAnimation(opening: true)) {
                showsAskDrawer = true
                agentBeads.closeCard()
            }
        }
    }

    private func openUnifiedNewTab() {
        guard !model.selectedSpaceIsLocked else { return }
        if !model.browser.isPrivateBrowsing, ohm != nil {
            let lockedIDs = model.lockedSpaceIDs
            ohm?.activate().ask.selectThread(
                nil, isSpaceLocked: { lockedIDs.contains($0) }, spaceIDForTab: spaceIDForTab)
            model.openNewTab()
        } else {
            openCommandPalette(mode: .search, opensInNewTab: true)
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
        if selectionDot.activeThreadID == threadID { _ = selectionDot.promote() }
        model.chrome.dismissCommandPalette()
        withAnimation(chromeMorphAnimation(opening: true)) {
            drawerSelectedThreadID = threadID
            showsAskDrawer = true
            agentBeads.closeCard()
            agentBeads.dismissUrgentPopover()
        }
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

    /// Evaluates Escape ownership live at key-down time so composer focus, running turns,
    /// and non-empty drafts keep Escape before dismissing Ask Side.
    private func canDismissAskDrawerOnEscape() -> Bool {
        guard isAskDrawerVisible,
            let anchor = askDrawerAnchor.view,
            let window = anchor.window,
            window.isKeyWindow
        else { return false }
        let responder = NSApp.keyWindow?.firstResponder
        if responder is OrbitAskComposerNSTextView, let ask = ohm?.intelligence?.ask {
            let thread = drawerSelectedThreadID.flatMap { ask.thread($0) }
            let hasDraft = !ask.draft(for: drawerSelectedThreadID).isEmpty
            if thread?.isRunning == true || hasDraft { return false }
        }
        return isResponderInsideAskDrawer(responder, in: window)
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
        withAnimation(chromeMorphAnimation(opening: false)) {
            showsAskDrawer = false
        }
        if shouldRestorePageFocus, let page = model.pages.activePage {
            page.focusRestoration.requestPageFocus()
        }
    }

    private func promoteDrawerToFullTab() {
        let targetID = drawerSelectedThreadID
        closeAskDrawer(restorePageFocus: false)
        if let targetID {
            openAskInTab(threadID: targetID)
        } else {
            openUnifiedNewTab()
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
        guard
            ohm?.intelligence?.ask.visibleThread(
                id: threadID, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab
            ) != nil
        else { return }
        if showsAskDrawer { closeAskDrawer(restorePageFocus: false) }
        if selectionDot.activeThreadID == threadID { _ = selectionDot.promote() }
        ohm?.activate().ask.selectThread(
            threadID, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab)
        if !model.isShowingAskSurface {
            if let existing = model.browser.shownSpace?.tabs.models.first(where: {
                $0.isStartPage || $0.nativeView == .ask
            }) {
                model.browser.selectTab(existing.id)
            } else {
                _ = model.browser.openNewTab()
            }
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

// MARK: - Passive Edge-Peek Hysteresis Monitor

/// Tracks pointer position across the floating edge-peek panel, a generous inner hysteresis
/// band, and slight overshoot past the outer window edge without intercepting clicks or scrolls.
private struct OrbitEdgePeekHysteresisMonitor: NSViewRepresentable {
    let panelWidth: CGFloat
    let hysteresisWidth: CGFloat
    let outerEdgeTolerance: CGFloat
    let sidebarOnRight: Bool
    let onHoverChanged: @MainActor (Bool) -> Void
    let onDeactivate: @MainActor () -> Void

    func makeNSView(context: Context) -> MonitorView {
        MonitorView()
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        nsView.panelWidth = panelWidth
        nsView.hysteresisWidth = hysteresisWidth
        nsView.outerEdgeTolerance = outerEdgeTolerance
        nsView.sidebarOnRight = sidebarOnRight
        nsView.onHoverChanged = onHoverChanged
        nsView.onDeactivate = onDeactivate
        nsView.syncMonitor()
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: ()) {
        nsView.stop()
    }

    @MainActor
    final class MonitorView: NSView {
        var panelWidth: CGFloat = OrbitTokens.sidebarWidth
        var hysteresisWidth: CGFloat = 24
        var outerEdgeTolerance: CGFloat = 12
        var sidebarOnRight = false
        var onHoverChanged: @MainActor (Bool) -> Void = { _ in }
        var onDeactivate: @MainActor () -> Void = {}
        private weak var observedWindow: NSWindow?
        private var localMonitor: Any?
        private var globalMonitor: Any?
        private var observers: [NSObjectProtocol] = []
        private var lastInside: Bool?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncMonitor()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { stop() }
            super.viewWillMove(toWindow: newWindow)
        }

        func syncMonitor() {
            guard let window else {
                stop()
                return
            }
            if observedWindow !== window { stop() }
            guard localMonitor == nil else { return }
            observedWindow = window

            localMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.mouseMoved, .leftMouseDragged, .mouseExited]
            ) { [weak self] event in
                MainActor.assumeIsolated {
                    self?.evaluateCurrentPointer()
                }
                return event
            }
            globalMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.mouseMoved, .leftMouseDragged]
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.evaluateCurrentPointer()
                }
            }
            let center = NotificationCenter.default
            observers = [
                center.addObserver(
                    forName: NSWindow.didResignKeyNotification,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.handleDeactivate() }
                },
                center.addObserver(
                    forName: NSApplication.didResignActiveNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.handleDeactivate() }
                },
            ]

            // Defer initial check out of SwiftUI's view update pass to avoid mutating @State synchronously.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.localMonitor != nil else { return }
                self.evaluateCurrentPointer()
            }
        }

        func stop() {
            if let localMonitor {
                NSEvent.removeMonitor(localMonitor)
                self.localMonitor = nil
            }
            if let globalMonitor {
                NSEvent.removeMonitor(globalMonitor)
                self.globalMonitor = nil
            }
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
            observers.removeAll()
            observedWindow = nil
            lastInside = nil
        }

        private func handleDeactivate() {
            lastInside = false
            onDeactivate()
        }

        private func evaluateCurrentPointer() {
            guard let window else { return }
            let location = window.convertPoint(fromScreen: NSEvent.mouseLocation)
            let bounds = window.contentLayoutRect
            let reach = OrbitTokens.bezel + panelWidth + hysteresisWidth
            let withinY = location.y >= -outerEdgeTolerance && location.y <= window.frame.height + outerEdgeTolerance
            let withinX: Bool
            if sidebarOnRight {
                withinX = location.x >= bounds.width - reach && location.x <= bounds.width + outerEdgeTolerance
            } else {
                withinX = location.x >= -outerEdgeTolerance && location.x <= reach
            }
            let inside = withinX && withinY
            guard inside != lastInside else { return }
            lastInside = inside
            onHoverChanged(inside)
        }
    }
}
