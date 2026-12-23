import SwiftUI
import UIKit

struct OrbitIPhoneShellView: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    let hasActiveDownloads: Bool
    let onTogglePrivateBrowsing: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var scrollObserver = OrbitWebViewScrollObserver()
    @State private var drag = OrbitMobilePageDrag()
    @State private var cardFrames = OrbitMobileCardFrames()
    /// The safe areas with the keyboard down, which the page keeps while the
    /// keyboard comes and goes.
    @State private var safeArea = EdgeInsets()
    @State private var windowControlsHeight: CGFloat = 0

    private var browser: BrowserStore { model.browser }
    private var pages: MobileBrowserPageStore { model.pages }
    private var spaceAccess: BrowserSpaceAccessController { model.spaceAccess }
    private var presentation: BrowserPresentation { model.presentation }
    private var activePage: MobileBrowserPage? { model.selectedSpaceIsLocked ? nil : model.selectedPage }
    private var isShowingEmptyState: Bool { browser.shownTab.map(OrbitMobileTokens.isStartSurface) ?? true }
    private var isShowingOverview: Bool { presentation.surface == .overview }
    /// The tabs are behind the page before the finger lets go of it.
    private var showsTabs: Bool { isShowingOverview || drag.showsTabs }

    /// The bar over the page. It collapses only over a page that scrolls.
    private var bars: BrowserPresentation.Bars {
        let bars = presentation.bars
        return bars == .collapsed && (activePage == nil || isShowingEmptyState) ? .full : bars
    }

    /// A phone on its side has its bar along the top, as Safari's does.
    private var barIsOnTop: Bool { verticalSizeClass == .compact }

    /// Under the field the bar stays where it is, for the field to open out of
    /// and return to. On its side a phone puts the field over the bar instead.
    private var showsBar: Bool {
        switch bars {
        case .full, .collapsed: true
        case .field: !barIsOnTop
        case .hidden: false
        }
    }

    /// Kept while the bar tucks or makes way for the keyboard, so the page
    /// never moves under it.
    private var topBarInset: CGFloat {
        if barIsOnTop { return OrbitMobileTokens.landscapeBarHeight }
        // A narrow iPad window has its controls over the top of the content.
        guard UIDevice.current.userInterfaceIdiom == .pad else { return 0 }
        return max(0, windowControlsHeight - safeArea.top)
    }

    private var pageBottomInset: CGFloat {
        guard !barIsOnTop else { return 0 }
        return switch bars {
        case .full, .field: OrbitMobileTokens.iphoneCapsuleHeight + 18
        case .collapsed: OrbitMobileTokens.iphoneTuckedHeight + 12
        // The page leaves for its card, or gives its bottom to the keyboard.
        case .hidden: isShowingOverview ? OrbitMobileTokens.iphoneCapsuleHeight + 18 : 0
        }
    }

    // MARK: - Body

    var body: some View {
        let tabs =
            browser.shownSpace.flatMap {
                spaceAccess.isLocked($0) ? nil : OrbitUnboxedTabListView.orderedTabs(in: $0)
            } ?? []
        // Past the last tab a swipe makes a new one, unless that one is empty.
        let canAddTab = !isShowingEmptyState && !model.selectedSpaceIsLocked && tabs.last?.id == browser.shownTab?.id

        ZStack(alignment: barIsOnTop ? .top : .bottom) {
            Color(uiColor: .systemGroupedBackground).ignoresSafeArea()

            ZStack {
                if showsTabs {
                    OrbitMobileTabOverview(
                        model: model, hasDownloads: hasActiveDownloads, frames: cardFrames,
                        togglePrivateBrowsing: onTogglePrivateBrowsing
                    )
                    .modifier(OrbitMobileHeldOverview(isHeld: !isShowingOverview))
                    .transition(OrbitMobileOverviewReveal(reduceMotion: reduceMotion))
                }
            }
            .animation(OrbitMobileTokens.pageMotion, value: showsTabs)

            OrbitMobilePageStage(
                model: model,
                tabs: tabs,
                drag: drag,
                isInCard: isShowingOverview,
                canAddTab: canAddTab,
                topBarInset: topBarInset,
                safeArea: safeArea,
                coversBottomSafeArea: !(bars == .hidden && presentation.isKeyboardShown),
                bottomInset: pageBottomInset
            )
            .modifier(
                OrbitMobileStageZoom(
                    frames: cardFrames, pictures: model.tabPictures, tabID: browser.shownTab?.id,
                    isInCard: isShowingOverview))

            ZStack(alignment: .bottom) {
                if showsBar {
                    OrbitIPhoneBar(
                        model: model, tabs: tabs, drag: drag, canAddTab: canAddTab, scroll: scrollObserver,
                        bars: bars, isOnTop: barIsOnTop, onTogglePrivateBrowsing: onTogglePrivateBrowsing
                    )
                    .frame(maxWidth: barIsOnTop ? .infinity : OrbitMobileTokens.iphoneBarWidth)
                    .padding(.horizontal, barIsOnTop ? 8 : 16)
                    .padding(.vertical, barIsOnTop ? 10 : 0)
                    .background {
                        // Along the top it lies over the page's own color, which can be any.
                        if barIsOnTop, activePage != nil, browser.shownTab?.surface == .webPage {
                            Rectangle().fill(.bar).ignoresSafeArea()
                        }
                    }
                    .transition(.opacity)
                }
                if showsTabs {
                    OrbitMobileOverviewBar(model: model)
                        .modifier(OrbitMobileHeldOverview(isHeld: !isShowingOverview))
                        .transition(.opacity)
                }
            }
            .animation(OrbitMobileTokens.pageMotion, value: showsTabs)
            .animation(reduceMotion ? nil : OrbitMobileTokens.tabMotion, value: bars)
            // The field rides up with the keyboard. The bar it came out of stays.
            .frame(maxHeight: .infinity, alignment: barIsOnTop ? .top : .bottom)
            .ignoresSafeArea(.keyboard)
            .zIndex(10)

            OrbitMobilePeekOverlay(
                browser: browser,
                pages: pages,
                coordinator: transientBrowsing,
                spaceAccess: spaceAccess,
                supportsSplit: false,
                onPromoted: { model.pages.select() }
            )
            .zIndex(20)
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.containerCornerInsets.topLeading.height
        } action: {
            windowControlsHeight = $0
        }
        .background {
            Color.clear
                .ignoresSafeArea(.keyboard)
                .onGeometryChange(for: EdgeInsets.self) {
                    $0.safeAreaInsets
                } action: {
                    safeArea = $0
                }
        }
        .onChange(of: drag.showsTabs) { _, showsTabs in cardFrames.isShownAway = showsTabs }
        .onChange(of: activePage?.tabID, initial: true) { _, _ in
            scrollObserver.observe(activePage?.webView)
        }
        .onAppear {
            scrollObserver.isCollapsed = { [model] in model.presentation.bars == .collapsed }
            scrollObserver.settle = { [model] in model.send(.scrolled(isCollapsed: $0)) }
        }
    }
}

