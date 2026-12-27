import SwiftUI

/// Every icon at once, the chosen one marked, as Safari shows a profile's. The arrow keys move the choice.
struct OrbitSymbolGrid: View {
    // MARK: - Types

    private struct Choice: Identifiable, Equatable {
        let id: String
        let label: LocalizedStringResource
    }

    // MARK: - Static Variables

    private static let choices = [
        Choice(id: "square.grid.2x2", label: "Default"),
        Choice(id: "house", label: "Home"), Choice(id: "briefcase", label: "Work"),
        Choice(id: "book", label: "Reading"), Choice(id: "graduationcap", label: "School"),
        Choice(id: "airplane", label: "Travel"), Choice(id: "cart", label: "Shopping"),
        Choice(id: "hammer", label: "Projects"), Choice(id: "heart", label: "Favorites"),
        Choice(id: "leaf", label: "Nature"), Choice(id: "music.note", label: "Music"),
        Choice(id: "gamecontroller", label: "Gaming"), Choice(id: "star", label: "Star"),
    ]
    private static let rows = 2
    private static let spacing: CGFloat = 6
    #if os(macOS)
        private static let height: CGFloat = 32
    #else
        private static let height: CGFloat = 44
    #endif

    // MARK: - Variables

    @Binding var selection: String
    /// What the chosen icon lies on, or the accent color without one.
    var fill: Color?

    /// The icon the Space came with when it is none of ours, which stays offered while the person tries others.
    @State private var original: String
    @FocusState private var isFocused: Bool
    @Environment(\.ohmAccent) private var ohmAccent
    @Environment(\.layoutDirection) private var layoutDirection

    private var choices: [Choice] {
        let known = Self.choices
        let selected = Self.canonical(selection)
        let extra = known.contains { $0.id == selected } || selected.isEmpty ? original : selected
        guard !extra.isEmpty, !known.contains(where: { $0.id == extra }) else { return known }
        let name = extra.replacingOccurrences(of: ".fill", with: "").replacingOccurrences(of: ".", with: " ")
        return [Choice(id: extra, label: "\(name.localizedCapitalized)")] + known
    }

    // MARK: - Initializers

    init(selection: Binding<String>, fill: Color? = nil) {
        _selection = selection
        self.fill = fill
        _original = State(initialValue: Self.canonical(selection.wrappedValue))
    }

    // MARK: - Body

    var body: some View {
        let choices = choices
        let columnCount = (choices.count + Self.rows - 1) / Self.rows
        let selected = Self.canonical(selection)
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: Self.spacing), count: columnCount),
            spacing: Self.spacing
        ) {
            ForEach(choices) { choice in
                let isChosen = choice.id == selected
                Button {
                    selection = choice.id
                } label: {
                    Image(systemName: choice.id).frame(maxWidth: .infinity, minHeight: Self.height)
                }
                .buttonStyle(
                    OrbitSymbolButtonStyle(fill: isChosen ? fill ?? ohmAccent : nil, showsFocus: isChosen && isFocused)
                )
                #if os(macOS)
                    // The grid is one stop for the Tab key, and the arrow keys go through it.
                    .focusable(false)
                    .help(Text(choice.label))
                #endif
                .accessibilityLabel(Text(choice.label))
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            moveSelection(press.key, among: choices, columnCount: columnCount)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Icon")
    }

    // MARK: - Actions - Choosing

    private func moveSelection(_ key: KeyEquivalent, among choices: [Choice], columnCount: Int) -> KeyPress.Result {
        guard let index = choices.firstIndex(where: { $0.id == Self.canonical(selection) }) else {
            selection = choices.first?.id ?? selection
            return .handled
        }
        let forward = layoutDirection == .rightToLeft ? -1 : 1
        let step =
            switch key {
            case .leftArrow: -forward
            case .rightArrow: forward
            case .upArrow: -columnCount
            default: columnCount
            }
        guard choices.indices.contains(index + step) else { return .handled }
        selection = choices[index + step].id
        return .handled
    }

    /// The name `symbol` has here: an icon we offer is outlined, so its filled form is the same choice.
    private static func canonical(_ symbol: String) -> String {
        if symbol.isEmpty || symbol == "circle.fill" { return "circle" }
        guard symbol.hasSuffix(".fill") else { return symbol }
        let outlined = String(symbol.dropLast(".fill".count))
        return choices.contains { $0.id == outlined } ? outlined : symbol
    }
}

/// One icon to choose, on `fill` once it is chosen.
private struct OrbitSymbolButtonStyle: ButtonStyle {
    // MARK: - Variables

