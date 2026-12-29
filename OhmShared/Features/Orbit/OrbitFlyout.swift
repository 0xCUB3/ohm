import SwiftUI

/// Shared layout tokens and selection fills for value-picker and action flyouts.
enum OrbitFlyout {
    // MARK: - Static Variables

    #if os(macOS)
        /// The corner macOS gives a popover, which the rows follow from inside it.
        static let popoverRadius: CGFloat = if #available(macOS 26, *) { 20 } else { 12 }
        static let rowHeight: CGFloat = 28
        static let inset: CGFloat = if #available(macOS 26, *) { 8 } else { 6 }
        static let rowRadius: CGFloat = popoverRadius - inset
        static let selectionOpacity: Double = 0.15
        static let railInset: CGFloat = inset
        static let railTile: (height: CGFloat, radius: CGFloat) = (32, rowRadius)
        static let railWidth: CGFloat = railTile.height + 2 * railInset
        /// Shared height for the rail's Favorites band and the search bar beside it so their dividers meet cleanly.
        static let headerHeight: CGFloat = railTile.height + 2 * railInset
        static let pickerHeight: CGFloat = 292
        static let leadingIconWidth: CGFloat = 16
        static let starWidth: CGFloat = 16
    #else
        static let rowHeight: CGFloat = 44
        static let inset: CGFloat = 6
        static let rowRadius: CGFloat = 12
        static let selectionOpacity: Double = 0.18
        static let railWidth: CGFloat = 64
        /// Round and well inside, so the popover's own corner doesn't cut it.
        static let railInset: CGFloat = 10
        static let railTile: (height: CGFloat, radius: CGFloat) = (44, 22)
        static let headerHeight: CGFloat = 52
        static let pickerHeight: CGFloat = 330
        static let leadingIconWidth: CGFloat = 22
        static let starWidth: CGFloat = 24
    #endif
    static let favoriteStarColor = Color(
        red: Tincture.gold.color.red, green: Tincture.gold.color.green, blue: Tincture.gold.color.blue)

    static func selectionFill(accent: Color) -> Color {
        accent.opacity(selectionOpacity)
    }

    static var hoverFill: Color {
        Color.primary.opacity(0.07)
    }

    /// Steps cyclically through `items` from `currentID` for arrow-key navigation.
    static func steppedID<ID: Equatable>(by step: Int, from currentID: ID?, in items: [ID]) -> ID? {
        guard let index = items.firstIndex(where: { $0 == currentID }) else { return nil }
        return items[(index + step + items.count) % items.count]
    }
}

/// Shared shell for searchable Orbit pickers with an optional left icon rail and keyboard navigation.
struct OrbitFlyoutRailPicker<Rail: View, Content: View>: View {
    // MARK: - Variables

    let showsRail: Bool
    let width: CGFloat
    let height: CGFloat
    let searchPrompt: LocalizedStringKey
    @Binding var query: String
    @Binding var isSubmitting: Bool
    let onClearHighlight: () -> Void
    let onStepChoice: (Int) -> KeyPress.Result
    let onStepShelf: (Int) -> KeyPress.Result
    let onDismiss: () -> Void
    @ViewBuilder let rail: () -> Rail
    @ViewBuilder let content: () -> Content

    @FocusState private var isSearching: Bool
    @Environment(\.colorScheme) private var colorScheme

    // MARK: - Body

