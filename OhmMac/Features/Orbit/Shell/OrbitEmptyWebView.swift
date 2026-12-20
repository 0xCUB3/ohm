import AppKit
import SwiftUI

/// Orbit's calm blank canvas: serene empty window background by default so the
/// floating Command Bar is the single launcher with zero duplicate search pill
/// or feed clutter. Optional favorites grid can be enabled in Settings.
///
/// Clicking the empty surface opens the Command Palette.
struct OrbitEmptyWebView: View {
    static let showsFavoritesKey = "ohm.emptyPage.showsFavorites"

    let onOpenCommandPalette: () -> Void

    @Environment(BrowserRootModel.self) private var model: BrowserRootModel?
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(OrbitEmptyWebView.showsFavoritesKey) private var showsFavorites = false

    private static let maxFavorites = 8
    private static let contentWidth: CGFloat = 460

    private var favorites: [TabStateModel] {
        guard showsFavorites, let model, !model.selectedSpaceIsLocked else { return [] }
        return Array((model.browser.shownSpace?.shownPins ?? []).prefix(Self.maxFavorites))
    }

    var body: some View {
        ZStack {
            Button(action: onOpenCommandPalette) {
                OrbitSpaceAtmosphere(style: .canvas, spaceTint: model?.activeSpaceTint)
                    .contentShape(Rectangle())
            }
            .buttonStyle(OrbitPressButtonStyle(pressedScale: 1.0))
            .accessibilityLabel("Open Command Bar")
            .accessibilityHint("Press Command-K to open the Command Bar")

            let shownFavorites = self.favorites
            if let model, !shownFavorites.isEmpty {
                OrbitStartFavoritesGrid(tabs: shownFavorites, model: model)
                    .frame(maxWidth: Self.contentWidth)
                    .padding(.horizontal, 32)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous)
                .strokeBorder(OrbitTokens.hairlineDivider(for: colorScheme), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .shadow(color: OrbitTokens.webCardShadow(for: colorScheme), radius: 4, y: 1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Blank Page")
        .accessibilityIdentifier("orbit-empty-canvas")
    }
}

// MARK: - Optional Favorites

struct OrbitStartFavoritesGrid: View {
    let tabs: [TabStateModel]
    let model: BrowserRootModel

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
                        tab: tab, favicons: model.browser.core.state.favicons, size: 22, cornerRadius: 5)
                }
                .help(title)
            }
        }
    }
}
