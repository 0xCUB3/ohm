import SwiftUI

struct OrbitEmptyWebView: View {
    // MARK: - Variables

    let onOpenCommandPalette: () -> Void
    @Environment(BrowserRootModel.self) private var model: BrowserRootModel?

    // MARK: - Body

    var body: some View {
        Color(nsColor: .windowBackgroundColor)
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
                                spaceForTab: { model.browser.core.state.spaceID(forTab: $0) },
                                reopen: { id in
                                    let assignment = BrowserSpaceRuntimeAssignment(space: space)
                                    if model.browser.restoreArchivedTab(id, matching: assignment) {
                                        model.pages.select()
                                    }
                                },
                                openAsk: {
                                    if model.browser.openAsk() != nil { model.pages.select() }
                                },
                                editSpace: { model.spaceSheet = .edit(space.id) }
                            ) {
                                let pins = Array(space.shownPins.prefix(8))
                                if !pins.isEmpty { OrbitStartFavoritesGrid(tabs: pins, model: model) }
                            }
                            .id(space.id)
                        }
                    }
                }
            }
            .accessibilityIdentifier("orbit-empty-canvas")
    }
}

struct OrbitStartFavoritesGrid: View {
    // MARK: - Variables

    let tabs: [TabStateModel]
    let model: BrowserRootModel

    // MARK: - Body

    var body: some View {
        let columns = Array(repeating: GridItem(.fixed(84), spacing: 10), count: min(tabs.count, 4))
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(tabs) { tab in
                let title = tab.shownTitle(in: model.browser.core.state)
                OrbitStartFavoriteTileView(
                    title: title,
                    cornerRadius: OrbitTokens.favoriteTileRadius,
                    fill: Color(nsColor: .controlBackgroundColor),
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
    }
}
