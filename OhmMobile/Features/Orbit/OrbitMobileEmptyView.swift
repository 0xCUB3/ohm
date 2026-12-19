import SwiftUI

/// Orbit's signature frosted Empty State (zero-tab or fresh Start Page):
/// inherits the active Space's diagonal atmospheric gradient around a single
/// centered monochrome Ohm emblem, with tactile rounded favorite tiles only
/// when the Space has pinned tabs.
struct OrbitMobileEmptyView: View {
    // MARK: - Variables

    let space: SpaceModel?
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
        guard let space, space.settings.requiresAuthentication else { return false }
        return core?.state.spaceAccess.first { $0.key.spaceID == space.id }?.value.isUnlocked != true
    }

    private var favoriteTabs: [TabStateModel] {
        guard let space, !isSpaceLocked else { return [] }
        return space.pinnedTabs.filter(OrbitMobileTokens.isVisibleMobileTab)
    }

    private var activeSpaceTint: Color? {
        guard let space, !isSpaceLocked else { return nil }
        let color = space.settings.look.primaryColor
        return Color(red: color.red, green: color.green, blue: color.blue)
    }

    private var spaceTintKey: String? {
        guard let space, !isSpaceLocked else { return nil }
        let color = space.settings.look.primaryColor
        return "\(space.id.uuidString):\(color.red),\(color.green),\(color.blue)"
    }

    // MARK: - Body

    var body: some View {
        let palette = OrbitMobilePalette(colorScheme: colorScheme)
        let tint = activeSpaceTint
        let favorites = favoriteTabs

        ZStack {
            backdrop(palette: palette, tint: tint)
                .contentShape(shape)
                .onTapGesture(perform: onTap)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Empty page"))
                .accessibilityHint(Text("Tap to open the command palette"))
                .accessibilityAddTraits(.isButton)

            VStack(spacing: 28) {
                OrbitOhmEmblem(size: emblemSize)
                    .foregroundStyle(palette.primaryText.opacity(0.20))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                if !favorites.isEmpty {
                    favoritesGrid(favorites, palette: palette)
                }
            }
            .padding(.horizontal, 24)
        }
        .clipShape(shape)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: spaceTintKey)
    }

    // MARK: - Subviews

    @ViewBuilder
    private func backdrop(palette: OrbitMobilePalette, tint: Color?) -> some View {
        if reduceTransparency {
            shape.fill(
                palette.isDark
                    ? Color(red: 32 / 255, green: 32 / 255, blue: 36 / 255)
                    : Color(red: 248 / 255, green: 247 / 255, blue: 244 / 255)
            )
        } else {
            ZStack {
                LinearGradient(
                    colors: palette.isDark
                        ? [
                            Color(red: 30 / 255, green: 30 / 255, blue: 34 / 255),
                            Color(red: 36 / 255, green: 35 / 255, blue: 40 / 255),
                        ]
                        : [
                            Color(red: 238 / 255, green: 236 / 255, blue: 232 / 255),
                            Color(red: 245 / 255, green: 244 / 255, blue: 240 / 255),
                        ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                if let tint {
                    RadialGradient(
                        colors: [
                            tint.opacity(palette.isDark ? 0.22 : 0.16),
                            tint.opacity(0),
                        ],
                        center: .topLeading,
                        startRadius: 16,
                        endRadius: 520
                    )
                }

                LinearGradient(
                    colors: [
                        Color.white.opacity(palette.isDark ? 0.035 : 0.20),
                        Color.clear,
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                Rectangle()
                    .fill(.ultraThinMaterial)
                    .opacity(palette.isDark ? 0.58 : 0.64)
            }
        }
    }

    private func favoritesGrid(_ favorites: [TabStateModel], palette: OrbitMobilePalette) -> some View {
        let maxColumns = min(favorites.count, 4)
        let columns = [GridItem(.adaptive(minimum: 68, maximum: 82), spacing: 10)]

        return LazyVGrid(columns: columns, spacing: 10) {
            ForEach(favorites) { tab in
                Button {
                    commandContext?.selectTab(tab.id)
                } label: {
                    VStack(spacing: 6) {
                        favoriteIcon(for: tab, palette: palette)
                        Text(tab.displayTitle)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity)
                    .frame(height: 64)
                    .background(
                        RoundedRectangle(cornerRadius: OrbitMobileTokens.ipadFavoriteTileRadius + 2, style: .continuous)
                            .fill(palette.subtleControlFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: OrbitMobileTokens.ipadFavoriteTileRadius + 2, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: 0.5)
                    )
                }
                .buttonStyle(OrbitStartPageTileButtonStyle(reduceMotion: reduceMotion))
                .accessibilityLabel(Text(tab.displayTitle))
            }
        }
        .frame(maxWidth: min(368, CGFloat(maxColumns) * 84))
    }

    @ViewBuilder
    private func favoriteIcon(for tab: TabStateModel, palette: OrbitMobilePalette) -> some View {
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
                .foregroundStyle(palette.secondaryText)
                .frame(width: 20, height: 20)
        }
    }
}

private struct OrbitStartPageTileButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1.0)
            .opacity(configuration.isPressed ? 0.78 : 1.0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}
