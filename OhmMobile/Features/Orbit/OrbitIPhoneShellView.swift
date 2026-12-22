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
    let onTogglePrivateBrowsing: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @Namespace private var barNamespace
    @State private var scrollObserver = OrbitWebViewScrollObserver()
    @State private var restingBottomSafeArea: CGFloat = 0
    @State private var topSafeArea: CGFloat = 0
    @State private var windowControlsHeight: CGFloat = 0
    @GestureState private var barDrag = BarDragState()
    @State private var hapticCount = 0

    private var browser: BrowserStore { model.browser }
    private var pages: MobileBrowserPageStore { model.pages }
    private var spaceAccess: BrowserSpaceAccessController { model.spaceAccess }
    private var activeSpace: SpaceModel? { browser.shownSpace }
    private var isSpaceLocked: Bool { model.selectedSpaceIsLocked }
    private var presentation: BrowserPresentation { model.presentation }
    private var canAsk: Bool { presentation.conversation != nil }
    private var activePage: MobileBrowserPage? { isSpaceLocked ? nil : model.selectedPage }

    private var activePageURL: URL? {
        guard !isSpaceLocked else { return nil }
        return activePage?.live.displayURL ?? browser.shownTab?.url.flatMap(URL.init(string:))
    }

    private var isShowingAsk: Bool { canAsk && browser.shownTab?.nativeView == .ask }
    private var isShowingEmptyState: Bool { browser.shownTab.map(OrbitMobileTokens.isStartSurface) ?? true }

    /// The bar over the page. It collapses only over a page that scrolls.
    private var bars: BrowserPresentation.Bars {
        let bars = presentation.bars
        return bars == .collapsed && (activePage == nil || isShowingEmptyState) ? .full : bars
    }

    /// A phone on its side has its bar along the top, as Safari's does.
    private var barIsOnTop: Bool { verticalSizeClass == .compact }

    private var barHeight: CGFloat {
        barIsOnTop ? OrbitMobileTokens.ipadFieldHeight : OrbitMobileTokens.iphoneCapsuleHeight
    }

    /// Kept while the bar tucks or makes way for the keyboard, so the page
    /// never moves under it.
    private var topBarInset: CGFloat {
        if barIsOnTop { return OrbitMobileTokens.landscapeBarHeight }
        // A narrow iPad window has its controls over the top of the content.
        guard UIDevice.current.userInterfaceIdiom == .pad else { return 0 }
        return max(0, windowControlsHeight - topSafeArea)
    }

    private var cardBottomOverlayInset: CGFloat {
        guard !barIsOnTop else { return 0 }
        return switch bars {
        case .full, .field: barHeight + 18
        case .collapsed: OrbitMobileTokens.iphoneTuckedHeight + 12
        case .hidden: 0
        }
    }

    /// The page's own color, which reaches past the safe areas around it.
    private var stageColor: Color {
        guard let page = activePage else {
            return Color(uiColor: isShowingEmptyState ? .systemGroupedBackground : .systemBackground)
        }
        return Color(uiColor: page.themeColor ?? page.underPageColor ?? .systemBackground)
    }

    // MARK: - Body

    var body: some View {
        let tabs =
            activeSpace.flatMap { spaceAccess.isLocked($0) ? nil : OrbitUnboxedTabListView.orderedTabs(in: $0) } ?? []

        ZStack(alignment: barIsOnTop ? .top : .bottom) {
            stageColor.ignoresSafeArea()

            OrbitMobilePageCardView(
                tab: browser.shownTab,
                space: activeSpace,
                page: activePage,
                spaceAccess: spaceAccess,
                cornerRadius: 0,
                bottomOverlayInset: cardBottomOverlayInset,
                systemSafeAreaTop: topSafeArea + topBarInset,
                systemSafeAreaBottom: bars == .hidden && presentation.isKeyboardShown ? 0 : restingBottomSafeArea,
                model: model
            )
            .safeAreaPadding(.top, activePage == nil ? topBarInset : 0)
            .ignoresSafeArea(isShowingAsk ? .container : .all, edges: .bottom)
            .ignoresSafeArea(.container, edges: activePage == nil ? [] : .top)

            if bars == .full || bars == .collapsed {
                chrome(tabs: tabs)
                    .frame(maxWidth: barIsOnTop ? .infinity : OrbitMobileTokens.iphoneBarWidth)
                    .padding(.horizontal, barIsOnTop ? 8 : 16)
                    .padding(.top, barIsOnTop ? 10 : 0)
                    .offset(y: bars == .collapsed && !barIsOnTop ? OrbitMobileTokens.iphoneTuckedDrop : 0)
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
        .onGeometryChange(for: CGFloat.self) {
            $0.safeAreaInsets.top
        } action: {
            topSafeArea = $0
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.containerCornerInsets.topLeading.height
        } action: {
            windowControlsHeight = $0
        }
        .background { bottomSafeAreaObserver }
        .animation(reduceMotion ? nil : OrbitMobileTokens.pillSpring, value: bars)
        .sensoryFeedback(.selection, trigger: hapticCount)
        .sensoryFeedback(.selection, trigger: barDrag.armedDirection) { old, new in new != 0 && old != new }
        .sensoryFeedback(.selection, trigger: barDrag.armedAsk) { old, new in new && !old }
        .onChange(of: activePage?.tabID, initial: true) { _, _ in
            scrollObserver.observe(activePage?.webView)
        }
        .onChange(of: scrollObserver.isTucked) { _, isTucked in model.send(.scrolled(isCollapsed: isTucked)) }
        .overlay {
            if presentation.surface == .overview {
                OrbitMobileTabOverview(
                    model: model, hasDownloads: hasActiveDownloads, togglePrivateBrowsing: onTogglePrivateBrowsing)
            }
        }
    }

    // MARK: - Actions - Bar

    private func chrome(tabs: [TabStateModel]) -> some View {
        GlassEffectContainer(spacing: 8) {
            if bars == .collapsed {
                tuckedPill(tabs: tabs)
                    .glassEffectID("orbit-bottom-pill", in: barNamespace)
            } else if barIsOnTop {
                ZStack {
                    HStack {
                        backButton
                        Spacer()
                        HStack(spacing: 0) {
                            if canAsk {
                                Button("Ask Ohm", systemImage: "sparkles", action: model.startAsking)
                                    .frame(width: barHeight, height: barHeight)
                                    .contentShape(.rect)
                            }
                            Button("New Tab", systemImage: "plus", action: model.openNewTabAndSearch)
                                .frame(width: barHeight, height: barHeight)
                                .contentShape(.rect)
                                .disabled(isSpaceLocked)
                            tabsButton(count: tabs.count)
                        }
                        .labelStyle(.iconOnly)
                        .font(.title3)
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .capsule)
                    }
                    addressPill(tabs: tabs).frame(width: 318)
                }
            } else {
                HStack(spacing: 8) {
                    backButton
                    addressPill(tabs: tabs)
                        .glassEffectID("orbit-bottom-pill", in: barNamespace)
                    tabsButton(count: tabs.count)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .glassEffectID("orbit-tab-overview", in: barNamespace)
                }
            }
        }
    }

    private var backButton: some View {
        Button {
            activePage?.goBack()
        } label: {
            Image(systemName: "chevron.left")
                .font(.title3.weight(.medium))
                .frame(width: barHeight, height: barHeight)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(activePage?.live.canGoBack != true)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("Back")
        .contextMenu {
            if let page = activePage { historyItems(page, forward: false) }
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
                    Image(systemName: activePage?.readerModeState.canToggle == true ? "line.3.horizontal" : "text.page")
                        .font(.body)
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: barHeight)
                        .contentShape(Rectangle())
                }
                .menuOrder(.fixed)
                .buttonStyle(.plain)
                .accessibilityLabel("Page Menu")
            }
            Button {
                if isSpaceLocked {
                    Task { await model.unlockSelectedSpace() }
                    return
                }
                model.editAddress()
            } label: {
                pillCenterLabel(tabs: tabs, isDraggingAsk: isDraggingAsk, askProgress: askProgress)
                    .frame(maxWidth: .infinity, alignment: isShowingEmptyState && !isSpaceLocked ? .leading : .center)
                    .frame(height: barHeight)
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

            OrbitMobileAgentBeadsPill(model: model, onPresentAgents: { model.send(.present(.agents)) })

            if let page = activePage, hasPageControls {
                Button {
                    page.reloadOrStop()
                } label: {
                    Image(systemName: page.live.isLoading ? "xmark" : "arrow.clockwise")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: barHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(page.live.isLoading ? "Stop" : "Reload")
            } else if canAsk {
                Button {
                    hapticCount += 1
                    model.startAsking()
                } label: {
                    Image(systemName: "sparkles")
                        .font(.body.weight(.medium))
                        .frame(width: 44, height: barHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Ask Ohm"))
            }
        }
        .padding(.leading, hasPageControls ? 2 : 14)
        .padding(.trailing, hasTrailingControl ? 2 : 14)
        .frame(height: barHeight)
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

    private func tabsButton(count: Int) -> some View {
        Button {
            guard !isSpaceLocked else { return }
            model.send(.showOverview)
        } label: {
            Image(systemName: "square.on.square")
                .font(.title2)
                .foregroundStyle(.primary)
                .frame(width: barHeight, height: barHeight)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("New Tab", systemImage: "plus", action: model.openNewTabAndSearch)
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
            model.send(.scrolled(isCollapsed: false))
        } label: {
            Text(OrbitMobileTokens.displayHost(for: activePageURL) ?? pillTitle)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .padding(.horizontal, 18)
                .frame(maxWidth: 240)
                .fixedSize(horizontal: true, vertical: false)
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
                model.startAsking()
            }
        }
        if !isSpaceLocked {
            Button("Previous Tab") {
                if switchTabBySwipe(direction: -1, in: tabs) { hapticCount += 1 }
            }
            Button("Next Tab") {
                if switchTabBySwipe(direction: 1, in: tabs) { hapticCount += 1 }
            }
            Button("Tab Overview") { model.send(.showOverview) }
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
                    model.startAsking()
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
                onAskAboutPage: canAsk ? { model.startAsking() } : nil,
                onFindOnPage: activePage == nil ? nil : { model.findOnPage() }
            )
        }
        if !browser.spaceModels.isEmpty {
            Section("Spaces") { OrbitSpacePicker(model: model) }
        }
    }

    // MARK: - Helpers

    /// The bottom safe area with the keyboard down, which the page keeps while
    /// the keyboard comes and goes.
    private var bottomSafeAreaObserver: some View {
        Color.clear
            .ignoresSafeArea(.keyboard)
            .onGeometryChange(for: CGFloat.self) {
                $0.safeAreaInsets.bottom
            } action: {
                restingBottomSafeArea = $0
            }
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
        return OrbitMobileTokens.title(for: tab, chat: model.shownChat)
    }

    private var pillTitle: String {
        if isSpaceLocked { return String(localized: "Locked Space") }
        guard let tab = browser.shownTab, !OrbitMobileTokens.isStartSurface(tab) else {
            return String(localized: "Search or Go")
        }
        if tab.nativeView == .ask {
            return OrbitMobileTokens.title(for: tab, chat: model.shownChat)
        }
        if let host = OrbitMobileTokens.displayHost(for: activePageURL) { return host }
        if let liveTitle = activePage?.live.title, !liveTitle.isEmpty { return liveTitle }
        return OrbitMobileTokens.title(for: tab, chat: model.shownChat)
    }
}