    let fill: Color?
    let showsFocus: Bool

    @Environment(\.self) private var environment
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    // MARK: - Body

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let wash = configuration.isPressed ? 0.12 : isHovered ? 0.06 : 0
        configuration.label
            .foregroundStyle(fill?.resolve(in: environment).glyph ?? .primary)
            .background(.primary.opacity(wash), in: shape)
            .background(fill.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.fill.quaternary), in: shape)
            .overlay {
                if showsFocus { shape.strokeBorder(.primary, lineWidth: 2).padding(-3) }
            }
            .contentShape(shape)
            .onHover { hovering in
                withAnimation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion)) {
                    isHovered = hovering
                }
            }
    }
}

/// The accents a Space can wear, laid out in a responsive row or grid of swatches.
struct SpaceAccentPicker: View {
    // MARK: - Static Variables

    #if os(macOS)
        private static let diameter: CGFloat = 26
        private static let columns = 10
        private static let spacing: CGFloat = 8
    #else
        private static let diameter: CGFloat = 28
        private static let columns = 5
        private static let spacing: CGFloat = 8
    #endif

    private static let systemRing = AngularGradient(
        colors: [
            SpaceAccent.indigo.color, SpaceAccent.blue.color, SpaceAccent.teal.color,
            SpaceAccent.green.color, SpaceAccent.orange.color, SpaceAccent.rose.color,
            SpaceAccent.pink.color, SpaceAccent.purple.color, SpaceAccent.indigo.color,
        ],
        center: .center)

    // MARK: - Variables

    @Binding var selection: SpaceAccent

    @Environment(\.ohmAccent) private var ohmAccent

    // MARK: - Body

    var body: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: Self.spacing), count: Self.columns),
            spacing: Self.spacing
        ) {
            ForEach(SpaceAccent.pickerOrder, id: \.self) { accent in
                let isSelected = accent == selection
                Button {
                    selection = accent
                } label: {
                    Circle()
                        .fill(accent.color(with: ohmAccent))
                        .frame(width: Self.diameter, height: Self.diameter)
                        .overlay {
                            if accent.followsSystemAccent {
                                Circle().strokeBorder(Self.systemRing, lineWidth: 2.5)
                            }
                        }
                        .overlay {
                            if isSelected { Circle().stroke(.primary, lineWidth: 2.5).padding(-3) }
                        }
                        #if os(iOS)
                            .frame(width: 44, height: 44)
                        #endif
                        .contentShape(.circle)
                }
                .buttonStyle(OrbitFavoriteTileButtonStyle(pressedScale: 0.9))
                .help(Text(verbatim: accent.name.localizedCapitalized))
                .accessibilityLabel(Text(verbatim: accent.name.localizedCapitalized))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Color")
    }
}

extension SpaceAccent {
    /// Display order in pickers: System first, then a balanced spectrum ending with Graphite.
    static let pickerOrder: [SpaceAccent] = [
        .system, .indigo, .blue, .teal, .green, .orange, .rose, .pink, .purple, .graphite,
    ]

    /// The one color that stands for the accent.
    var color: Color { Color(.sRGB, red: swatch.red, green: swatch.green, blue: swatch.blue) }

    /// The color that stands for the accent, resolving to `systemAccent` when it follows the device accent.
    func color(with systemAccent: Color) -> Color {
        followsSystemAccent ? systemAccent : color
    }
}

extension Color.Resolved {
    /// What reads on the color: white while it keeps three times the contrast an icon needs, and black past that.
    var glyph: Color {
        let luminance = 0.2126 * linearRed + 0.7152 * linearGreen + 0.0722 * linearBlue
        return 1.05 / (luminance + 0.05) >= 3 ? .white : .black
    }
}

/// A Space's icon on its accent, so that a Space looks like itself wherever it is named.
struct SpaceAccentIcon: View {
    // MARK: - Variables

    let space: SpaceModel
    var isLocked = false
    var size: CGFloat = 18

    @Environment(\.self) private var environment
    @Environment(\.ohmAccent) private var ohmAccent

    // MARK: - Body

    var body: some View {
        let fill = space.settings.accent.color(with: ohmAccent)
        let symbol = space.settings.symbol
        Image(systemName: isLocked ? "lock.fill" : symbol.isEmpty ? "circle.grid.2x2" : symbol)
            .resizable()
            .scaledToFit()
            .fontWeight(.medium)
            .padding(size * 0.2)
            .frame(width: size, height: size)
            .foregroundStyle(fill.resolve(in: environment).glyph)
            .background(fill, in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}
