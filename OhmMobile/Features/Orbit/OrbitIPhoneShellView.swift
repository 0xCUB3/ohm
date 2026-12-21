import SwiftUI
import UIKit

struct OrbitIPhoneShellView: View {
    // MARK: - Types

    private struct BarDragState: Equatable {
        var offset: CGSize = .zero
        var horizontalDelta: CGFloat = 0
        var verticalDelta: CGFloat = 0
        var armedDirection: Int = 0
        var armedAsk = false
    }

    // MARK: - Static Variables

    private static let horizontalCommit: CGFloat = 36
    private static let horizontalPredicted: CGFloat = 84
    private static let verticalAskCommit: CGFloat = 26
    private static let verticalAskPredicted: CGFloat = 72

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    let hasActiveDownloads: Bool
    let isPalettePresented: Bool
    let onOpenPalette: (OrbitCommandPaletteRequest) -> Void
    let onOpenSettings: () -> Void
    let onOpenDevicesSettings: () -> Void
    let onOpenDownloads: () -> Void
    let onPresentAgents: () -> Void
    let onTogglePrivateBrowsing: () -> Void
    let onToggleAdBlockerForTab: (TabStateModel, SiteContentBlockingSwitch) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?

    @Namespace private var barNamespace
    @State private var isTabOverviewPresented = false
    @State private var overviewDetent: PresentationDetent = .large
    @State private var afterOverviewDismiss: (() -> Void)?
    @State private var scrollObserver = OrbitWebViewScrollObserver()
    @State private var isKeyboardVisible = false
    @State private var restingBottomSafeArea: CGFloat = 0
    @GestureState private var barDrag = BarDragState()
    @State private var hapticCount = 0

    private var browser: BrowserStore { model.browser }
    private var pages: MobileBrowserPageStore { model.pages }
    private var spaceAccess: BrowserSpaceAccessController { model.spaceAccess }
    private var activeSpace: SpaceModel? { browser.shownSpace }
    private var isSpaceLocked: Bool { model.selectedSpaceIsLocked }
    private var canAsk: Bool { !isSpaceLocked && !browser.isPrivateBrowsing }
    private var activePage: MobileBrowserPage? { isSpaceLocked ? nil : model.selectedPage }

    private var hasPeekOverlay: Bool {
        transientBrowsing.peekRequests.contains { $0.isSelected(in: browser) }
    }

    private var activePageURL: URL? {
        guard !isSpaceLocked else { return nil }
        return activePage?.live.displayURL ?? browser.shownTab?.url.flatMap(URL.init(string:))
    }

    private var isShowingAsk: Bool { canAsk && browser.shownTab?.nativeView == .ask }
    private var isShowingEmptyState: Bool { browser.shownTab.map(OrbitMobileTokens.isStartSurface) ?? true }

    private var hidesBarForKeyboard: Bool {
        isKeyboardVisible && !isPalettePresented && !isTabOverviewPresented && activePage?.isFindPresented != true
    }

    private var isBarTucked: Bool {
        scrollObserver.isTucked
            && activePage != nil && !isShowingAsk && !isShowingEmptyState
            && !isSpaceLocked
            && !isPalettePresented
            && !isTabOverviewPresented
            && activePage?.isFindPresented != true
    }

    private var cardBottomOverlayInset: CGFloat {
        if hidesBarForKeyboard { return 0 }
        if activePage?.isFindPresented == true { return 56 }
        return isBarTucked ? OrbitMobileTokens.iphoneTuckedHeight + 12 : OrbitMobileTokens.iphoneCapsuleHeight + 18
    }

    // MARK: - Body

