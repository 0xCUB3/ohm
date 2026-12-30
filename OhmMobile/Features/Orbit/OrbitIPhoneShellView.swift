import SwiftUI
import UIKit

struct OrbitIPhoneShellView: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    let hasActiveDownloads: Bool
    /// The room the presentation leaves the bar.
    let presentedBars: BrowserPresentation.Bars
    let isKeyboardShown: Bool
    let canAsk: Bool
    let privateBrowsing: MobilePrivateBrowsingSwitch

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var scrollObserver = OrbitWebViewScrollObserver()
    /// The safe areas with the keyboard down, which the page keeps while the
    /// keyboard comes and goes.
    @State private var safeArea = EdgeInsets()
    @State private var windowControlsHeight: CGFloat = 0
    /// Whether the tabs are made and out of sight, which takes too long to do under a finger.
    @State private var hasTabsReady = false

    private var browser: BrowserStore { model.browser }
    private var pages: MobileBrowserPageStore { model.pages }
    private var spaceAccess: BrowserSpaceAccessController { model.spaceAccess }
    private var activePage: MobileBrowserPage? { model.selectedPage }
    private var isShowingEmptyState: Bool { browser.shownTab.map(OrbitMobileTokens.isStartSurface) ?? true }
    private var hidesStartPageForField: Bool { bars == .field && isShowingEmptyState }
    private var overview: OrbitMobileOverviewTransition { model.overview }
    /// The bar over the page. It collapses only over a page that scrolls.
    private var bars: BrowserPresentation.Bars {
        presentedBars == .collapsed && (activePage == nil || isShowingEmptyState) ? .full : presentedBars
    }

    /// A phone on its side has its bar along the top, as Safari's does.
    private var barIsOnTop: Bool { verticalSizeClass == .compact }

    /// Under the field the bar stays where it is, for the field to open out of
    /// and return to. On its side a phone puts the field over the bar instead.
    private var showsBar: Bool {
        if overview.phase == .opening || overview.phase == .closing { return true }
        return switch bars {
        case .full, .collapsed: true
        case .field: !barIsOnTop
        case .hidden: false
        }
    }

    /// Kept while the bar tucks or makes way for the keyboard, so the page
    /// never moves under it.
    private var topBarInset: CGFloat {
        if barIsOnTop {
            return OrbitMobileTokens.landscapeBarHeight
        }
        // A narrow iPad window has its controls over the top of the content.
        guard UIDevice.current.userInterfaceIdiom == .pad else { return 0 }
        return max(0, windowControlsHeight - safeArea.top)
    }

    private var pageBottomInset: CGFloat {
        guard !barIsOnTop else { return 0 }
        return switch bars {
        // Keep WebKit's bottom overlay inset constant across bar collapse so
        // scrolling never resizes or re-insets the page mid-flick.
        case .full, .collapsed, .field: OrbitMobileTokens.iphoneCapsuleHeight + 18
        // The page leaves for its card, or gives its bottom to the keyboard.
        case .hidden: overview.phase.hidesPage ? OrbitMobileTokens.iphoneCapsuleHeight + 18 : 0
        }
    }

    private var stageBackgroundColor: Color {
        if overview.phase.hidesPage || model.selectedSpaceIsLocked {
            return Color(uiColor: .systemGroupedBackground)
        }
        if browser.shownTab?.surface == .webPage, let page = activePage {
            return Color(uiColor: page.underPageColor ?? .systemBackground)
        }
        if OhmAIFeatures.shared.isEnabled, browser.shownTab?.nativeView == .ask {
            return OrbitMobileAskPane.ground
        }
        return Color(uiColor: .systemGroupedBackground)
    }

    // MARK: - Body

    var body: some View {
        let tabs = model.neighboringTabs
        let canAddTab = model.canAddTab(after: tabs)

        ZStack(alignment: barIsOnTop ? .top : .bottom) {
            stageBackgroundColor.ignoresSafeArea()

            if overview.phase != .closed || hasTabsReady {
                OrbitMobileTabOverview(model: model, hasDownloads: hasActiveDownloads)
                    .zIndex(overview.phase.hidesPage ? 5 : 1)
            }

            OrbitMobilePageStage(
                model: model,
                tabs: tabs,
                canAddTab: canAddTab,
                topBarInset: topBarInset,
                safeArea: safeArea,
                coversBottomSafeArea: !(bars == .hidden && isKeyboardShown),
                bottomInset: pageBottomInset
            )
            .background { OrbitMobileOverviewAnchor { overview.pageView = $0 } }
            .ignoresSafeArea(.container)
            .opacity(overview.phase.hidesPage || hidesStartPageForField ? 0 : 1)
            .allowsHitTesting(!overview.phase.hidesPage && !hidesStartPageForField)
            .accessibilityHidden(overview.phase.hidesPage || hidesStartPageForField)
            .animation(reduceMotion ? nil : OrbitMobileTokens.tabMotion, value: hidesStartPageForField)
            .environment(\.orbitPageIsCovered, overview.phase.hidesPage || bars == .field)
            .zIndex(2)

            if showsBar, !barIsOnTop, colorScheme == .dark, !model.selectedSpaceIsLocked,
                let page = activePage, page.live.failure == nil, browser.shownTab?.surface == .webPage
            {
                OrbitIPhoneBottomBarScrim(model: model, scroll: scrollObserver, bars: bars)
                    .modifier(OrbitMobileOverviewFade(overview: overview, opacity: \.pageBarOpacity))
                    .allowsHitTesting(false)
                    .ignoresSafeArea(.container, edges: .bottom)
                    .zIndex(9)
            }

            if showsBar {
                ZStack(alignment: barIsOnTop ? .top : .bottom) {
                    OrbitIPhoneBar(
                        model: model,
                        tabs: tabs,
                        canAddTab: canAddTab,
                        canAsk: canAsk,
                        scroll: scrollObserver,
                        bars: bars,
                        isOnTop: barIsOnTop,
                        privateBrowsing: privateBrowsing
                    )
                    .frame(maxWidth: barIsOnTop ? .infinity : OrbitMobileTokens.iphoneBarWidth)
                    .padding(.horizontal, barIsOnTop ? 8 : 12)
                    .padding(.vertical, barIsOnTop ? 10 : 0)
                    .background {
                        if barIsOnTop, activePage != nil, browser.shownTab?.surface == .webPage {
                            Rectangle().fill(.bar).ignoresSafeArea()
                        }
                    }
                    .modifier(OrbitMobileOverviewFade(overview: overview, opacity: \.pageBarOpacity))
                }
                .allowsHitTesting(!overview.phase.hidesPage)
                .accessibilityHidden(overview.phase.hidesPage)
                .frame(maxHeight: .infinity, alignment: barIsOnTop ? .top : .bottom)
                .ignoresSafeArea(.keyboard)
                .transition(.identity)
                .animation(reduceMotion ? nil : OrbitMobileTokens.tabMotion, value: bars)
                .zIndex(10)
            }

            OrbitMobileOverviewAnchor { overview.hostView = $0 }
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .zIndex(15)

            OrbitMobilePeekOverlay(
                browser: browser,
                pages: pages,
                coordinator: transientBrowsing,
                spaceAccess: spaceAccess,
                supportsSplit: false,
                onPromoted: { model.pages.select() },
                onAsk: { model.showAsk(attaching: model.browser.shownTab?.id, focus: true) }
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
        .task {
            try? await Task.sleep(for: .milliseconds(500))
            hasTabsReady = true
        }
        .onChange(of: activePage?.tabID, initial: true) { _, _ in
            scrollObserver.observe(activePage?.webView)
        }
        .onChange(of: bars == .collapsed, initial: true) { _, isCollapsed in
            scrollObserver.syncCollapsed(isCollapsed)
        }
        .onAppear {
            scrollObserver.isCollapsed = { [model] in model.presentation.bars == .collapsed }
            scrollObserver.settle = { [model] in model.send(.scrolled(isCollapsed: $0)) }
        }
    }
}

/// Compared by what it is given. Left to itself SwiftUI also compares the
/// bytes between its values, which hold nothing and differ from one to the next.
extension OrbitIPhoneShellView: Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model === rhs.model && lhs.transientBrowsing === rhs.transientBrowsing
            && lhs.privateBrowsing === rhs.privateBrowsing && lhs.hasActiveDownloads == rhs.hasActiveDownloads
            && lhs.presentedBars == rhs.presentedBars && lhs.isKeyboardShown == rhs.isKeyboardShown
            && lhs.canAsk == rhs.canAsk
    }
}
