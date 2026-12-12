import AppKit
import SwiftUI

/// Root macOS Orbit Browser shell:
/// - Full-bleed behind-window frosted desktop vibrancy (`OrbitWindowBackgroundView`)
/// - Signature `Topbar <-> Sidebar` spring morph (`OrbitTokens.morphSpring`) with
///   shared `matchedGeometryEffect` tab identity (`@Namespace private var orbitTabsNamespace`)
/// - Uniform `5 pt` frosted bezel framing `10.5 pt` concentric rounded WebView cards
/// - Native traffic lights aligned dead-center at `y = 20 pt` inside the `40 pt` band
/// - Unified `OrbitCommandPaletteOverlay` (Search + URL + Commands + inline Ask)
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
    @State private var paletteController = OrbitCommandPaletteController()
    @State private var selectionDot = OrbitSelectionDotController()
    @State private var agentBeads = OrbitAgentBeadsController()
    @State private var isFullScreen = false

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
                    alignToRightSidebar: showsSidebar && sidebarOnRight,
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
                    .padding(.top, (showsSidebar ? OrbitTokens.bezel : OrbitTokens.topbarHeight) + 10)
                    .padding(
                        .trailing, (showsSidebar && sidebarOnRight ? OrbitTokens.sidebarWidth : OrbitTokens.bezel) + 10
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .allowsHitTesting(false)
                    .transition(
                        .orbitFluidPop(
                            anchor: .topTrailing, appearScale: 0.86, dismissScale: 0.80, appearBlur: 4, dismissBlur: 5)
                    )
                    .zIndex(50)
            }

            // Borderless-safe, window-clamped Agent Beads card overlay (hidden in private windows / locked Spaces).
            if !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked {
                OrbitAgentBeadsCardOverlay(
                    ohm: ohm,
                    controller: agentBeads,
                    showsSidebar: showsSidebar,
                    sidebarOnRight: sidebarOnRight,
                    activeDrawerThreadID: activeDrawerThreadID,
                    isAskDrawerVisible: isAskDrawerVisible,
                    isPalettePresented: paletteController.isPresented,
                    onOpenInSplit: { threadID in openAskInDrawer(threadID: threadID) },
                    onOpenInTab: { threadID in openAskInTab(threadID: threadID) }
                )
                .zIndex(75)
            }

            // Unified Command Palette + inline Ask sheet (Orbit's ONLY address bar).
            OrbitCommandPaletteOverlay(
                model: model,
                controller: paletteController,
                onOpenInSplit: { threadID in openAskInDrawer(threadID: threadID) },
                onOpenInTab: { threadID in openAskInTab(threadID: threadID) },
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
                openCommandPalette(askMode: true)
            }
        }
        .onChange(of: model.chrome.askDrawerToggleRequest) { _, _ in
            guard !paletteController.isPresented else { return }
            toggleAskDrawer()
        }
        .onChange(of: isAskDrawerVisible, initial: true) { _, visible in
            if model.chrome.isAskDrawerPresented != visible {
                model.chrome.isAskDrawerPresented = visible
            }
        }
        .onAppear {
            syncInitialColumnVisibility()
            agentBeads.onSelectDotInDrawer = { threadID in
                handleDotClick(threadID: threadID)
            }
        }
        // Single source of truth: acknowledge any outgoing idle thread whenever the drawer switches or closes.
        .onChange(of: activeDrawerThreadID) { oldID, newID in
            if let oldID, oldID != newID {
                agentBeads.acknowledgeIfIdle(oldID, in: ohm?.intelligence?.ask)
            }
        }
        // Sync ⌘S / menu-bar toggleSidebar (`chrome.columnVisibility`) with Orbit's spring morph.
        .onChange(of: model.chrome.columnVisibility) { _, visibility in
            let targetShowsSidebar = (visibility != .detailOnly)
            guard targetShowsSidebar != showsSidebar else { return }
            withAnimation(morphAnimation) {
                showsSidebar = targetShowsSidebar
            }
        }
        // Sync ⌘L / ⌘T / Ask menu commands (`chrome.commandPaletteMode`) -> `paletteController`.
        .onChange(of: model.chrome.commandPaletteMode) { _, mode in
            if let mode {
                let wantsNewTab: Bool
                if case .newTab = mode { wantsNewTab = true } else { wantsNewTab = false }
                paletteController.open(
                    askMode: mode.startsInAskMode,
                    opensInNewTab: wantsNewTab,
                    initialQuery: mode.initialQuery
                )
            } else if paletteController.isPresented {
                paletteController.dismiss()
            }
        }
        // Sync `paletteController` dismissal back to `chrome.dismissCommandPalette()`.
        .onChange(of: paletteController.isPresented) { _, isPresented in
            if isPresented {
                selectionDot.hideDotIfCollapsed()
                agentBeads.isCardPresented = false
            } else if model.chrome.isCommandPalettePresented {
                model.chrome.dismissCommandPalette()
            }
        }
        .onChange(of: model.browser.shownTab?.id) { _, _ in _ = selectionDot.promote() }
        .onChange(of: activePageBaseURL) { _, _ in _ = selectionDot.promote() }
        .onChange(of: canShowAskDrawer) { _, allowed in if !allowed { _ = selectionDot.promote() } }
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
                    onOpenCommandPalette: { openCommandPalette(askMode: false, opensInNewTab: true) },
                    agentBeads: agentBeads,
                    activeDrawerThreadID: activeDrawerThreadID
                )
                .opacity(showsSidebar ? 1.0 : 0.50)
                .offset(x: showsSidebar ? 0 : (sidebarOnRight ? 6 : -6))
                .frame(
                    width: showsSidebar ? OrbitTokens.sidebarWidth : 0, alignment: sidebarOnRight ? .trailing : .leading
                )
                .clipped()
                .allowsHitTesting(showsSidebar && !paletteController.isPresented)
                .accessibilityHidden(!showsSidebar)
                if !sidebarOnRight { Spacer(minLength: 0) }
            }

            // 3. Web Content Surface + optional Quiet Companion Ask Drawer (⌘E / 1-click dot).
            //    Zero tabs added to the tab bar; clipped in lockstep with Radian 160 ms spring physics.
            HStack(spacing: isAskDrawerVisible ? OrbitTokens.bezel : 0) {
                ZStack {
                    OrbitWebContentSurface(
                        model: model,
                        transientBrowsing: transientBrowsing,
                        onOpenCommandPalette: { openCommandPalette(askMode: false, opensInNewTab: true) },
                        onOpenSettings: { destination in openSettingsDestination(destination) }
                    )
                    .environment(\.browserPagePresentationWindowID, model.pages.windowID)

                    // Quiet Aside-simple selection dot + bare caret card inside page bounds (0 bezel dependency).
                    if !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked {
                        OrbitSelectionDotOverlay(
                            controller: selectionDot,
                            ohm: ohm,
                            spaceID: model.browser.shownSpace?.id,
                            onOpenInSplit: { threadID in openAskInDrawer(threadID: threadID) },
                            onOpenInTab: { threadID in openAskInTab(threadID: threadID) }
                        )
                        .zIndex(20)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if canShowAskDrawer {
                    OrbitAskDrawerCard(
                        boundThreadID: $drawerSelectedThreadID,
                        isPresented: isAskDrawerVisible,
                        isPalettePresented: paletteController.isPresented,
                        isSelectionDotExpanded: selectionDot.isExpanded,
                        onOpenSettings: { destination in openSettingsDestination(destination) },
                        onExpandToFullTab: { promoteDrawerToFullTab() },
                        onCloseDrawer: { closeAskDrawer() },
                        onClearDone: { clearDoneFromDrawer() }
                    )
                    .opacity(isAskDrawerVisible ? 1.0 : 0.50)
                    .offset(x: isAskDrawerVisible ? 0 : 8)
                    .frame(width: isAskDrawerVisible ? OrbitTokens.askDrawerWidth : 0, alignment: .leading)
                    .clipped()
                    .allowsHitTesting(isAskDrawerVisible && !paletteController.isPresented)
                    .accessibilityHidden(!isAskDrawerVisible)
                }
            }
            .padding(.top, showsSidebar ? OrbitTokens.bezel : OrbitTokens.topbarHeight)
            .padding(.leading, showsSidebar && !sidebarOnRight ? OrbitTokens.sidebarWidth : OrbitTokens.bezel)
            .padding(.trailing, showsSidebar && sidebarOnRight ? OrbitTokens.sidebarWidth : OrbitTokens.bezel)
            .padding(.bottom, OrbitTokens.bezel)
            .allowsHitTesting(!paletteController.isPresented)
            .animation(askDrawerAnimation, value: isAskDrawerVisible)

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
            if !showsSidebar {
                OrbitTopbarView(
                    model: model,
                    tabsNamespace: orbitTabsNamespace,
                    isFullScreen: isFullScreen,
                    onToggleSidebar: toggleSidebarLayout,
                    onOpenCommandPalette: { openCommandPalette(askMode: false, opensInNewTab: true) },
                    agentBeads: agentBeads,
                    activeDrawerThreadID: activeDrawerThreadID
                )
                .allowsHitTesting(!paletteController.isPresented)
                .transition(.opacity)
            }
        }
        .animation(morphAnimation, value: showsSidebar)
        .animation(morphAnimation, value: sidebarOnRight)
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

    private func syncInitialColumnVisibility() {
        if showsSidebar, model.chrome.columnVisibility == .detailOnly {
            model.chrome.showSidebar()
        } else if !showsSidebar, model.chrome.columnVisibility != .detailOnly {
            model.chrome.hideSidebar()
        }
    }

    private func toggleSidebarLayout() {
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

    private func openCommandPalette(askMode: Bool, opensInNewTab: Bool = false) {
        if askMode {
            model.chrome.openAsk(attachingPage: model.pages.activePage != nil)
        } else {
            model.chrome.presentCommandPalette()
        }
        paletteController.open(askMode: askMode, opensInNewTab: opensInNewTab)
    }

    private func toggleAskDrawer() {
        guard canShowAskDrawer else { return }
        if isAskDrawerVisible {
            closeAskDrawer()
        } else {
            let ask = ohm?.activate().ask
            if drawerSelectedThreadID.flatMap({ ask?.thread($0) }) == nil {
                // Reuse an existing empty drawer thread (never stealing the full Ask tab's selected thread)
                // so repeated ⇧⌘A presses never pile up empty "New Thread" entries.
                let fullTabID = ask?.selectedThreadID
                if let existingEmpty = ask?.threads.first(where: {
                    !$0.isArchived && $0.turns.isEmpty && $0.id != fullTabID
                }) {
                    drawerSelectedThreadID = existingEmpty.id
                } else {
                    drawerSelectedThreadID = ask?.startThread(select: false).id
                }
            }
            OrbitHaptics.alignment()
            withAnimation(reduceMotion ? nil : OrbitTokens.sidebarOpenSpring) {
                showsAskDrawer = true
                agentBeads.isCardPresented = false
                agentBeads.hoveredThreadID = nil
            }
        }
    }

    private func handleDotClick(threadID: UUID) {
        guard !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked else { return }
        if model.browser.shownTab?.nativeView == .ask {
            if let ask = ohm?.activate().ask {
                let outgoingID = ask.selectedThreadID
                ask.selectedThreadID = threadID
                if let outgoingID, outgoingID != threadID {
                    agentBeads.acknowledgeIfIdle(outgoingID, in: ask)
                }
                agentBeads.acknowledgeIfIdle(threadID, in: ask)
            }
            agentBeads.isCardPresented = false
            agentBeads.hoveredThreadID = nil
            agentBeads.urgentApprovalThreadID = nil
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
        _ = ohm?.activate()
        if selectionDot.activeThreadID == threadID { _ = selectionDot.promote() }
        OrbitHaptics.alignment()
        paletteController.dismiss()
        model.chrome.dismissCommandPalette()
        withAnimation(reduceMotion ? nil : OrbitTokens.sidebarOpenSpring) {
            drawerSelectedThreadID = threadID
            showsAskDrawer = true
            agentBeads.isCardPresented = false
            agentBeads.hoveredThreadID = nil
            agentBeads.urgentApprovalThreadID = nil
        }
    }

    private func closeAskDrawer() {
        OrbitHaptics.alignment()
        withAnimation(reduceMotion ? nil : OrbitTokens.sidebarCloseSpring) {
            showsAskDrawer = false
        }
    }

    private func promoteDrawerToFullTab() {
        let targetID = drawerSelectedThreadID ?? ohm?.intelligence?.ask.selectedThreadID
        withAnimation(reduceMotion ? nil : OrbitTokens.sidebarCloseSpring) {
            showsAskDrawer = false
        }
        if let targetID {
            agentBeads.acknowledgeIfIdle(targetID, in: ohm?.intelligence?.ask)
            openAskInTab(threadID: targetID)
        } else {
            _ = model.browser.openAsk()
            model.pages.select()
        }
    }

    private func clearDoneFromDrawer() {
        let ask = ohm?.intelligence?.ask
        agentBeads.clearDone(in: ask)
        if let current = activeDrawerThreadID,
            let thread = ask?.thread(current),
            agentBeads.isTurnAcknowledged(in: thread)
        {
            closeAskDrawer()
        }
    }

    private func openAskInTab(threadID: UUID) {
        if selectionDot.activeThreadID == threadID { _ = selectionDot.promote() }
        let wasShowingAskTab = model.browser.shownTab?.nativeView == .ask
        if let ask = ohm?.activate().ask {
            let outgoingID = ask.selectedThreadID
            ask.selectedThreadID = threadID
            // Only mark the previous Ask-tab thread read if the Ask tab was actually visible on screen.
            if wasShowingAskTab, let outgoingID, outgoingID != threadID {
                agentBeads.acknowledgeIfIdle(outgoingID, in: ask)
            }
            agentBeads.acknowledgeIfIdle(threadID, in: ask)
        }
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
        .background {
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay {
                    Capsule()
                        .fill(colorScheme == .dark ? Color.black.opacity(0.30) : Color.white.opacity(0.55))
                }
        }
        .overlay {
            Capsule()
                .strokeBorder(OrbitTokens.windowSpecularRim(for: colorScheme), lineWidth: 0.5)
        }
        .orbitElevatedShadow(colorScheme: colorScheme, prominence: .pill)
    }
}

/// Quiet 380 pt Companion Ask Drawer card matching the rounded `10.5 pt` webpage card geometry.
/// Mounts `OrbitAskTabView` lazily only when opened (0 State-0 cost) and stays mounted briefly during close
/// so the 140 ms overdamped slide-out animates smoothly instead of popping to empty space.
private struct OrbitAskDrawerCard: View {
    @Binding var boundThreadID: UUID?
    let isPresented: Bool
    let isPalettePresented: Bool
    let isSelectionDotExpanded: Bool
    let onOpenSettings: (BrowserSettingsDestination?) -> Void
    let onExpandToFullTab: () -> Void
    let onCloseDrawer: () -> Void
    let onClearDone: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isMounted = false
    @State private var unmountTask: Task<Void, Never>?

    var body: some View {
        Group {
            if isMounted {
                OrbitAskTabView(
                    boundThreadID: $boundThreadID,
                    isDrawerPresented: isPresented,
                    onOpenSettings: onOpenSettings,
                    onExpandToFullTab: onExpandToFullTab,
                    onCloseDrawer: onCloseDrawer,
                    onClearDone: onClearDone
                )
                .frame(width: OrbitTokens.askDrawerWidth)
                .frame(maxHeight: .infinity)
                .background {
                    OrbitDrawerEscapeMonitor(
                        isPresented: isPresented,
                        isBlocked: isPalettePresented || isSelectionDotExpanded,
                        onClose: onCloseDrawer
                    )
                }
                .clipShape(RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous)
                        .strokeBorder(OrbitTokens.windowSpecularRim(for: colorScheme).opacity(0.65), lineWidth: 0.5)
                }
                .shadow(color: OrbitTokens.webCardShadow(for: colorScheme), radius: 8, y: 2)
                .accessibilityIdentifier("orbit-ask-drawer")
            } else {
                Color.clear
                    .frame(width: OrbitTokens.askDrawerWidth)
                    .frame(maxHeight: .infinity)
            }
        }
        .onChange(of: isPresented, initial: true) { _, next in
            unmountTask?.cancel()
            if next {
                isMounted = true
            } else if isMounted {
                unmountTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(200))
                    guard !Task.isCancelled, !isPresented else { return }
                    isMounted = false
                }
            }
        }
        .onDisappear { unmountTask?.cancel() }
    }
}

/// Drawer-scoped Escape handler: closes the Ask drawer ONLY when focus (`firstResponder`)
/// is inside the drawer's own frame, never during IME composition, and never when a webpage,
/// modal, command palette, or selection-dot card owns Escape.
private struct OrbitDrawerEscapeMonitor: NSViewRepresentable {
    let isPresented: Bool
    let isBlocked: Bool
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
        v.onClose = onClose
    }

    final class MonitorView: NSView {
        var isPresented = false
        var isBlocked = false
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
                guard let responderView = win.firstResponder as? NSView else { return event }
                if let tv = responderView as? NSTextView, tv.hasMarkedText() {
                    return event
                }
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
