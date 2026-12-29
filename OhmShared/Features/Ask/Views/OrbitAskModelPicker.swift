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
        private static let railInset: CGFloat = OrbitFlyout.inset
        private static let railTile: (height: CGFloat, radius: CGFloat) = (32, OrbitFlyout.rowRadius)
        private static let railWidth: CGFloat = railTile.height + 2 * railInset
        private static let starWidth: CGFloat = 16
    #else
        private static let railWidth: CGFloat = 64
        /// Round and well inside, so the popover's own corner doesn't cut it.
        private static let railInset: CGFloat = 10
        private static let railTile: (height: CGFloat, radius: CGFloat) = (44, 22)
        private static let starWidth: CGFloat = 24
    #endif
    private static let favoriteStarColor = Color(
        red: Tincture.gold.color.red, green: Tincture.gold.color.green, blue: Tincture.gold.color.blue)

    // MARK: - Variables

    let providers: [BrowserAskProvider]
    let selectedProviderID: String?
    let selectedModelID: String?
    let onSelect: (BrowserAskProvider, BrowserAskModel) -> Void
    /// Opens Settings › Agents, at a provider when given. Nil where this device can't change them.
    var onOpenSettings: ((String?) -> Void)?
    /// Opens Settings › Devices on iOS/iPadOS when the user taps the "Link a Mac" hint.
    var onOpenDevices: (() -> Void)? = nil
    /// Closes only the picker popover when presented inside another sheet.
    var onDismiss: (() -> Void)?
    /// Optional first row that clears an explicit choice back to the inherited or default model.
    var defaultChoiceTitle: String? = nil
    var onSelectDefault: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.ohmAccent) private var ohmAccent
    @AppStorage("ohm.ask.favoriteModels") private var favoriteIDs = ""
    @State private var shelf: Shelf?
    @State private var query = ""
    @State private var highlightedID: String?
    @State private var hoveredID: String?
    /// Return was pressed in the search field, which keeps the action it had before the arrows moved.
    @State private var isSubmitting = false
    @FocusState private var isSearching: Bool
    #if !os(macOS)
        @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?

        /// Whether this device answers alone, so that other models need a Mac first.
        private var needsMac: Bool {
            trimmedQuery.isEmpty && providers.allSatisfy { AskSessionStore.isOnDeviceOnlyProvider($0.id) }
                && ohm?.intelligence?.ask.hosts.contains { $0.id != nil } != true
        }
    #endif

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
                    .frame(height: OrbitFlyout.rowHeight + 8)
                    .onSubmit { isSubmitting = true }
                    .onKeyPress(.downArrow) { highlight(1, in: choices) }
                    .onKeyPress(.upArrow) { highlight(-1, in: choices) }
                    .onKeyPress(.leftArrow) { changeShelf(by: -1) }
                    .onKeyPress(.rightArrow) { changeShelf(by: 1) }
                Divider()
                list(choices, highlighted: highlighted?.id)
            }
        }
        .onChange(of: query) { highlightedID = nil }
        .onChange(of: isSubmitting) {
            guard isSubmitting else { return }
            isSubmitting = false
            if let highlighted { choose(highlighted) }
        }
        #if os(macOS)
            .frame(width: 340, height: 330)
            .onAppear { isSearching = true }
            .onExitCommand { close() }
        #else
            // Shorter where a tall message field leaves less room over it, so the search and favorites stay in sight.
            .frame(
                minWidth: 280, idealWidth: 340, maxWidth: 340, minHeight: 180, idealHeight: 330, maxHeight: 330
            )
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
                .frame(height: OrbitFlyout.rowHeight)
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
                    isShown ? AnyShapeStyle(OrbitFlyout.selectionFill(accent: ohmAccent)) : AnyShapeStyle(.clear),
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
        let showsDefault = trimmedQuery.isEmpty && defaultChoiceTitle != nil && onSelectDefault != nil
        if choices.isEmpty && !showsDefault {
            VStack(spacing: 10) {
                Text(emptyTitle).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if let shownProvider, !shownProvider.isReady, let onOpenSettings {
                    Button("Sign In…") {
                        close()
                        onOpenSettings(shownProvider.id)
                    }
                }
                #if !os(macOS)
                    if needsMac { linkMacNote.multilineTextAlignment(.center) }
                #endif
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if let defaultChoiceTitle, let onSelectDefault, trimmedQuery.isEmpty {
                            defaultRow(title: defaultChoiceTitle, onSelect: onSelectDefault)
                            if !choices.isEmpty {
                                Divider().padding(.horizontal, 10).padding(.vertical, 4)
                            }
                        }
                        ForEach(Array(choices.enumerated()), id: \.element.id) { index, choice in
                            row(choice, index: index, isHighlighted: choice.id == highlighted)
                        }
                        if choices.isEmpty {
                            Text(emptyTitle).foregroundStyle(.secondary).multilineTextAlignment(.center)
                                .padding()
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(OrbitFlyout.inset)
                    #if !os(macOS)
                        if needsMac {
                            linkMacNote
                                .padding(.horizontal, OrbitFlyout.inset + 10)
                                .padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    #endif
                }
                .onChange(of: highlighted, initial: true) { _, id in proxy.scrollTo(id) }
            }
        }
    }

    private func defaultRow(title: String, onSelect: @escaping () -> Void) -> some View {
        let isSelected = selectedProviderID == nil && selectedModelID == nil
        return OrbitFlyoutRow(isSelected: isSelected, isHighlighted: hoveredID == "__default__") {
            onSelect()
            close()
        } leading: {
            Text(verbatim: title).lineLimit(1)
        } trailing: {
            if !isSelected { OrbitFlyoutCheckmarkSpace() }
        }
        .onHover { isInside in
            hoveredID = isInside ? "__default__" : hoveredID == "__default__" ? nil : hoveredID
        }
    }

    #if !os(macOS)
        private var linkMacNote: some View {
            VStack(alignment: .leading, spacing: 8) {
                Text("Link a Mac in Settings › Devices to use Claude, Codex, Antigravity, and other models.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let openDevices = onOpenDevices ?? onOpenSettings.map({ open in { open(nil) } }) {
                    Button("Open Settings") {
                        close()
                        openDevices()
                    }
                    .font(.footnote)
                    .buttonStyle(.borderless)
                }
            }
        }
    #endif

    private var emptyTitle: String {
        if !trimmedQuery.isEmpty { return String(localized: "No models found") }
        guard let shownProvider else { return String(localized: "Star a model to keep it here.") }
        return shownProvider.isReady
            ? String(localized: "No models found") : shownProvider.status ?? shownProvider.readiness.title
    }

    private func row(_ choice: Choice, index: Int, isHighlighted: Bool) -> some View {
        let isSelected = choice.id == selectedID
        return OrbitFlyoutRow(isSelected: isSelected, isHighlighted: isHighlighted) {
            choose(choice)
        } leading: {
            if shownProvider == nil {
                OrbitProviderIcon(providerID: choice.provider.id, fallbackSymbol: choice.provider.symbol)
            }
            Text(verbatim: choice.model.title).lineLimit(1)
            if let vendor = choice.vendor {
                Text(verbatim: vendor).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        } trailing: {
            OrbitFlyoutShortcutLabel(index: index)
            Color.clear.frame(width: Self.starWidth, height: 1)
            if !isSelected { OrbitFlyoutCheckmarkSpace() }
        }
        .keyboardShortcut(OrbitFlyoutShortcutLabel.shortcut(at: index))
        .help(Text(verbatim: [choice.model.title, choice.vendor].compactMap(\.self).joined(separator: "\n")))
        // Over the row rather than in it, since a button in a button's label can't be told apart by VoiceOver.
        .overlay(alignment: .trailing) {
            HStack(spacing: 8) {
                favoriteButton(choice)
                OrbitFlyoutCheckmarkSpace()
            }
            .padding(.trailing, 10)
        }
        .onHover { isInside in
            hoveredID = isInside ? choice.id : hoveredID == choice.id ? nil : hoveredID
            if isInside { highlightedID = choice.id }
        }
    }

    private func favoriteButton(_ choice: Choice) -> some View {
        let isFavorite = favorites.contains(choice.id)
        return Button {
            favoriteIDs = (isFavorite ? favorites.filter { $0 != choice.id } : favorites + [choice.id])
                .joined(separator: "\n")
        } label: {
            Label(
                isFavorite ? "Remove from Favorites" : "Add to Favorites",
                systemImage: isFavorite ? "star.fill" : "star"
            )
            .labelStyle(.iconOnly)
            .frame(width: Self.starWidth, height: OrbitFlyout.rowHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(isFavorite ? AnyShapeStyle(Self.favoriteStarColor) : AnyShapeStyle(.tertiary))
        #if os(macOS)
            .opacity(isFavorite || hoveredID == choice.id ? 1 : 0)
        #endif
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
