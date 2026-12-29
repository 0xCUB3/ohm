import SwiftUI

/// The Start Page of the Space the window shows, or that it browses privately.
struct OrbitMobileEmptyView: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    /// How much of the bottom the floating bar and the system cover.
    var bottomOverlayInset: CGFloat = 0
    let onTap: () -> Void

    private var browser: BrowserStore { model.browser }

    // MARK: - Body

    var body: some View {
        BrowserStartPageCard.ground
            .onTapGesture(perform: onTap)
            .overlay {
                if browser.isPrivateBrowsing {
                    ContentUnavailableView("Private Browsing", systemImage: "eyeglasses").allowsHitTesting(false)
                } else if let space = browser.shownSpace, !model.selectedSpaceIsLocked {
                    BrowserStartPage(
                        space: space, access: model.spaceAccess,
                        reopen: { browser.restoreArchivedTab($0) }, openAsk: model.askOhm,
                        openChat: { model.showAsk(.chat($0.id)) },
                        onPerformChatAction: { model.perform($0, on: $1) },
                        onShowAllChats: {
                            if model.isWide {
                                model.showAgents()
                            } else {
                                model.send(.openSwitcher(.agents))
                            }
                        },
                        open: { model.open($0.absoluteString, inNewTab: false) },
                        tapBackground: onTap,
                        bottomOverlayInset: bottomOverlayInset,
                        showsPin: OrbitMobileTokens.isVisibleMobileTab
                    ) {
                        favoritesGrid(space.shownPins.filter(OrbitMobileTokens.isVisibleMobileTab))
                    }
                    .id(space.id)
                }
            }
    }

    // MARK: - Actions - Subviews

    private func favoritesGrid(_ favorites: [TabStateModel]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 68, maximum: 82), spacing: 10)], spacing: 10) {
            ForEach(favorites) { tab in
                OrbitStartFavoriteTileView(
                    title: tab.displayTitle,
                    cornerRadius: OrbitMobileTokens.ipadFavoriteTileRadius,
                    fill: BrowserStartPageCard.surface,
                    borderColor: Color(uiColor: .separator).opacity(0.45),
                    titleColor: .secondary,
                    action: { model.selectTab(tab.id) }
                ) {
                    OrbitMobileTabFavicon(
                        tab: tab, favicons: browser.core.state.favicons, size: 20, cornerRadius: 5)
                }
            }
        }
        .frame(maxWidth: CGFloat(favorites.count) * 92)
    }
}
