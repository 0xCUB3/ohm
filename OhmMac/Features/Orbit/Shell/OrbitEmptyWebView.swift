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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(OrbitEmptyWebView.showsFavoritesKey) private var showsFavorites = false

    private static let maxFavorites = 8
    private static let contentWidth: CGFloat = 460

    private var favorites: [TabStateModel] {
        guard showsFavorites, let model, !model.selectedSpaceIsLocked else { return [] }
        return Array((model.browser.shownSpace?.shownPins ?? []).prefix(Self.maxFavorites))
    }

    var body: some View {
        let isDark = (colorScheme == .dark)
        let spaceTint = OrbitWindowBackgroundView.spaceTint(for: model)
        let washColor =
            spaceTint?.opacity(isDark ? 0.11 : 0.08)
            ?? OrbitTokens.emptyCanvasTint(for: colorScheme)
        ZStack {
            ZStack {
                Color(nsColor: .windowBackgroundColor)
                    .opacity(reduceTransparency ? 1 : (isDark ? 0.72 : 0.86))
                if !reduceTransparency {
                    RadialGradient(
                        colors: [washColor, .clear],
                        center: .top,
                        startRadius: 20,
                        endRadius: 520
                    )
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: spaceTint)
            .contentShape(Rectangle())
            .onTapGesture { onOpenCommandPalette() }
            .accessibilityHidden(true)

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
                OrbitStartFavoriteTile(tab: tab, model: model)
            }
        }
    }
}

private struct OrbitStartFavoriteTile: View {
    let tab: TabStateModel
    let model: BrowserRootModel

    @State private var isHovered = false

    var body: some View {
        let title = tab.shownTitle(in: model.browser.core.state)
        Button {
            model.browser.selectTab(tab.id)
            model.pages.select()
        } label: {
            VStack(spacing: 7) {
                OrbitTabFaviconView(
                    tab: tab, favicons: model.browser.core.state.favicons, size: 22, cornerRadius: 5
                )
                .frame(width: 44, height: 44)
                .background {
                    RoundedRectangle(cornerRadius: OrbitTokens.favoriteTileRadius, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                        .overlay {
                            RoundedRectangle(cornerRadius: OrbitTokens.favoriteTileRadius, style: .continuous)
                                .strokeBorder(
                                    Color(nsColor: .separatorColor).opacity(isHovered ? 0.8 : 0.45), lineWidth: 0.5)
                        }
                        .shadow(
                            color: Color.black.opacity(isHovered ? 0.10 : 0.05), radius: isHovered ? 6 : 3, y: 1.5)
                }
                .offset(y: isHovered ? -1.5 : 0)
                Text(verbatim: title)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(width: 84)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(OrbitTokens.microSpring) { isHovered = hovering }
        }
        .help(title)
        .accessibilityLabel(title)
    }
}
