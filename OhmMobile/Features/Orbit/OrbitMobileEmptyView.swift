import SwiftUI

struct OrbitMobileEmptyView: View {
    // MARK: - Variables

    let space: SpaceModel?
    let spaceAccess: BrowserSpaceAccessController
    let cornerRadius: CGFloat
    var bottomCornerRadius: CGFloat? = nil
    var bottomOverlayInset: CGFloat = 0
    let onTap: () -> Void

    @Environment(OhmKernel.self) private var core: OhmKernel?
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.mobileBrowserCommandContext) private var commandContext
    private var shape: UnevenRoundedRectangle {
        let bottomRadius = bottomCornerRadius ?? cornerRadius
        return UnevenRoundedRectangle(
            topLeadingRadius: cornerRadius,
            bottomLeadingRadius: bottomRadius,
            bottomTrailingRadius: bottomRadius,
            topTrailingRadius: cornerRadius,
            style: .continuous
        )
    }

    // MARK: - Body

    var body: some View {
        Color(uiColor: .systemGroupedBackground)
            .onTapGesture(perform: onTap)
            .overlay {
                let isLocked = space.map(spaceAccess.isLocked) ?? false
                if let commandContext, !isLocked {
                    if commandContext.isPrivateBrowsing {
                        ContentUnavailableView("Private Browsing", systemImage: "eyeglasses")
                            .safeAreaPadding(.bottom, bottomOverlayInset)
                            .allowsHitTesting(false)
                    } else if let space {
                        BrowserStartPage(
                            space: space, access: spaceAccess,
                            spaceForTab: { core?.state.spaceID(forTab: $0) },
                            reopen: { commandContext.reopenArchivedTab($0) },
                            openAsk: { commandContext.openAsk() },
                            bottomOverlayInset: bottomOverlayInset
                        ) {
                            let pins = Array(space.shownPins.prefix(8))
                            if !pins.isEmpty { favoritesGrid(pins) }
                        }
                        .id(space.id)
                    }
                }
            }
            .clipShape(shape)
    }

    // MARK: - Actions - Subviews

    private func favoritesGrid(_ favorites: [TabStateModel]) -> some View {
        let maxColumns = min(favorites.count, 4)
        let columns = [GridItem(.adaptive(minimum: 68, maximum: 82), spacing: 10)]

        return LazyVGrid(columns: columns, spacing: 10) {
            ForEach(favorites) { tab in
                OrbitStartFavoriteTileView(
                    title: tab.displayTitle,
                    cornerRadius: OrbitMobileTokens.ipadFavoriteTileRadius,
                    fill: Color(uiColor: .secondarySystemGroupedBackground),
                    borderColor: Color(uiColor: .separator).opacity(0.45),
                    titleColor: .secondary,
                    action: { commandContext?.selectTab(tab.id) }
                ) {
                    favoriteIcon(for: tab)
                }
            }
        }
        .frame(maxWidth: min(368, CGFloat(maxColumns) * 84))
    }

    @ViewBuilder
    private func favoriteIcon(for tab: TabStateModel) -> some View {
        if let favicons = core?.state.favicons {
            OrbitMobileTabFavicon(
                tab: tab,
                favicons: favicons,
                size: 20,
                cornerRadius: 5
            )
        } else {
            Image(systemName: tab.symbol.isEmpty ? "globe" : tab.symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
        }
    }
}
