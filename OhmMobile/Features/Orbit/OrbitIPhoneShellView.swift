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
    @State private var overviewTransition = OrbitMobileOverviewTransition()
    /// The safe areas with the keyboard down, which the page keeps while the
    /// keyboard comes and goes.
    @State private var safeArea = EdgeInsets()
    @State private var windowControlsHeight: CGFloat = 0
    /// Keeps the UIKit overview collection view warm so opening under a finger never stalls.
    @State private var hasTabsReady = false

    private var browser: BrowserStore { model.browser }
    private var pages: MobileBrowserPageStore { model.pages }
    private var spaceAccess: BrowserSpaceAccessController { model.spaceAccess }
    private var presentation: BrowserPresentation { model.presentation }
    private var activePage: MobileBrowserPage? { model.selectedSpaceIsLocked ? nil : model.selectedPage }
    private var isShowingEmptyState: Bool { browser.shownTab.map(OrbitMobileTokens.isStartSurface) ?? true }
    private var isShowingOverview: Bool { presentation.surface == .overview }
    private var overviewVisible: Bool {
        overviewTransition.phase.showsOverviewSurface || drag.showsTabs || isShowingOverview
    }
    private var stageHidden: Bool {
        switch overviewTransition.phase {
        case .opening, .open, .closing: true
        case .closed, .interactive: false
        }
    }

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
        if overviewTransition.phase == .opening || overviewTransition.phase == .closing {
            return true
        }
        return switch bars {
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

            // UIKit tab overview behind the page stage, kept warm after launch.
            if overviewVisible || hasTabsReady {
                OrbitMobileTabOverview(
                    model: model,
                    transition: overviewTransition,
                    hasDownloads: hasActiveDownloads,
                    isPadLayout: false,
                    togglePrivateBrowsing: onTogglePrivateBrowsing
                )
                .zIndex(1)
            }

            // Live page stage (shrinks/slides directly under the finger, hands off to flying snapshot).
            OrbitMobilePageStage(
                model: model,
                tabs: tabs,
                drag: drag,
                overviewTransition: overviewTransition,
                isInCard: isShowingOverview,
                canAddTab: canAddTab,
                topBarInset: topBarInset,
                safeArea: safeArea,
                coversBottomSafeArea: !(bars == .hidden && presentation.isKeyboardShown),
                bottomInset: pageBottomInset
            )
            .background {
                OrbitMobileTransitionAnchor { overviewTransition.pageStageView = $0 }
            }
            .ignoresSafeArea(.container)
            .opacity(stageHidden ? 0 : 1)
            .allowsHitTesting(!stageHidden && !isShowingOverview)
            .accessibilityHidden(stageHidden || isShowingOverview)
            .zIndex(2)

            // Browsing address bar (cross-fades cleanly with overview bars).
            if showsBar {
                OrbitIPhoneBar(
                    model: model,
                    tabs: tabs,
                    drag: drag,
                    overviewTransition: overviewTransition,
                    canAddTab: canAddTab,
                    scroll: scrollObserver,
                    bars: bars,
                    isOnTop: barIsOnTop,
                    onTogglePrivateBrowsing: onTogglePrivateBrowsing
                )
                .frame(maxWidth: barIsOnTop ? .infinity : OrbitMobileTokens.iphoneBarWidth)
                .padding(.horizontal, barIsOnTop ? 8 : 16)
                .padding(.vertical, barIsOnTop ? 10 : 0)
                .background {
                    if barIsOnTop, activePage != nil, browser.shownTab?.surface == .webPage {
                        Rectangle().fill(.bar).ignoresSafeArea()
                    }
                }
                .opacity(Double(overviewTransition.browseBarOpacity))
                .allowsHitTesting(!overviewTransition.phase.isOpenOrOpening)
                .frame(maxHeight: .infinity, alignment: barIsOnTop ? .top : .bottom)
                .ignoresSafeArea(.keyboard)
                .transition(.identity)
                .animation(reduceMotion ? nil : OrbitMobileTokens.tabMotion, value: bars)
                .zIndex(10)
            }

            // Full-screen overlay host where the flying card zoom transition renders.
            OrbitMobileTransitionAnchor { overviewTransition.hostView = $0 }
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .zIndex(15)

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
        .onChange(of: drag.place.lift) { _, _ in
            guard drag.phase == .lifted || drag.phase == .overTabs || drag.phase == .pinched else { return }
            overviewTransition.updateInteractive(progress: drag.liftProgress)
        }
        .onChange(of: drag.phase) { _, phase in
            if phase == .resting && overviewTransition.phase == .interactive {
                overviewTransition.cancelInteractive()
            }
        }
        .onChange(of: isShowingOverview) { _, shown in
            if shown && overviewTransition.phase == .closed {
                overviewTransition.open(model: model)
            } else if !shown && overviewTransition.phase == .open {
                if case .browsing = model.presentation.surface {
                    overviewTransition.close(to: nil, model: model, sendClose: false)
                } else {
                    overviewTransition.dismissImmediately()
                }
            }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(500))
            hasTabsReady = true
        }
        .onChange(of: activePage?.tabID, initial: true) { _, _ in
            scrollObserver.observe(activePage?.webView)
        }
        .onAppear {
            scrollObserver.isCollapsed = { [model] in model.presentation.bars == .collapsed }
            scrollObserver.settle = { [model] in model.send(.scrolled(isCollapsed: $0)) }
        }
    }
}
