import SwiftUI

/// Editing the address, searching and asking, all in the field the address was
/// in: above the keyboard on iPhone, and in one card at the top on iPad.
struct OrbitMobileAddressView: View {
    // MARK: - Types

    /// What the person can look through before typing anything.
    private enum Library: Hashable {
        case startPage
        case history
        case archive
    }

    // MARK: - Static Variables

    private static let rowIconSize: CGFloat = 30
    private static let cardRadius: CGFloat = 28
    /// The card's share of the window, as Safari's own takes.
    private static let cardWidthShare: CGFloat = 0.75
    private static let cardMaximumWidth: CGFloat = 750

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let isCompact: Bool
    /// Whether the field was in the sidebar, which centers the card over the
    /// page instead of over the toolbar it doesn't have.
    let floatsOverPage: Bool
    let toggleLayout: (() -> Void)?
    let togglePrivateBrowsing: () -> Void
    let promoteToSplit: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var engine = OrbitPaletteSearchEngine()
    @State private var library = Library.startPage
    @State private var selectedIndex: Int?
    @State private var switchCount = 0
    @State private var width: CGFloat = 0

    private var presentation: BrowserPresentation { model.presentation }
    private var isAsking: Bool { presentation.isAsking }

    private var suggestions: OrbitMobileAddressSuggestions {
        OrbitMobileAddressSuggestions(
            model: model, engine: engine, supportsSplit: !isCompact, toggleLayout: toggleLayout,
            togglePrivateBrowsing: togglePrivateBrowsing)
    }

    // MARK: - Body

