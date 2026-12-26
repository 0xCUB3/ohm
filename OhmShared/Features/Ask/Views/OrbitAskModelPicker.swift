import SwiftUI

/// Every model Ask can use, as T3 Code lays them out: favorites and the providers down the side, the chosen one's
/// models beside them, and a search across them all.
struct OrbitAskModelPicker: View {
    // MARK: - Types

    private enum Shelf: Hashable {
        case favorites
        case provider(String)
    }

    private struct Choice: Identifiable {
        let provider: BrowserAskProvider
        let model: BrowserAskModel

        var id: String { "\(provider.id)/\(model.id)" }
        /// Who makes a model whose ID names them, as `anthropic/opus` does.
        var vendor: String? { model.id.contains("/") ? String(model.id.prefix { $0 != "/" }) : nil }
    }

    // MARK: - Static Variables

    #if os(macOS)
        private static let rowHeight: CGFloat = 28
        private static let railWidth: CGFloat = 44
        private static let railInset: CGFloat = 5
        private static let railTile: (height: CGFloat, radius: CGFloat) = (32, 7)
    #else
        private static let rowHeight: CGFloat = 44
        private static let railWidth: CGFloat = 64
        /// Round and well inside, so the popover's own corner doesn't cut it.
        private static let railInset: CGFloat = 10
        private static let railTile: (height: CGFloat, radius: CGFloat) = (44, 22)
    #endif
    private static let favoriteStarColor = Color(
        red: Tincture.gold.color.red, green: Tincture.gold.color.green, blue: Tincture.gold.color.blue)
    private static let selectionFill = Color.accentColor.opacity(0.15)

    // MARK: - Variables

    let providers: [BrowserAskProvider]
    let selectedProviderID: String?
    let selectedModelID: String?
    let onSelect: (BrowserAskProvider, BrowserAskModel) -> Void
    /// Opens Settings › Ask, at a provider when given. Nil where this device can't change them.
    var onOpenSettings: ((String?) -> Void)?
    /// Closes only the picker popover when presented inside another sheet.
    var onDismiss: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @AppStorage("ohm.ask.favoriteModels") private var favoriteIDs = ""
    @State private var shelf: Shelf?
    @State private var query = ""
    @State private var highlightedID: String?
    @State private var hoveredID: String?
    @FocusState private var isSearching: Bool

