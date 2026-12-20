import SwiftUI

/// Orbit's signature frosted Empty State (zero-tab or fresh Start Page):
/// inherits the active Space's diagonal atmospheric gradient around a single
/// centered monochrome Ohm emblem, with tactile rounded favorite tiles only
/// when the Space has pinned tabs.
struct OrbitMobileEmptyView: View {
    // MARK: - Variables

    let space: SpaceModel?
    var spaceAccess: BrowserSpaceAccessController? = nil
    let cornerRadius: CGFloat
    var bottomCornerRadius: CGFloat? = nil
    let emblemSize: CGFloat
    let onTap: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(OhmKernel.self) private var core: OhmKernel?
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

    private var isSpaceLocked: Bool {
        guard let space else { return false }
        if let spaceAccess {
            return spaceAccess.isLocked(space)
        }
        guard let core else { return space.settings.requiresAuthentication }
        return OrbitMobileTokens.isSpaceLocked(space, in: core)
    }

    private var favoriteTabs: [TabStateModel] {
        guard let space, !isSpaceLocked else { return [] }
        return space.pinnedTabs.filter(OrbitMobileTokens.isVisibleMobileTab)
    }

    private var spaceTintKey: String? {
        OrbitAtmosphericBackdrop.spaceTintKey(for: isSpaceLocked ? nil : space)
    }

    // MARK: - Body

    var body: some View {
        let favorites = favoriteTabs

        ZStack {
            backdrop
                .contentShape(shape)
                .onTapGesture(perform: onTap)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Empty page"))
                .accessibilityHint(Text("Tap to open the command palette"))
                .accessibilityAddTraits(.isButton)

            VStack(spacing: 28) {
                OrbitOhmEmblem(size: emblemSize)
                    .foregroundStyle(.primary.opacity(0.20))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                if !favorites.isEmpty {
                    favoritesGrid(favorites)
                }
            }
            .padding(.horizontal, 24)
        }
        .clipShape(shape)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: spaceTintKey)
    }

    // MARK: - Subviews

    @ViewBuilder
    private var backdrop: some View {
        OrbitAtmosphericBackdrop(space: isSpaceLocked ? nil : space, ignoresSafeArea: false)
            .overlay {
                if !reduceTransparency {
                    Rectangle()
                        .fill(.ultraThinMaterial)
                        .opacity(colorScheme == .dark ? 0.58 : 0.64)
                }
            }
    }

    private func favoritesGrid(_ favorites: [TabStateModel]) -> some View {
        let maxColumns = min(favorites.count, 4)
        let columns = [GridItem(.adaptive(minimum: 68, maximum: 82), spacing: 10)]

        return LazyVGrid(columns: columns, spacing: 10) {
            ForEach(favorites) { tab in
                OrbitStartFavoriteTileView(
                    title: tab.displayTitle,
                    cornerRadius: OrbitMobileTokens.ipadFavoriteTileRadius,
                    fill: Color(uiColor: .tertiarySystemFill),
                    borderColor: Color(uiColor: .separator),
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
