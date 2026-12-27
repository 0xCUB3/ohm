import SwiftUI

struct OrbitEmptyWebView: View {
    // MARK: - Variables

    let onOpenCommandPalette: () -> Void
    @Environment(BrowserRootModel.self) private var model: BrowserRootModel?

    // MARK: - Body

    var body: some View {
        // Private Browsing has nothing to press; a Start Page answers taps on its own blank parts.
        OrbitStartPageGround()
            .contentShape(.rect)
            .onTapGesture(perform: onOpenCommandPalette)
            .overlay {
                if let model {
                    let isLocked = model.browser.shownSpace.map(model.spaceAccess.isLocked) ?? false
                    if !isLocked {
                        if model.browser.isPrivateBrowsing {
                            ContentUnavailableView("Private Browsing", systemImage: "eyeglasses")
                                .allowsHitTesting(false)
                        } else if let space = model.browser.shownSpace {
                            BrowserStartPage(
                                space: space, access: model.spaceAccess,
                                reopen: { id in
                                    let assignment = BrowserSpaceRuntimeAssignment(space: space)
                                    if model.browser.restoreArchivedTab(id, matching: assignment) {
                                        model.pages.select()
                                    }
                                },
                                openAsk: {
                                    if model.browser.openAsk() != nil { model.pages.select() }
                                },
                                open: { url in
                                    if model.browser.openAddress(url, in: space.id) { model.pages.select() }
                                },
                                tapBackground: onOpenCommandPalette
                            ) {
                                OrbitStartFavoritesGrid(tabs: space.shownPins, model: model)
                            }
                            .id(space.id)
                        }
                    }
                }
            }
            .accessibilityIdentifier("orbit-empty-canvas")
    }
}

/// Lets what is behind the window show softly through a light Start Page, as Safari's does. The page's own ground lies
/// over it, so that the page keeps its tone and its words read over anything. A dark one is that ground alone, since
/// what shows through is lighter than the cards, which are to stand above the page.
struct OrbitStartPageGround: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        OrbitVisualEffectRepresentable(material: .underWindowBackground, blendingMode: .behindWindow)
            .overlay { BrowserStartPageCard.ground.opacity(colorScheme == .dark ? 1 : 0.5) }
    }
}

struct OrbitStartFavoritesGrid: View {
    // MARK: - Static Variables

    private static let tileWidth: CGFloat = 84

    // MARK: - Variables

    let tabs: [TabStateModel]
    let model: BrowserRootModel

    // MARK: - Body

    var body: some View {
        let column = GridItem(.adaptive(minimum: Self.tileWidth, maximum: Self.tileWidth), spacing: 10)
        LazyVGrid(columns: [column], spacing: 12) {
            ForEach(tabs) { tab in
                let title = tab.shownTitle(in: model.browser.core.state)
                OrbitStartFavoriteTileView(
                    title: title,
                    cornerRadius: OrbitTokens.favoriteTileRadius,
                    fill: BrowserStartPageCard.surface,
                    borderColor: Color(nsColor: .separatorColor).opacity(0.45),
                    hoveredBorderColor: Color(nsColor: .separatorColor).opacity(0.8),
                    action: {
                        model.browser.selectTab(tab.id)
                        model.pages.select()
                    }
                ) {
                    OrbitTabFaviconView(
                        tab: tab,
                        favicons: model.browser.core.state.favicons,
                        size: 22,
                        cornerRadius: 5
                    )
                }
                .help(title)
            }
        }
        // As many in a row as the window fits, in the middle when there are fewer.
        .frame(maxWidth: CGFloat(tabs.count) * (Self.tileWidth + 10))
    }
}