    var body: some View {
        Group {
            if isCompact { compactBody } else { regularBody }
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { model.send(.close) }
        .onKeyPress(.escape) {
            model.send(.close)
            return .handled
        }
        .onKeyPress(.upArrow) { moveSelection(by: -1) }
        .onKeyPress(.downArrow) { moveSelection(by: 1) }
        .onChange(of: presentation.search?.text, initial: true) {
            selectedIndex = nil
            suggestions.refresh()
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            width = $0
        }
        .onDisappear { engine.cancel() }
        .sensoryFeedback(.selection, trigger: switchCount)
        .animation(reduceMotion ? nil : OrbitMobileTokens.microSpring, value: isAsking)
    }

    // MARK: - Actions - iPhone

    private var compactBody: some View {
        NavigationStack {
            compactContent
                .safeAreaBar(edge: .bottom, spacing: 0) { compactBar }
                .toolbar(isAsking || showsLibrary ? .visible : .hidden, for: .navigationBar)
                .navigationBarTitleDisplayMode(.inline)
                .navigationTitle(isAsking ? model.shownChat?.title ?? "" : "")
                .toolbar {
                    if showsLibrary { ToolbarItem(placement: .principal) { libraryPicker } }
                    if isAsking, !model.pairedMacs.isEmpty {
                        OrbitMobileAskToolbar(model: model, expand: model.openAskTab)
                    }
                }
        }
    }

    @ViewBuilder
    private var compactContent: some View {
        let sections = suggestions.sections
        if isAsking {
            OrbitMobileAskConversation(model: model)
        } else if sections.isEmpty {
            libraryContent
                .scrollDismissesKeyboard(.interactively)
                .background(Color(uiColor: .systemGroupedBackground))
        } else {
            suggestionList(sections)
                .background(Color(uiColor: .systemBackground))
        }
    }

    /// A private window has no history or archive to look through.
    private var showsLibrary: Bool {
        !isAsking && !suggestions.isSearching && !model.browser.isPrivateBrowsing
    }

    @ViewBuilder
    private var libraryContent: some View {
        switch library {
        case .startPage:
            OrbitMobileEmptyView(
                space: model.browser.shownSpace, spaceAccess: model.spaceAccess, cornerRadius: 0,
                onTap: { model.send(.close) })
        case .history: OrbitMobileHistoryList(model: model)
        case .archive: OrbitMobileArchiveList(model: model)
        }
    }

    private var libraryPicker: some View {
        Picker("Library", selection: $library) {
            Label("Start Page", systemImage: "square.grid.3x3.fill").tag(Library.startPage)
            Label("History", systemImage: "clock").tag(Library.history)
            Label("Archive", systemImage: "archivebox").tag(Library.archive)
        }
        .pickerStyle(.segmented)
        .labelStyle(.iconOnly)
        .frame(width: max(0, width - 32))
    }

    private var compactBar: some View {
        VStack(spacing: 8) {
            if isAsking {
                OrbitMobileAskOfflineNotice(model: model)
                queuedPrompts
                if !model.pairedMacs.isEmpty { OrbitMobilePromptOptions(model: model) }
            }
            GlassEffectContainer(spacing: 8) {
                HStack(alignment: .bottom, spacing: 8) {
                    field
                        .frame(minHeight: OrbitMobileTokens.iphoneCapsuleHeight)
                        .glassEffect(
                            .regular.interactive(), in: .rect(cornerRadius: OrbitMobileTokens.iphoneCapsuleHeight / 2))
                    Button("Close", systemImage: "xmark") { model.send(.close) }
                        .labelStyle(.iconOnly)
                        .font(.title3)
                        .frame(
                            width: OrbitMobileTokens.iphoneCapsuleHeight,
                            height: OrbitMobileTokens.iphoneCapsuleHeight
                        )
                        .contentShape(.circle)
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .circle)
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: presentation.isKeyboardShown ? .infinity : OrbitMobileTokens.iphoneBarWidth + 16)
        .padding(.top, 8)
        .padding(.bottom, presentation.isKeyboardShown ? 8 : 0)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Actions - iPad

    private var regularBody: some View {
        GeometryReader { proxy in
            let sections = suggestions.sections
            let width = min(Self.cardMaximumWidth, max(320, proxy.size.width * Self.cardWidthShare))
            ZStack(alignment: .top) {
                (floatsOverPage ? Color.black.opacity(0.24) : Color.clear)
                    .contentShape(.rect)
                    .ignoresSafeArea()
                    .onTapGesture { model.send(.close) }
                    .accessibilityHidden(true)
                VStack(spacing: 0) {
                    field
                        .frame(minHeight: OrbitMobileTokens.ipadFieldHeight)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                    if isAsking {
                        regularConversation(height: min(520, proxy.size.height * 0.56))
                    } else if !sections.isEmpty {
                        suggestionList(sections)
                            .frame(height: min(height(of: sections), proxy.size.height * 0.7))
                    }
                }
                .frame(width: width)
                .clipShape(.rect(cornerRadius: Self.cardRadius))
                .glassEffect(.regular, in: .rect(cornerRadius: Self.cardRadius))
                // A phone on its side has no status bar to stay clear of.
                .padding(
                    .top,
                    floatsOverPage ? min(proxy.size.height * 0.22, 220) : proxy.safeAreaInsets.top < 8 ? 8 : 0)
            }
        }
    }

    /// The chat under the field, once there is one to show.
    private func regularConversation(height: CGFloat) -> some View {
        VStack(spacing: 8) {
            if !model.pairedMacs.isEmpty {
                HStack(spacing: 8) {
                    OrbitMobilePromptOptions(model: model)
                    Menu {
                        Button("Chats", systemImage: "list.bullet") { model.send(.present(.threads)) }
                        Button("New Chat", systemImage: "square.and.pencil") { model.send(.newThread) }
                            .disabled(model.shownChat == nil)
                        Divider()
                        Button("Open as Tab", systemImage: "arrow.up.left.and.arrow.down.right") { model.openAskTab() }
                        Button("Open in Split", systemImage: "rectangle.split.2x1", action: promoteToSplit)
                    } label: {
                        Label("More", systemImage: "ellipsis")
                            .labelStyle(.iconOnly)
                            .frame(width: 34, height: 34)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                }
                .padding(.horizontal, 16)
                OrbitMobileAskOfflineNotice(model: model).padding(.horizontal, 16)
                queuedPrompts.padding(.horizontal, 16)
            }
            if model.pairedMacs.isEmpty {
                OrbitMobileAskConversation(model: model).frame(height: 240)
            } else {
                OrbitMobileAskConversation(model: model)
                    .frame(height: model.shownChat?.turns.isEmpty == false ? height : 8)
            }
        }
    }

    // MARK: - Actions - Field

    private var field: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if !isCompact {
                Image(systemName: isAsking ? "sparkles" : "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: OrbitMobileTokens.ipadFieldHeight)
            }
            if isAsking {
                OrbitMobilePromptField(model: model, followsPresentation: true)
                    .padding(.vertical, isCompact ? 13 : 11)
                OrbitMobilePromptButton(model: model)
                    .padding(.bottom, isCompact ? 9 : 7)
            } else {
                OrbitMobileSearchField(model: model) { submitSelection() }
                    .frame(
                        height: isCompact ? OrbitMobileTokens.iphoneCapsuleHeight : OrbitMobileTokens.ipadFieldHeight)
            }
            if presentation.conversation != nil {
                Button(
                    isAsking ? "Switch to Search" : "Switch to Ask",
                    systemImage: isAsking ? "magnifyingglass" : "sparkles"
                ) {
                    switchCount += 1
                    if isAsking { model.switchToSearch() } else { model.startAsking() }
                }
                .labelStyle(.iconOnly)
                .frame(
                    width: 36,
                    height: isCompact ? OrbitMobileTokens.iphoneCapsuleHeight : OrbitMobileTokens.ipadFieldHeight
                )
                .contentShape(.rect)
                .buttonStyle(.plain)
            }
        }
        .padding(.leading, isCompact ? 14 : 8)
        .padding(.trailing, 6)
    }

    @ViewBuilder
    private var queuedPrompts: some View {
        if let ask = model.askStore, let id = model.presentation.threadID {
            OrbitAskQueuedFollowUpsStrip(ask: ask, threadID: id) { model.shownChat?.id == id }
        }
    }

    // MARK: - Actions - Suggestions

    private func suggestionList(_ sections: [OrbitMobileAddressSuggestions.Section]) -> some View {
        let selectedID = selectedRow(in: sections)?.id
        return ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(sections) { section in
                        Text(verbatim: section.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 16)
                            .padding(.top, section.id == sections.first?.id ? 4 : 16)
                            .padding(.bottom, 6)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(section.rows) { row in
                            suggestionRow(row, isSelected: row.id == selectedID).id(row.id)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: selectedID) { _, id in if let id { scroll.scrollTo(id) } }
        }
    }

    private func suggestionRow(_ row: OrbitMobileAddressSuggestions.Row, isSelected: Bool) -> some View {
        Button(action: row.action) {
            HStack(spacing: 12) {
                suggestionIcon(row)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: row.title)
                    if let subtitle = row.subtitle, !subtitle.isEmpty {
                        Text(verbatim: subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 52)
            .background(isSelected ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 26))
            .contentShape(.rect(cornerRadius: 26))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private func suggestionIcon(_ row: OrbitMobileAddressSuggestions.Row) -> some View {
        if let data = row.faviconData, let image = OrbitFaviconCache.shared.image(for: data) {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: Self.rowIconSize, height: Self.rowIconSize)
                .clipShape(.rect(cornerRadius: 7))
        } else {
            Image(systemName: row.symbol)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: Self.rowIconSize, height: Self.rowIconSize)
                .background(.fill.tertiary, in: .rect(cornerRadius: 7))
        }
    }

    private func height(of sections: [OrbitMobileAddressSuggestions.Section]) -> CGFloat {
        sections.reduce(12) { total, section in
            total + 40 + section.rows.reduce(0) { $0 + ($1.subtitle?.isEmpty == false ? 58 : 52) }
        }
    }

    // MARK: - Actions - Choosing

    /// The row Return opens: the words themselves until an arrow key picks
    /// another.
    private func selectedRow(
        in sections: [OrbitMobileAddressSuggestions.Section]
    ) -> OrbitMobileAddressSuggestions.Row? {
        let rows = sections.flatMap(\.rows)
        let index = selectedIndex ?? 0
        return rows.indices.contains(index) ? rows[index] : nil
    }

    private func submitSelection() {
        if let row = selectedRow(in: suggestions.sections) { row.action() } else { model.send(.submit) }
    }

    private func moveSelection(by step: Int) -> KeyPress.Result {
        let count = suggestions.sections.reduce(0) { $0 + $1.rows.count }
        guard !isAsking, count > 0 else { return .ignored }
        selectedIndex = ((selectedIndex ?? 0) + step + count) % count
        return .handled
    }
}

/// The address or search being typed, selected whole when it opens on an
/// address.
private struct OrbitMobileSearchField: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let submit: () -> Void

    @State private var selection: TextSelection?
    @FocusState private var isFocused: Bool

    private var text: String { model.presentation.search?.text ?? "" }

    // MARK: - Body

    var body: some View {
        HStack(spacing: 4) {
            TextField(
                "Search or enter website name",
                text: Binding(get: { text }, set: { model.send(.typedSearch($0)) }),
                selection: $selection
            )
            .keyboardType(.webSearch)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.go)
            .focused($isFocused)
            .onSubmit(submit)
            if !text.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { model.send(.typedSearch("")) }
                    .labelStyle(.iconOnly)
                    .font(.body)
                    .frame(width: 36, height: 36)
                    .contentShape(.rect)
                    .buttonStyle(.plain)
            }
        }
        .onChange(of: model.presentation.isFieldFocused, initial: true) { _, focused in isFocused = focused }
        .onChange(of: isFocused) { _, focused in
            model.send(.focusChanged(focused))
            // Taking the keyboard puts the caret at the end, so the address is
            // selected once that has happened.
            guard focused, model.presentation.search?.selectsAddress == true else { return }
            Task { @MainActor in
                guard model.presentation.search?.selectsAddress == true else { return }
                selection = TextSelection(range: text.startIndex..<text.endIndex)
            }
        }
    }
}
