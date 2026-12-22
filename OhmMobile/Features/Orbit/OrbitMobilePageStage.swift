import SwiftUI

/// The shown tab's page, filling the window, and the pages either side of it
/// while a swipe along the address bar moves between them.
///
/// Every page keeps one identity from the moment it slides in, so becoming the
/// shown one changes nothing but where it is.
struct OrbitMobilePageStage: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let tabs: [TabStateModel]
    let swipe: OrbitMobileTabSwipe
    let topBarInset: CGFloat
    let safeArea: EdgeInsets
    let coversBottomSafeArea: Bool
    let bottomInset: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width: CGFloat = 0

    private var browser: BrowserStore { model.browser }

    // MARK: - Body

    var body: some View {
        ZStack {
            ForEach(swipe.slots(shown: browser.shownTab, neighbor: neighbor)) { slot in
                page(in: slot)
                    .clipShape(
                        .rect(cornerRadius: swipe.isMoving ? OrbitMobileTokens.pageCornerRadius : 0, style: .continuous)
                    )
                    .modifier(
                        OrbitMobileSlotPlacement(
                            position: slot.side + swipe.travel, length: width + OrbitMobileTokens.pageGap,
                            drawn: slot.side == 0 ? swipe.drawn : nil
                        )
                        .ignoredByLayout()
                    )
                    .transition(.identity)
            }
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            width = $0
        }
    }

    // MARK: - Actions - Pages

    private func page(in slot: OrbitMobileTabSwipe.Slot) -> some View {
        let isShown = slot.side == 0
        let isLocked = model.selectedSpaceIsLocked
        // A tab on the Start Page or in Ask may have a page in memory that shows
        // nothing, and lays out as if it had none.
        let page: MobileBrowserPage? =
            isLocked || slot.tab?.surface != .webPage
            ? nil : isShown ? model.selectedPage : slot.tab.flatMap { model.pages.swipePreviewPage(for: $0.id) }
        let isAsk = slot.tab?.nativeView == .ask && model.presentation.conversation != nil
        // A page back on screen takes WebKit a moment to draw again, and one
        // that isn't in memory has yet to load, so a picture stands in for it.
        let hasPicture = slot.tab.map { model.tabPictures[$0.id] != nil } == true
        let isBlank = (page?.committedNavigationCount ?? 0) == 0 && page?.live.failure == nil
        let awaitsPage =
            slot.tab?.surface == .webPage && !isLocked && (isShown ? isBlank && hasPicture : isBlank || hasPicture)
            && slot.id != swipe.outgoingID

        return ZStack {
            color(of: page, in: slot.tab).ignoresSafeArea()

            if isShown || page != nil || slot.tab?.surface != .webPage {
                OrbitMobilePageCardView(
                    tab: slot.tab,
                    space: browser.shownSpace,
                    page: page,
                    spaceAccess: model.spaceAccess,
                    cornerRadius: 0,
                    bottomOverlayInset: bottomInset,
                    systemSafeAreaTop: safeArea.top + topBarInset,
                    systemSafeAreaBottom: coversBottomSafeArea ? safeArea.bottom : 0,
                    model: model
                )
                // The stage reaches the window's edges. A page takes what covers
                // its top as an inset of its own, and everything else stays clear.
                .padding(.top, page == nil ? safeArea.top + topBarInset : 0)
                .padding(.leading, safeArea.leading)
                .padding(.trailing, safeArea.trailing)
                .ignoresSafeArea(isAsk ? .container : .all, edges: .bottom)
            }

            if awaitsPage, let tab = slot.tab {
                placeholder(for: tab).transition(.opacity)
            }
        }
        .animation(OrbitMobileTokens.contentMotion, value: awaitsPage)
    }

    private func placeholder(for tab: TabStateModel) -> some View {
        Color(uiColor: .systemBackground)
            .overlay(alignment: .top) {
                if let picture = model.tabPictures[tab.id] {
                    Image(uiImage: picture).resizable().scaledToFit()
                } else {
                    OrbitMobileTabFavicon(
                        tab: tab, favicons: browser.core.state.favicons, size: 44, cornerRadius: 10
                    )
                    .frame(maxHeight: .infinity)
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// The page's own color, which reaches past the safe areas around it.
    private func color(of page: MobileBrowserPage?, in tab: TabStateModel?) -> Color {
        guard let page else {
            let isEmpty = tab.map(OrbitMobileTokens.isStartSurface) ?? true
            return Color(uiColor: isEmpty ? .systemGroupedBackground : .systemBackground)
        }
        return Color(uiColor: page.themeColor ?? page.underPageColor ?? .systemBackground)
    }

    private func neighbor(_ direction: Int) -> TabStateModel? {
        OrbitMobileTabSwipe.neighbor(direction, of: browser.shownTab, in: tabs)
    }
}