    private var favorites: [String] { favoriteIDs.split(separator: "\n").map(String.init) }
    private var selectedID: String? { selectedProviderID.flatMap { id in selectedModelID.map { "\(id)/\($0)" } } }
    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespaces) }
    private var shownShelf: Shelf {
        shelf ?? (selectedProviderID ?? providers.first?.id).map(Shelf.provider) ?? .favorites
    }
    private var shownProvider: BrowserAskProvider? {
        guard trimmedQuery.isEmpty, case .provider(let id) = shownShelf else { return nil }
        return providers.first { $0.id == id }
    }
    private var choices: [Choice] {
        let all = providers.filter(\.isReady).flatMap { provider in
            provider.models.map { Choice(provider: provider, model: $0) }
        }
        if !trimmedQuery.isEmpty {
            let words = trimmedQuery.split(separator: " ")
            return all.filter { choice in
                words.allSatisfy {
                    "\(choice.model.title) \(choice.id) \(choice.provider.title)".localizedCaseInsensitiveContains($0)
                }
            }
        }
        if let shownProvider { return all.filter { $0.provider.id == shownProvider.id } }
        return favorites.compactMap { id in all.first { $0.id == id } }
    }

    // MARK: - Body

    var body: some View {
        let choices = choices
        let highlighted = highlighted(in: choices)
        HStack(spacing: 0) {
            rail
            Divider()
            VStack(spacing: 0) {
                TextField("Search models", text: $query)
                    .textFieldStyle(.plain)
                    .focused($isSearching)
                    .autocorrectionDisabled()
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                    #endif
                    .padding(.horizontal, 12)
                    .frame(height: Self.rowHeight + 8)
                    .onSubmit { if let highlighted { choose(highlighted) } }
                    .onKeyPress(.downArrow) { highlight(1, in: choices) }
                    .onKeyPress(.upArrow) { highlight(-1, in: choices) }
                    .onKeyPress(.leftArrow) { changeShelf(by: -1) }
                    .onKeyPress(.rightArrow) { changeShelf(by: 1) }
                Divider()
                list(choices, highlighted: highlighted?.id)
            }
        }
        .frame(width: 340, height: 330)
        .onChange(of: query) { highlightedID = nil }
        #if os(macOS)
            .onAppear { isSearching = true }
            .onExitCommand { close() }
        #else
            .onKeyPress(.escape) {
                close()
                return .handled
            }
        #endif
    }

    private var rail: some View {
        VStack(spacing: 4) {
            railButton(.favorites, title: String(localized: "Favorites")) {
                Image(systemName: "star.fill").foregroundStyle(.secondary)
            }
            Divider().padding(.horizontal, 8)
            ScrollView(showsIndicators: false) {
                VStack(spacing: 4) {
                    ForEach(providers) { provider in
                        railButton(.provider(provider.id), title: provider.title) {
                            OrbitProviderIcon(
                                providerID: provider.id, fallbackSymbol: provider.symbol, size: 18,
                                muted: !provider.isReady)
                        }
                    }
                }
            }
            if let onOpenSettings {
                Button("Agents Settings…", systemImage: "gearshape") {
                    close()
                    onOpenSettings(nil)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .frame(height: Self.rowHeight)
                .help("Agents Settings…")
            }
        }
        .padding(.vertical, Self.railInset)
        .frame(width: Self.railWidth)
    }

    private func railButton(_ target: Shelf, title: String, @ViewBuilder icon: () -> some View) -> some View {
        let isShown = trimmedQuery.isEmpty && shownShelf == target
        return Button {
            show(target)
        } label: {
            icon()
                .frame(width: Self.railWidth - 2 * Self.railInset, height: Self.railTile.height)
                .background(
                    isShown ? AnyShapeStyle(Self.selectionFill) : AnyShapeStyle(.clear),
                    in: .rect(cornerRadius: Self.railTile.radius)
                )
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityAddTraits(isShown ? .isSelected : [])
    }

    @ViewBuilder
    private func list(_ choices: [Choice], highlighted: String?) -> some View {
        if choices.isEmpty {
            VStack(spacing: 10) {
                Text(emptyTitle).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if let shownProvider, !shownProvider.isReady, let onOpenSettings {
                    Button("Sign In…") {
                        close()
                        onOpenSettings(shownProvider.id)
                    }
                }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(choices.enumerated()), id: \.element.id) { index, choice in
                            row(choice, index: index, isHighlighted: choice.id == highlighted)
                        }
                    }
                    .padding(5)
                }
                .onChange(of: highlighted, initial: true) { _, id in proxy.scrollTo(id) }
            }
        }
    }

    private var emptyTitle: String {
        if !trimmedQuery.isEmpty { return String(localized: "No models found") }
        guard let shownProvider else { return String(localized: "Star a model to keep it here.") }
        return shownProvider.isReady
            ? String(localized: "No models found") : shownProvider.status ?? shownProvider.readiness.title
    }

    private func row(_ choice: Choice, index: Int, isHighlighted: Bool) -> some View {
        let isFavorite = favorites.contains(choice.id)
        return HStack(spacing: 7) {
            Button {
                choose(choice)
            } label: {
                HStack(spacing: 7) {
                    if shownProvider == nil {
                        OrbitProviderIcon(providerID: choice.provider.id, fallbackSymbol: choice.provider.symbol)
                    }
                    Text(verbatim: choice.model.title).lineLimit(1)
                    if let vendor = choice.vendor {
                        Text(verbatim: vendor).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if choice.id == selectedID {
                        Image(systemName: "checkmark").fontWeight(.semibold).accessibilityHidden(true)
                    }
                    #if os(macOS)
                        if index < 9 { Text(verbatim: "⌘\(index + 1)").font(.caption).foregroundStyle(.tertiary) }
                    #endif
                }
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(index < 9 ? KeyboardShortcut(KeyEquivalent(Character("\(index + 1)"))) : nil)
            .accessibilityAddTraits(choice.id == selectedID ? .isSelected : [])

            Button(
                isFavorite ? "Remove from Favorites" : "Add to Favorites",
                systemImage: isFavorite ? "star.fill" : "star"
            ) {
                favoriteIDs = (isFavorite ? favorites.filter { $0 != choice.id } : favorites + [choice.id])
                    .joined(separator: "\n")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .foregroundStyle(isFavorite ? AnyShapeStyle(Self.favoriteStarColor) : AnyShapeStyle(.tertiary))
            #if os(macOS)
                .opacity(isFavorite || hoveredID == choice.id ? 1 : 0)
            #endif
        }
        .padding(.horizontal, 8)
        .frame(height: Self.rowHeight)
        .background(
            isHighlighted ? AnyShapeStyle(Self.selectionFill) : AnyShapeStyle(.clear),
            in: .rect(cornerRadius: 6)
        )
        .onHover { isInside in
            hoveredID = isInside ? choice.id : hoveredID == choice.id ? nil : hoveredID
            if isInside { highlightedID = choice.id }
        }
    }

    // MARK: - Actions

    /// The row Return chooses: the one the arrows or pointer reached, else the model in use, else the first.
    private func highlighted(in choices: [Choice]) -> Choice? {
        choices.first { $0.id == highlightedID } ?? choices.first { $0.id == selectedID } ?? choices.first
    }

    private func highlight(_ step: Int, in choices: [Choice]) -> KeyPress.Result {
        guard let index = choices.firstIndex(where: { $0.id == highlighted(in: choices)?.id }) else { return .ignored }
        highlightedID = choices[(index + step + choices.count) % choices.count].id
        return .handled
    }

    /// Goes to the shelf above or below while nothing is typed, when the arrows have no text to move in.
    private func changeShelf(by step: Int) -> KeyPress.Result {
        let shelves = [.favorites] + providers.map { Shelf.provider($0.id) }
        guard query.isEmpty, let index = shelves.firstIndex(of: shownShelf) else { return .ignored }
        show(shelves[(index + step + shelves.count) % shelves.count])
        return .handled
    }

    private func show(_ target: Shelf) {
        shelf = target
        query = ""
        highlightedID = nil
    }

    private func choose(_ choice: Choice) {
        onSelect(choice.provider, choice.model)
        close()
    }

    private func close() {
        if let onDismiss { onDismiss() } else { dismiss() }
    }
}
