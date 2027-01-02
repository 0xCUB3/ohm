import SwiftUI

/// Every model Ask can use, as T3 Code lays them out: favorites and the providers down the side, the chosen one's
/// models beside them, and a search across them all.
struct OrbitAskModelPicker: View {
    // MARK: - Types

    private enum Shelf: Hashable {
        case favorites
        case provider(String)

        var rawValue: String {
            switch self {
            case .favorites: "favorites"
            case .provider(let id): "provider:\(id)"
            }
        }

        init?(rawValue: String) {
            if rawValue == "favorites" {
                self = .favorites
            } else if rawValue.hasPrefix("provider:") {
                let id = String(rawValue.dropFirst("provider:".count))
                guard !id.isEmpty else { return nil }
                self = .provider(id)
            } else {
                return nil
            }
        }
    }

    private struct Choice: Identifiable {
        let provider: BrowserAskProvider
        let model: BrowserAskModel

        var id: String { "\(provider.id)/\(model.id)" }
        /// Who makes a model whose ID names them, as `anthropic/opus` does.
        var vendor: String? { model.id.contains("/") ? String(model.id.prefix { $0 != "/" }) : nil }
    }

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
    @AppStorage("ohm.ask.favoriteModels") private var favoriteIDs = ""
    @AppStorage("ohm.ask.modelPickerShelf") private var savedShelf = ""
    @State private var shelf: Shelf?
    @State private var query = ""
    @State private var highlightedID: String?
    @State private var hoveredID: String?
    /// Return was pressed in the search field, which keeps the action it had before the arrows moved.
    @State private var isSubmitting = false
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
    private var restoredShelf: Shelf? {
        guard let parsed = Shelf(rawValue: savedShelf) else { return nil }
        switch parsed {
        case .favorites: return .favorites
        case .provider(let id): return providers.contains(where: { $0.id == id }) ? .provider(id) : nil
        }
    }
    private var shownShelf: Shelf {
        shelf ?? restoredShelf ?? (selectedProviderID ?? providers.first?.id).map(Shelf.provider) ?? .favorites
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
        OrbitFlyoutRailPicker(
            showsRail: true,
            width: 360,
            height: OrbitFlyout.pickerHeight,
            searchPrompt: "Search models",
            query: $query,
            isSubmitting: $isSubmitting,
            onClearHighlight: { highlightedID = nil },
            onStepChoice: { highlight($0, in: choices) },
            onStepShelf: { changeShelf(by: $0) },
            onDismiss: close
        ) {
            rail
        } content: {
            list(choices, highlighted: highlighted?.id)
        }
        .onChange(of: isSubmitting) {
            guard isSubmitting else { return }
            isSubmitting = false
            if let highlighted { choose(highlighted) }
        }
    }

    private var rail: some View {
        OrbitFlyoutRail(
            isFavoritesSelected: trimmedQuery.isEmpty && shownShelf == .favorites,
            onSelectFavorites: { show(.favorites) },
            onHoverFavorites: { preview(.favorites) },
            items: {
                ForEach(providers) { provider in
                    OrbitFlyoutRailTile(
                        title: provider.title,
                        isSelected: trimmedQuery.isEmpty && shownShelf == .provider(provider.id),
                        action: { show(.provider(provider.id)) },
                        onHover: { preview(.provider(provider.id)) }
                    ) {
                        OrbitProviderIcon(
                            providerID: provider.id, fallbackSymbol: provider.symbol, size: 18,
                            muted: !provider.isReady)
                    }
                }
            },
            footer: {
                if let onOpenSettings {
                    VStack(spacing: 0) {
                        Divider().padding(.horizontal, 8)
                        OrbitFlyoutRailTile(
                            title: AgentTerminology.shared.clankerMode
                                ? String(localized: "Clankers Settings…") : String(localized: "Agents Settings…"),
                            isSelected: false,
                            action: {
                                close()
                                onOpenSettings(nil)
                            }
                        ) {
                            Image(systemName: "gearshape").foregroundStyle(.secondary)
                        }
                        .padding(.vertical, OrbitFlyout.railInset)
                    }
                }
            })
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
                    .buttonStyle(.bordered)
                    .controlSize(.small)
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
        let helpText = [choice.model.title, shownProvider == nil ? choice.provider.title : nil, choice.vendor]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        return OrbitFlyoutRow(isSelected: isSelected, isHighlighted: isHighlighted) {
            choose(choice)
        } leading: {
            if shownProvider == nil {
                OrbitProviderIcon(providerID: choice.provider.id, fallbackSymbol: choice.provider.symbol)
                    .frame(width: OrbitFlyout.leadingIconWidth)
            }
            Text(verbatim: choice.model.title).lineLimit(1)
            if let vendor = choice.vendor {
                Text(verbatim: vendor).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        } trailing: {
            OrbitFlyoutShortcutLabel(index: index)
            Color.clear.frame(width: OrbitFlyout.starWidth, height: 1)
            if !isSelected { OrbitFlyoutCheckmarkSpace() }
        }
        .keyboardShortcut(OrbitFlyoutShortcutLabel.shortcut(at: index))
        .help(Text(verbatim: helpText))
        // Over the row rather than in it, since a button in a button's label can't be told apart by VoiceOver.
        .overlay(alignment: .trailing) {
            OrbitFlyoutFavoriteOverlay(id: choice.id, isHovered: hoveredID == choice.id, favoriteIDs: $favoriteIDs)
        }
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
        guard let next = OrbitFlyout.steppedID(by: step, from: highlighted(in: choices)?.id, in: choices.map(\.id))
        else { return .ignored }
        highlightedID = next
        return .handled
    }

    /// Goes to the shelf above or below while nothing is typed, when the arrows have no text to move in.
    private func changeShelf(by step: Int) -> KeyPress.Result {
        guard query.isEmpty,
            let next = OrbitFlyout.steppedID(
                by: step, from: shownShelf, in: [.favorites] + providers.map { Shelf.provider($0.id) })
        else { return .ignored }
        show(next)
        return .handled
    }

    private func preview(_ target: Shelf) {
        guard trimmedQuery.isEmpty, shownShelf != target else { return }
        shelf = target
        highlightedID = nil
    }

    private func show(_ target: Shelf) {
        shelf = target
        savedShelf = target.rawValue
        query = ""
        highlightedID = nil
    }

    private func choose(_ choice: Choice) {
        savedShelf = shownShelf.rawValue
        onSelect(choice.provider, choice.model)
        close()
    }

    private func close() {
        if let onDismiss { onDismiss() } else { dismiss() }
    }
}
