import SwiftUI

/// The categories as tiles, over the Spaces whose passwords can be shown.
struct OrbitPasswordsSidebar: View {
    // MARK: - Static Variables

    #if os(macOS)
        private static let spacing: CGFloat = 8
        private static let rowInset: CGFloat = 4
    #else
        private static let spacing: CGFloat = 12
        private static let rowInset: CGFloat = 14
    #endif

    // MARK: - Variables

    @Bindable var model: OrbitPasswordsModel
    /// Shows the list where it follows the sidebar.
    let onOpen: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                LazyVGrid(columns: Array(repeating: GridItem(spacing: Self.spacing), count: 2), spacing: Self.spacing) {
                    ForEach(OrbitPasswordCategory.offered) { category in
                        Button {
                            model.category = category
                            onOpen()
                        } label: {
                            OrbitPasswordCategoryTile(
                                category: category, count: model.count(of: category),
                                isSelected: model.category == category)
                        }
                        .buttonStyle(.plain)
                    }
                }
                if model.browser.spaceModels.count > 1 { spaces }
            }
            .padding(.horizontal, Self.spacing + 4)
            .padding(.vertical, 8)
        }
        #if os(iOS)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Passwords")
        #endif
    }

    // MARK: - Actions - Spaces

    private var spaces: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Spaces")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
                .padding(.bottom, 4)
            VStack(spacing: 0) {
                ForEach(model.browser.spaceModels) { spaceRow($0) }
            }
            #if os(iOS)
                .padding(.vertical, 6)
                .background(
                    Color(uiColor: .secondarySystemGroupedBackground),
                    in: .rect(cornerRadius: OrbitPasswordCategoryTile.radius))
            #endif
        }
    }

    private func spaceRow(_ space: SpaceModel) -> some View {
        Button {
            model.show(space.id)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: space.settings.symbol.nilIfEmpty ?? "circle.grid.2x2")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(.gray, in: .circle)
                Text(verbatim: space.settings.name).lineLimit(1)
                Spacer(minLength: 4)
                if space.id == model.spaceID {
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.secondary)
                } else if model.spaceAccess.isLocked(space) {
                    Image(systemName: "lock.fill").foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, Self.rowInset)
            .padding(.vertical, Self.rowInset * 0.6 + 2)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(space.id == model.spaceID ? .isSelected : [])
    }
}

/// One category: its symbol on its color, how many items it holds, and its name.
private struct OrbitPasswordCategoryTile: View {
    // MARK: - Static Variables

    #if os(macOS)
        private static let badge: CGFloat = 24
        static let radius: CGFloat = 10
    #else
        private static let badge: CGFloat = 32
        static let radius: CGFloat = 18
    #endif

    // MARK: - Variables

    let category: OrbitPasswordCategory
    let count: Int
    let isSelected: Bool

    /// Whether the tile wears its color, which only a list beside it explains.
    private var isFilled: Bool {
        #if os(macOS)
            isSelected
        #else
            isSelected && horizontalSizeClass == .regular
        #endif
    }

    #if os(iOS)
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    private var ground: AnyShapeStyle {
        #if os(macOS)
            AnyShapeStyle(.quaternary.opacity(0.7))
        #else
            AnyShapeStyle(Color(uiColor: .secondarySystemGroupedBackground))
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top) {
                Image(systemName: category.symbol)
                    .font(.system(size: Self.badge * 0.5, weight: .semibold))
                    .foregroundStyle(isFilled ? category.tint : .white)
                    .frame(width: Self.badge, height: Self.badge)
                    .background(isFilled ? .white : category.tint, in: .circle)
                Spacer(minLength: 4)
                Text(count, format: .number)
                    #if os(macOS)
                        .font(.title3)
                    #else
                        .font(.title2.weight(.semibold))
                    #endif
                    .monospacedDigit()
                    .foregroundStyle(isFilled ? AnyShapeStyle(.white.opacity(0.75)) : AnyShapeStyle(.secondary))
            }
            Text(category.title)
                #if os(macOS)
                    .font(.system(size: 13, weight: .medium))
                #else
                    .font(.headline)
                #endif
                .foregroundStyle(isFilled ? .white : .primary)
        }
        .padding(Self.radius * 0.8)
        .background(isFilled ? AnyShapeStyle(category.tint) : ground, in: .rect(cornerRadius: Self.radius))
        .contentShape(.rect(cornerRadius: Self.radius))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(category.title))
        .accessibilityValue("\(count) items")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