    var body: some View {
        HStack(spacing: 0) {
            if showsRail {
                rail()
                Divider()
            }
            VStack(spacing: 0) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: OrbitFlyout.leadingIconWidth)
                        .accessibilityHidden(true)
                    TextField(searchPrompt, text: $query)
                        .textFieldStyle(.plain)
                        .focused($isSearching)
                        .autocorrectionDisabled()
                        #if os(iOS)
                            .textInputAutocapitalization(.never)
                        #endif
                        .onSubmit { isSubmitting = true }
                        .onKeyPress(.downArrow) { onStepChoice(1) }
                        .onKeyPress(.upArrow) { onStepChoice(-1) }
                        .onKeyPress(.leftArrow) { showsRail ? onStepShelf(-1) : .ignored }
                        .onKeyPress(.rightArrow) { showsRail ? onStepShelf(1) : .ignored }
                    if !query.isEmpty {
                        Button("Clear Search", systemImage: "xmark.circle.fill") { query = "" }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .foregroundStyle(.tertiary)
                            .help("Clear Search")
                    }
                }
                .padding(.leading, OrbitFlyout.inset + 10)
                .padding(.trailing, OrbitFlyout.inset + 6)
                .frame(height: OrbitFlyout.headerHeight)
                .contentShape(.rect)
                .onTapGesture { isSearching = true }
                Divider()
                content()
            }
        }
        .onChange(of: query) { onClearHighlight() }
        #if os(macOS)
            .frame(width: width, height: height)
            .overlay {
                RoundedRectangle(cornerRadius: OrbitFlyout.popoverRadius, style: .continuous)
                .strokeBorder(
                    colorScheme == .dark
                        ? Color.white.opacity(0.14) : Color.black.opacity(0.10),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
            }
            .onAppear { isSearching = true }
            .onExitCommand { onDismiss() }
        #else
            // Shorter where a tall message field leaves less room over it, so the search and favorites stay in sight.
            .frame(
                minWidth: 280, idealWidth: width, maxWidth: width,
                minHeight: 180, idealHeight: height, maxHeight: height
            )
            .onKeyPress(.escape) {
                onDismiss()
                return .handled
            }
        #endif
    }
}

/// Left icon rail shared by the Ask folder and model pickers: favorites button, scrollable items, optional footer.
struct OrbitFlyoutRail<Items: View, Footer: View>: View {
    // MARK: - Variables

    let isFavoritesSelected: Bool
    let onSelectFavorites: () -> Void
    @ViewBuilder let items: () -> Items
    @ViewBuilder let footer: () -> Footer

    // MARK: - Initializers

    init(
        isFavoritesSelected: Bool,
        onSelectFavorites: @escaping () -> Void,
        @ViewBuilder items: @escaping () -> Items,
        @ViewBuilder footer: @escaping () -> Footer = { EmptyView() }
    ) {
        self.isFavoritesSelected = isFavoritesSelected
        self.onSelectFavorites = onSelectFavorites
        self.items = items
        self.footer = footer
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            OrbitFlyoutRailTile(
                title: String(localized: "Favorites"), isSelected: isFavoritesSelected, action: onSelectFavorites
            ) {
                Image(systemName: "star.fill")
                    .foregroundStyle(isFavoritesSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            }
            .frame(height: OrbitFlyout.headerHeight)
            Divider().padding(.horizontal, 8)
            ScrollView(showsIndicators: false) {
                VStack(spacing: 4) {
                    items()
                }
                .padding(.vertical, 6)
            }
            footer()
        }
        .frame(width: OrbitFlyout.railWidth)
    }
}

/// One selectable icon tile inside an `OrbitFlyoutRail`.
struct OrbitFlyoutRailTile<Icon: View>: View {
    // MARK: - Variables

    let title: String
    let isSelected: Bool
    let action: () -> Void
    @ViewBuilder let icon: () -> Icon

    @Environment(\.ohmAccent) private var ohmAccent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var tileShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: OrbitFlyout.railTile.radius, style: .continuous)
    }

    // MARK: - Body

    var body: some View {
        Button(action: action) {
            icon()
                .frame(width: OrbitFlyout.railWidth - 2 * OrbitFlyout.railInset, height: OrbitFlyout.railTile.height)
                .background(
                    isSelected
                        ? AnyShapeStyle(OrbitFlyout.selectionFill(accent: ohmAccent))
                        : isHovered ? AnyShapeStyle(OrbitFlyout.hoverFill) : AnyShapeStyle(.clear),
                    in: tileShape
                )
                .contentShape(tileShape)
        }
        .buttonStyle(OrbitFlyoutPressStyle())
        .onHover { hovering in
            withAnimation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion)) {
                isHovered = hovering
            }
        }
        .help(title)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Subtle pressed feedback shared by flyout rows, rail tiles, and footer actions.