    var body: some View {
        let tabs =
            activeSpace.flatMap { spaceAccess.isLocked($0) ? nil : OrbitUnboxedTabListView.orderedTabs(in: $0) } ?? []

        ZStack(alignment: .bottom) {
            Color(uiColor: isShowingEmptyState ? .systemGroupedBackground : .systemBackground)
                .ignoresSafeArea()

            OrbitMobilePageCardView(
                tab: browser.shownTab,
                space: activeSpace,
                page: activePage,
                spaceAccess: spaceAccess,
                isPrivateBrowsing: browser.isPrivateBrowsing,
                cornerRadius: 0,
                bottomOverlayInset: cardBottomOverlayInset,
                systemSafeAreaBottom: hidesBarForKeyboard ? 0 : restingBottomSafeArea,
                askPageContext: isSpaceLocked ? nil : model.askPageContext,
                onOpenPalette: { onOpenPalette(.editLocation("")) },
                onOpenSettings: onOpenSettings,
                onOpenDevicesSettings: onOpenDevicesSettings
            )
            .ignoresSafeArea(isShowingAsk ? .container : .all, edges: .bottom)

            if !isSpaceLocked, let page = activePage, page.isFindPresented {
                OrbitMobileFindPill(
                    page: page,
                    isObscuredByOverlay: isPalettePresented || isTabOverviewPresented || hasPeekOverlay
                )
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
                .zIndex(12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if !hidesBarForKeyboard, !isPalettePresented, activePage?.isFindPresented != true {
                bottomChrome(tabs: tabs)
                    .frame(maxWidth: 334)
                    .padding(.horizontal, 16)
                    .zIndex(10)
            }

            OrbitMobilePeekOverlay(
                browser: browser,
                pages: pages,
                coordinator: transientBrowsing,
                spaceAccess: spaceAccess,
                supportsSplit: false,
                onPromoted: { model.activateSelectedTab() }
            )
            .zIndex(20)
        }
        .background { keyboardGeometryObservers }
        .animation(reduceMotion ? nil : OrbitMobileTokens.pillSpring, value: isBarTucked)
        .animation(reduceMotion ? nil : OrbitMobileTokens.pillSpring, value: hidesBarForKeyboard)
        .sensoryFeedback(.selection, trigger: hapticCount)
        .sensoryFeedback(.selection, trigger: barDrag.armedDirection) { old, new in new != 0 && old != new }
        .sensoryFeedback(.selection, trigger: barDrag.armedAsk) { old, new in new && !old }
        .onChange(of: activePage?.tabID, initial: true) { _, _ in
            scrollObserver.observe(activePage?.webView)
        }
        .onChange(of: isSpaceLocked) { _, locked in
            if locked {
                isTabOverviewPresented = false
                scrollObserver.reveal()
            }
        }
        .sheet(isPresented: $isTabOverviewPresented, onDismiss: runAfterOverviewDismiss) {
            tabOverviewSheet
                .presentationDetents([.medium, .large], selection: $overviewDetent)
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Safari-Style Bottom Chrome

    @ViewBuilder
    private func bottomChrome(tabs: [TabStateModel]) -> some View {
        GlassEffectContainer(spacing: 8) {
            if isBarTucked {
                tuckedPill(tabs: tabs)
                    .glassEffectID("orbit-bottom-pill", in: barNamespace)
            } else {
                HStack(spacing: 8) {
                    Button {
                        activePage?.goBack()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.title3.weight(.medium))
                            .frame(
                                width: OrbitMobileTokens.iphoneCapsuleHeight,
                                height: OrbitMobileTokens.iphoneCapsuleHeight
                            )
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .disabled(activePage?.live.canGoBack != true)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("Back")
                    .contextMenu {
                        if let page = activePage { historyItems(page, forward: false) }
                    }
                    addressPill(tabs: tabs)
                        .glassEffectID("orbit-bottom-pill", in: barNamespace)
                    tabOverviewButton(count: tabs.count)
                        .glassEffectID("orbit-tab-overview", in: barNamespace)
                }
            }
        }
    }

    private func addressPill(tabs: [TabStateModel]) -> some View {
        let isDraggingAsk = canAsk && barDrag.verticalDelta < -10
        let askProgress = isDraggingAsk ? min(1, abs(barDrag.verticalDelta) / Self.verticalAskCommit) : 0
        let hasPageControls = activePage != nil && !isShowingEmptyState && !isShowingAsk
        let hasTrailingControl = hasPageControls || canAsk

        return HStack(spacing: 2) {
            if hasPageControls {
                Menu {
                    pillContextMenu
                } label: {
                    Image(systemName: "doc.text")
                        .font(.body)
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: OrbitMobileTokens.iphoneCapsuleHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Page Menu")
            }
            Button {
                if isSpaceLocked {
                    Task { await model.unlockSelectedSpace() }
                    return
                }
                let currentURL = activePage?.live.displayURL?.absoluteString ?? browser.shownTab?.url ?? ""
                onOpenPalette(
                    isShowingEmptyState || browser.shownTab?.surface == .webPage
                        ? .editLocation(currentURL)
                        : .newTab
                )
            } label: {
                pillCenterLabel(tabs: tabs, isDraggingAsk: isDraggingAsk, askProgress: askProgress)
                    .frame(maxWidth: .infinity, alignment: isShowingEmptyState && !isSpaceLocked ? .leading : .center)
                    .frame(height: OrbitMobileTokens.iphoneCapsuleHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu { pillContextMenu }
            .accessibilityLabel(Text(pillTitle))
            .accessibilityHint(
                isSpaceLocked
                    ? Text("Unlocks Space")
                    : (canAsk ? Text("Opens search. Swipe up to switch to Ask.") : Text("Opens search"))
            )
            .accessibilityActions { barAccessibilityActions(tabs: tabs) }

            OrbitMobileAgentBeadsPill(model: model, onPresentAgents: onPresentAgents)

            if let page = activePage, hasPageControls {
                Button {
                    page.reloadOrStop()
                } label: {
                    Image(systemName: page.live.isLoading ? "xmark" : "arrow.clockwise")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: OrbitMobileTokens.iphoneCapsuleHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(page.live.isLoading ? "Stop" : "Reload")
            } else if canAsk {
                Button {
                    hapticCount += 1
                    onOpenPalette(.ask(attachingPage: activePage != nil))
                } label: {
                    Image(systemName: "sparkles")
                        .font(.body.weight(.medium))
                        .frame(width: 44, height: OrbitMobileTokens.iphoneCapsuleHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Ask Ohm"))
            }
        }
        .padding(.leading, hasPageControls ? 2 : 14)
        .padding(.trailing, hasTrailingControl ? 2 : 14)
        .frame(height: OrbitMobileTokens.iphoneCapsuleHeight)
        .overlay {
            if let page = activePage, page.live.isLoading {
                GeometryReader { proxy in
                    let progress = min(1, max(0.08, page.estimatedProgress))
                    Rectangle()
                        .fill(Color(uiColor: .systemBlue))
                        .frame(
                            width: min(proxy.size.width, max(24, proxy.size.width * progress)),
                            height: 2.5
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: progress)
                }
                .clipShape(.capsule)
                .allowsHitTesting(false)
            }
        }
        .glassEffect(.regular.interactive(), in: .capsule)
        .offset(reduceMotion ? .zero : barDrag.offset)
        .animation(reduceMotion ? nil : OrbitMobileTokens.pillSpring, value: barDrag.offset)
        .gesture(barSwipeGesture(tabs: tabs))
    }

    private func pillCenterLabel(tabs: [TabStateModel], isDraggingAsk: Bool, askProgress: CGFloat) -> some View {
        let dx = barDrag.horizontalDelta
        let dir = dx < 0 ? 1 : -1
        let neighbor = dx == 0 ? nil : adjacentSwipeTab(direction: dir, in: tabs)
        let swipeProgress = neighbor == nil ? 0 : min(1, abs(dx) / Self.horizontalCommit)

        return ZStack {
            if isDraggingAsk {
                Label("Ask", systemImage: "sparkles")
                    .font(.system(size: 15, weight: barDrag.armedAsk ? .semibold : .medium))
                    .foregroundStyle(barDrag.armedAsk ? Color.primary : Color.secondary)
                    .opacity(Double(0.35 + askProgress * 0.65))
            } else {
                HStack(spacing: 10) {
                    if isSpaceLocked {
                        Image(systemName: "lock.fill")
                            .font(.footnote.weight(.medium))
                    } else if isShowingEmptyState {
                        Image(systemName: "magnifyingglass")
                            .font(.body.weight(.medium))
                    } else if browser.isPrivateBrowsing {
                        Image(systemName: "hand.raised.fill")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    Text(pillTitle)
                        .font(isShowingEmptyState || isSpaceLocked ? .subheadline : .body)
                        .foregroundStyle(isShowingEmptyState || isSpaceLocked ? .secondary : .primary)
                        .lineLimit(1)
                }
                .opacity(max(0.22, 1 - Double(swipeProgress) * 0.78))
                .offset(x: reduceMotion ? 0 : (neighbor == nil ? 0 : dx * 0.22))
                .overlay(alignment: dir > 0 ? .trailing : .leading) {
                    if let neighbor, swipeProgress > 0.08 {
                        Text(neighborPreviewTitle(for: neighbor))
                            .font(.system(size: 13, weight: barDrag.armedDirection != 0 ? .medium : .regular))
                            .foregroundStyle(barDrag.armedDirection != 0 ? .primary : .secondary)
                            .lineLimit(1)
                            .opacity(Double(swipeProgress) * 0.9)
                            .offset(
                                x: reduceMotion ? 0 : (dir > 0 ? (1 - swipeProgress) * 14 : -(1 - swipeProgress) * 14))
                    }
                }
                .clipped()
            }
        }
    }

    private func tabOverviewButton(count: Int) -> some View {
        Button {
            guard !isSpaceLocked else { return }
            isTabOverviewPresented = true
        } label: {
            Image(systemName: "square.on.square")
                .font(.title2)
                .foregroundStyle(.primary)
                .frame(width: OrbitMobileTokens.iphoneCapsuleHeight, height: OrbitMobileTokens.iphoneCapsuleHeight)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .contextMenu {
            Button("New Tab", systemImage: "plus", action: model.openNewTab)
                .disabled(isSpaceLocked)
            Button(
                browser.isPrivateBrowsing ? "Exit Private Browsing" : "Private Browsing",
                systemImage: browser.isPrivateBrowsing ? "xmark.circle" : "hand.raised",
                action: onTogglePrivateBrowsing
            )
            if !browser.spaceModels.isEmpty {
                Section("Spaces") { OrbitSpacePicker(model: model) }
            }
        }
        .accessibilityLabel(Text("Tab Overview"))
        .accessibilityValue(
            count > 0 && !isSpaceLocked ? (count == 1 ? Text("1 tab") : Text("\(count) tabs")) : Text(""))
    }

    private func tuckedPill(tabs: [TabStateModel]) -> some View {
        Button {
            scrollObserver.reveal()
        } label: {
            Text(OrbitMobileTokens.displayHost(for: activePageURL) ?? pillTitle)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 16)
                .frame(minWidth: 96, maxWidth: 220)
                .frame(height: OrbitMobileTokens.iphoneTuckedHeight)
                .contentShape(Rectangle().inset(by: -8))
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .offset(reduceMotion ? .zero : barDrag.offset)
        .animation(reduceMotion ? nil : OrbitMobileTokens.pillSpring, value: barDrag.offset)
        .gesture(barSwipeGesture(tabs: tabs))
        .accessibilityLabel(Text(OrbitMobileTokens.displayHost(for: activePageURL) ?? pillTitle))
        .accessibilityHint(Text("Shows navigation bar"))
        .accessibilityActions { barAccessibilityActions(tabs: tabs) }
    }

    // MARK: - Gestures & Accessibility Actions

    @ViewBuilder
    private func barAccessibilityActions(tabs: [TabStateModel]) -> some View {
        if canAsk {
            Button("Switch to Ask") {
                hapticCount += 1
                onOpenPalette(.ask(attachingPage: activePage != nil))
            }
        }
        if !isSpaceLocked {
            Button("Previous Tab") {
                if switchTabBySwipe(direction: -1, in: tabs) { hapticCount += 1 }
            }
            Button("Next Tab") {
                if switchTabBySwipe(direction: 1, in: tabs) { hapticCount += 1 }
            }
            Button("Tab Overview") { if !isSpaceLocked { isTabOverviewPresented = true } }
        }
    }

    private func barSwipeGesture(tabs: [TabStateModel]) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .updating($barDrag) { value, state, transaction in
                transaction.disablesAnimations = true
                let dx = value.translation.width
                let dy = value.translation.height
                if abs(dx) > abs(dy) {
                    let dir = dx < 0 ? 1 : -1
                    let hasNeighbor = adjacentSwipeTab(direction: dir, in: tabs) != nil
                    let clampedX =
                        hasNeighbor
                        ? max(-36, min(36, dx * 0.45))
                        : (dx < 0 ? -1 : 1) * 14 * tanh(abs(dx) / 56)
                    state = BarDragState(
                        offset: CGSize(width: clampedX, height: 0),
                        horizontalDelta: dx,
                        armedDirection: hasNeighbor && abs(dx) >= Self.horizontalCommit ? dir : 0
                    )
                } else if dy < 0 {
                    state = BarDragState(
                        offset: CGSize(width: 0, height: max(-28, dy * 0.45)),
                        verticalDelta: dy,
                        armedAsk: canAsk && abs(dy) >= Self.verticalAskCommit
                    )
                } else {
                    state = BarDragState()
                }
            }
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                let pdx = value.predictedEndTranslation.width
                let pdy = value.predictedEndTranslation.height

                if abs(dy) > abs(dx), dy < -Self.verticalAskCommit || pdy < -Self.verticalAskPredicted {
                    guard canAsk else { return }
                    hapticCount += 1
                    onOpenPalette(.ask(attachingPage: activePage != nil))
                } else if abs(dx) > abs(dy) * 1.2,
                    abs(dx) >= Self.horizontalCommit || abs(pdx) >= Self.horizontalPredicted
                {
                    let dir = (abs(pdx) > abs(dx) ? pdx : dx) < 0 ? 1 : -1
                    let crossedDistance = abs(dx) >= Self.horizontalCommit
                    if switchTabBySwipe(direction: dir, in: tabs), !crossedDistance {
                        hapticCount += 1
                    }
                }
            }
    }

    private func historyItems(_ page: MobileBrowserPage, forward: Bool) -> some View {
        ForEach(forward ? page.forwardHistory : page.backHistory) { item in
            Button {
                guard activePage === page, (forward ? page.forwardHistory : page.backHistory).contains(item) else {
                    return
                }
                page.goToHistory(item)
            } label: {
                Label(item.title, systemImage: "globe")
            }
        }
    }

    @ViewBuilder
    private var pillContextMenu: some View {
        if let page = activePage, page.live.canGoForward {
            Menu {
                historyItems(page, forward: true)
            } label: {
                Label("Forward", systemImage: "arrow.right")
            } primaryAction: {
                if activePage === page { page.goForward() }
            }
        }
        if !isSpaceLocked, let tab = browser.shownTab {
            OrbitMobileTabMenu(
                tab: tab,
                model: model,
                onAskAboutPage: canAsk ? { onOpenPalette(.ask(attachingPage: activePage != nil)) } : nil,
                onFindOnPage: activePage.map { page in { page.presentFind() } }
            )
        }
        if !browser.spaceModels.isEmpty {
            Section("Spaces") { OrbitSpacePicker(model: model) }
        }
    }

    // MARK: - Native Tab Overview Sheet

    private var tabOverviewSheet: some View {
        NavigationStack {
            Group {
                if let space = activeSpace, !spaceAccess.isLocked(space) {
                    let pins = space.shownPins.filter(OrbitMobileTokens.isVisibleMobileTab)
                    OrbitUnboxedTabListView(
                        model: model,
                        space: space,
                        rowHeight: 44,
                        pinnedTabs: pins,
                        favoritesColumns: 4,
                        onSelectTab: { tabID in
                            if space.shownTab(tabID)?.nativeTabContent == .settings {
                                closeOverview { model.selectTab(tabID) }
                            } else {
                                model.selectTab(tabID)
                                isTabOverviewPresented = false
                            }
                        },
                        onCloseTab: { model.closeTab($0) },
                        onNewTab: { closeOverview { model.openNewTab() } },
                        onAskAboutPage: { tab in
                            guard !browser.isPrivateBrowsing else { return }
                            model.selectTab(tab.id)
                            closeOverview {
                                guard canAsk else { return }
                                onOpenPalette(.ask(attachingPage: true))
                            }
                        },
                        onFindOnPage: { tab in
                            model.selectTab(tab.id)
                            closeOverview {
                                guard !isSpaceLocked, pages.activePage?.tabID == tab.id else { return }
                                pages.activePage?.presentFind()
                            }
                        },
                        onToggleAdBlockerForTab: onToggleAdBlockerForTab
                    )
                } else if let space = activeSpace {
                    OrbitMobileLockedSpaceView(space: space, spaceAccess: spaceAccess, cornerRadius: 12)
                        .padding(16)
                } else {
                    ContentUnavailableView("No Open Tabs", systemImage: "square.on.square")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    OrbitSpacePickerButton(
                        model: model,
                        onTogglePrivateBrowsing: {
                            isTabOverviewPresented = false
                            onTogglePrivateBrowsing()
                        }
                    )
                    .orbitSpaceHeaderSwipe(browser: browser) { model.selectSpace($0) }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if hasActiveDownloads {
                        Button("Downloads", systemImage: "arrow.down.circle") {
                            closeOverview(then: onOpenDownloads)
                        }
                    }
                    Button("Settings", systemImage: "gearshape") {
                        closeOverview(then: onOpenSettings)
                    }
                    Button("Done") { isTabOverviewPresented = false }
                        .fontWeight(.semibold)
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("New Tab", systemImage: "plus") {
                        closeOverview { model.openNewTab() }
                    }
                    .disabled(isSpaceLocked)

                }
            }
        }
    }

    // MARK: - Helpers

    private var keyboardGeometryObservers: some View {
        Color.clear
            .ignoresSafeArea(.keyboard)
            .onGeometryChange(for: CGFloat.self) {
                $0.safeAreaInsets.bottom
            } action: {
                restingBottomSafeArea = $0
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                withAnimation(reduceMotion ? nil : OrbitMobileTokens.pillSpring) { isKeyboardVisible = true }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                withAnimation(reduceMotion ? nil : OrbitMobileTokens.pillSpring) { isKeyboardVisible = false }
            }
    }

    private func closeOverview(then action: @escaping () -> Void) {
        guard isTabOverviewPresented else { return }
        afterOverviewDismiss = action
        isTabOverviewPresented = false
    }

    private func runAfterOverviewDismiss() {
        guard let action = afterOverviewDismiss else { return }
        afterOverviewDismiss = nil
        action()
    }

    private func adjacentSwipeTab(direction: Int, in tabs: [TabStateModel]) -> TabStateModel? {
        guard !tabs.isEmpty else { return nil }
        guard let currentID = browser.shownTab?.id,
            let currentIndex = tabs.firstIndex(where: { $0.id == currentID })
        else { return direction > 0 ? tabs.first : tabs.last }
        let targetIndex = currentIndex + direction
        return tabs.indices.contains(targetIndex) ? tabs[targetIndex] : nil
    }

    @discardableResult
    private func switchTabBySwipe(direction: Int, in tabs: [TabStateModel]) -> Bool {
        guard let target = adjacentSwipeTab(direction: direction, in: tabs) else { return false }
        model.showSwipedTab(target.id)
        return true
    }

    private func neighborPreviewTitle(for tab: TabStateModel) -> String {
        if !OrbitMobileTokens.isStartSurface(tab), tab.nativeView != .ask,
            let host = OrbitMobileTokens.displayHost(for: tab.url.flatMap(URL.init(string:)))
        {
            return host
        }
        return OrbitMobileTokens.title(for: tab, ohm: ohm, core: browser.core, lockedSpaceIDs: model.lockedSpaceIDs)
    }

    private var pillTitle: String {
        if isSpaceLocked { return String(localized: "Locked Space") }
        guard let tab = browser.shownTab, !OrbitMobileTokens.isStartSurface(tab) else {
            return String(localized: "Search or Go")
        }
        if tab.nativeView == .ask {
            return OrbitMobileTokens.title(for: tab, ohm: ohm, core: browser.core, lockedSpaceIDs: model.lockedSpaceIDs)
        }
        if let host = OrbitMobileTokens.displayHost(for: activePageURL) { return host }
        if let liveTitle = activePage?.live.title, !liveTitle.isEmpty { return liveTitle }
        return OrbitMobileTokens.title(for: tab, ohm: ohm, core: browser.core, lockedSpaceIDs: model.lockedSpaceIDs)
    }
}