/// The tab overview behind a page the finger still has: out of focus, and out
/// of reach until the finger lets go.
private struct OrbitMobileHeldOverview: ViewModifier {
    let isHeld: Bool

    func body(content: Content) -> some View {
        content
            .blur(radius: isHeld ? OrbitMobileTokens.revealBlur : 0)
            .allowsHitTesting(!isHeld)
            .accessibilityHidden(isHeld)
    }
}

/// Puts the page in its card, or back over the window, following where the
/// presentation has it.
private struct OrbitMobileStageZoom: ViewModifier {
    let frames: OrbitMobileCardFrames
    let pictures: MobileTabPictures
    let tabID: UUID?
    let isInCard: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let card = frames.frame(of: tabID)
        content
            .allowsHitTesting(!isInCard)
            .accessibilityHidden(isInCard)
            .animation(reduceMotion ? OrbitMobileTokens.contentMotion : OrbitMobileTokens.pageMotion) {
                $0.modifier(
                    OrbitMobilePageZoom(
                        progress: isInCard ? 1 : 0, card: card,
                        cardIsPictured: tabID == nil || pictures.pendingTabID != tabID,
                        reduceMotion: reduceMotion))
            }
            // Outermost, so the window's edges are what the page is cut to.
            .ignoresSafeArea(.container)
    }
}