struct OrbitFlyoutPressStyle: ButtonStyle {
    // MARK: - Body

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration)
    }

    private struct Face: View {
        let configuration: Configuration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .opacity(configuration.isPressed ? 0.72 : 1)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
                .animation(
                    OhmMotion.resolved(OhmMotion.micro, reduceMotion: reduceMotion), value: configuration.isPressed)
        }
    }
}

/// Trailing favorite star button placed as an overlay on flyout rows so VoiceOver sees it apart from the row button.
struct OrbitFlyoutFavoriteOverlay: View {
    // MARK: - Variables

    let id: String
    let isHovered: Bool
    @Binding var favoriteIDs: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var favorites: [String] { favoriteIDs.split(separator: "\n").map(String.init) }
    private var isFavorite: Bool { favorites.contains(id) }

    // MARK: - Body

    var body: some View {
        HStack(spacing: 8) {
            Button {
                favoriteIDs = (isFavorite ? favorites.filter { $0 != id } : favorites + [id]).joined(separator: "\n")
            } label: {
                Label(
                    isFavorite ? "Remove from Favorites" : "Add to Favorites",
                    systemImage: isFavorite ? "star.fill" : "star"
                )
                .labelStyle(.iconOnly)
                .frame(width: OrbitFlyout.starWidth, height: OrbitFlyout.rowHeight)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(isFavorite ? AnyShapeStyle(OrbitFlyout.favoriteStarColor) : AnyShapeStyle(.tertiary))
            .help(isFavorite ? "Remove from Favorites" : "Add to Favorites")
            #if os(macOS)
                .opacity(isFavorite || isHovered ? 1 : 0)
                .animation(
                    OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion),
                    value: isFavorite || isHovered)
            #endif
            OrbitFlyoutCheckmarkSpace()
        }
        .padding(.trailing, 10)
    }
}

/// One choice or action row inside an Orbit flyout popover. Only the choice in use has the accent, and the row the
/// arrows or pointer reached has a neutral fill, which its picker moves with both.
struct OrbitFlyoutRow<Leading: View, Trailing: View>: View {
    // MARK: - Variables

    let isSelected: Bool
    let isHighlighted: Bool
    var isAction: Bool = false
    let action: () -> Void
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    @Environment(\.ohmAccent) private var ohmAccent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var rowShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: OrbitFlyout.rowRadius, style: .continuous)
    }

    private var fill: Color {
        if !isAction, isSelected { return OrbitFlyout.selectionFill(accent: ohmAccent) }
        return isHighlighted ? OrbitFlyout.hoverFill : .clear
    }

    // MARK: - Body

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                leading()
                Spacer(minLength: 8)
                trailing()
                if !isAction, isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(ohmAccent)
                }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: OrbitFlyout.rowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fill, in: rowShape)
            .animation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion), value: isHighlighted)
            .contentShape(rowShape)
        }
        .buttonStyle(OrbitFlyoutPressStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

#if !os(macOS)
    extension View {
        /// Presents a popover on Ohm's neutral flyout ground across iPhone and iPad.
        func ohmPopover<Content: View>(
            isPresented: Binding<Bool>, arrowEdge: Edge, @ViewBuilder content: @escaping () -> Content
        ) -> some View {
            popover(isPresented: isPresented, arrowEdge: arrowEdge) {
                OrbitMobilePopoverSurface(content: content)
            }
        }
    }

    private struct OrbitMobilePopoverSurface<Content: View>: View {
        @Environment(\.colorScheme) private var colorScheme
        @ViewBuilder let content: () -> Content

        var body: some View {
            content()
                .presentationCompactAdaptation(.popover)
                .presentationBackground(OrbitGround.popover(for: colorScheme))
        }
    }
#endif
