import SwiftUI

/// The Start Page of the Space the window shows, or that it browses privately.
struct OrbitMobileEmptyView: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let onTap: () -> Void

    private var browser: BrowserStore { model.browser }

    // MARK: - Body

    var body: some View {
        Color(uiColor: .systemGroupedBackground)
            .onTapGesture(perform: onTap)
            .overlay {
                if browser.isPrivateBrowsing {
                    ContentUnavailableView("Private Browsing", systemImage: "eyeglasses").allowsHitTesting(false)
                } else if let space = browser.shownSpace, !model.selectedSpaceIsLocked {
                    BrowserStartPage(
                        space: space, access: model.spaceAccess,
                        spaceForTab: { browser.core.state.spaceID(forTab: $0) },
                        reopen: { browser.restoreArchivedTab($0) }, openAsk: model.openAskTab
                    ) {
                        let pins = Array(space.shownPins.prefix(8))
                        if !pins.isEmpty { favoritesGrid(pins) }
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
                    fill: Color(uiColor: .secondarySystemGroupedBackground),
                    borderColor: Color(uiColor: .separator).opacity(0.45),
                    titleColor: .secondary,
                    action: { model.selectTab(tab.id) }
                ) {
                    OrbitMobileTabFavicon(
                        tab: tab, favicons: browser.core.state.favicons, size: 20, cornerRadius: 5)
                }
            }
        }
        .frame(maxWidth: min(368, CGFloat(min(favorites.count, 4)) * 84))
    }
}
