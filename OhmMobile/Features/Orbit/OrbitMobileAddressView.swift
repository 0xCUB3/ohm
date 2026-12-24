import SwiftUI

/// The address field while the presentation has it up, and until it is back in
/// the bar it opened out of.
///
/// The field is on screen before it starts to open, so what it costs to build
/// comes out of none of the animation.
struct OrbitMobileAddressPresenter<Field: View>: View {
    // MARK: - Variables

    let isPresented: Bool
    /// Builds the field, open or in its place in the bar.
    @ViewBuilder let field: (_ isOpen: Bool) -> Field

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isOnScreen = false
    @State private var isOpen = false

    private var motion: Animation {
        reduceMotion ? OrbitMobileTokens.contentMotion : OrbitMobileTokens.tabMotion
    }

    // MARK: - Body

    var body: some View {
        ZStack {
            if isPresented || isOnScreen {
                field(isOpen)
                    .allowsHitTesting(isPresented)
                    .transition(.identity)
                    .onAppear { follow(isPresented) }
            }
        }
        // The keyboard leaves in the same update the field closes in, and only
        // this makes the field ride down with it.
        .animation(motion, value: isPresented)
        .onChange(of: isPresented) { _, isPresented in follow(isPresented) }
    }

    // MARK: - Actions

    private func follow(_ isPresented: Bool) {
        guard isPresented != isOpen else { return }
        if isPresented { isOnScreen = true }
        withAnimation(motion) {
            isOpen = isPresented
        } completion: {
            if !self.isPresented, !isOpen { isOnScreen = false }
        }
    }
}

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

    /// What the field offers for the words in it, worked out once for all that shows it.
    private struct Offer {
        var completion: AddressCompletion?
        var sections: [OrbitMobileAddressSuggestions.Section] = []
    }

    // MARK: - Static Variables

    private static let rowIconSize: CGFloat = 30
    private static let cardRadius: CGFloat = 28
    /// The card's share of the window, as Safari's own takes.
    private static let cardWidthShare: CGFloat = 0.75
    private static let cardMaximumWidth: CGFloat = 750
    /// As wide as the toolbar's field opens.
    private static let fieldMaximumWidth: CGFloat = 640

    // MARK: - Variables

    let model: MobileBrowserRootModel
    /// Whether the field is open, or in its place in the bar on the way there
    /// or back.
    let isOpen: Bool
    let isCompact: Bool
    /// Whether the field was in the sidebar, which centers the card over the
    /// page instead of over the toolbar it doesn't have.
    let floatsOverPage: Bool
    let windowWidth: CGFloat
    let toggleLayout: (() -> Void)?
    let togglePrivateBrowsing: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var engine = OrbitPaletteSearchEngine()
    @State private var library = Library.startPage
    @State private var selectedIndex: Int?
    @State private var completes = false
    @State private var switchCount = 0
    @State private var isSearchingChats = false
    @State private var width: CGFloat = 0
    @State private var compactBarHeight = OrbitMobileTokens.iphoneCapsuleHeight + 16
    /// What the field was for while it closes, when the presentation has
    /// already moved on.
    @State private var wasAsking = false

    private var presentation: BrowserPresentation { model.presentation }
    private var isAsking: Bool { presentation.isComposing ? presentation.isAsking : wasAsking }
    /// Whether the keyboard is for finding a chat, which leaves no room for a prompt.
    private var isFindingChat: Bool { isAsking && isSearchingChats && model.openedChatID == nil }
    /// Whether the field takes its place in the bar or its own.
    private var isExpanded: Bool { isOpen || reduceMotion }

    private var suggestions: OrbitMobileAddressSuggestions {
        OrbitMobileAddressSuggestions(
            model: model, engine: engine, completes: completes, supportsSplit: !isCompact, toggleLayout: toggleLayout,
            togglePrivateBrowsing: togglePrivateBrowsing)
    }

    private var offer: Offer {
        guard !isAsking else { return Offer() }
        let suggestions = suggestions
        let completion = suggestions.completion
        return Offer(completion: completion, sections: suggestions.sections(with: completion))
    }

    // MARK: - Body

    var body: some View {
        let offer = offer
        Group {
            if isCompact { compactBody(offer) } else { regularBody(offer) }
        }
        // One modal, rather than a trait on every part of it, which would
        // leave VoiceOver only the last one.
        .accessibilityElement(children: .contain)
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
        .onChange(of: presentation.isAsking, initial: true) { _, isAsking in
            if presentation.isComposing { wasAsking = isAsking }
        }
        .onDisappear { engine.cancel() }
        .sensoryFeedback(.selection, trigger: switchCount)
        .animation(reduceMotion ? nil : OrbitMobileTokens.contentMotion, value: isAsking)
    }

    // MARK: - Actions - iPhone

    private func compactBody(_ offer: Offer) -> some View {
        ZStack(alignment: .bottom) {
            compactStack(offer)
            if !isFindingChat {
                compactBar(offer).onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    compactBarHeight = $0
                }
            }
        }
    }

    private func compactStack(_ offer: Offer) -> some View {
        ZStack {
            // The page would show through as one gives way to the other.
            Color(uiColor: .systemBackground)
            if isAsking {
                OrbitMobileAskStack(
                    model: model, isSearching: $isSearchingChats, bottomInset: isFindingChat ? 0 : compactBarHeight,
                    expand: model.openAskTab)
            } else {
                NavigationStack {
                    compactContent(offer)
                        .safeAreaBar(edge: .bottom, spacing: 0) { Color.clear.frame(height: compactBarHeight) }
                        .toolbar(showsLibrary ? .visible : .hidden, for: .navigationBar)
                        // Behind the content, which ends at the keyboard while it leaves.
                        .containerBackground(
                            Color(uiColor: offer.sections.isEmpty ? .systemGroupedBackground : .systemBackground),
                            for: .navigation
                        )
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { if showsLibrary { ToolbarItem(placement: .principal) { libraryPicker } } }
                }
            }
        }
        // It takes back the keyboard's room at once. Sharing the field's way
        // down, everything in it would move as it fades.
        .transaction(value: presentation.isComposing) { $0.animation = nil }
        .opacity(isOpen ? 1 : 0)
        // The stack makes room for the keyboard inside, where its lists scroll.
        // Were it resized instead, everything in it would move as it closes.
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func compactContent(_ offer: Offer) -> some View {
        if offer.sections.isEmpty {
            libraryContent
                .scrollDismissesKeyboard(.interactively)
                .background(Color(uiColor: .systemGroupedBackground))
        } else {
            suggestionList(offer.sections)
                .background(Color(uiColor: .systemBackground))
        }
    }

    /// A private window has no history or archive to look through.
    private var showsLibrary: Bool {
        !suggestions.isSearching && !model.browser.isPrivateBrowsing
    }

    @ViewBuilder
    private var libraryContent: some View {
        switch library {
        case .startPage:
            OrbitMobileEmptyView(model: model) { model.send(.close) }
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

    private func compactBar(_ offer: Offer) -> some View {
        let height = OrbitMobileTokens.iphoneCapsuleHeight
        let openWidth = presentation.isKeyboardShown ? windowWidth - 16 : OrbitMobileTokens.iphoneBarWidth
        let barWidth = min(OrbitMobileTokens.iphoneBarWidth, windowWidth - 32)
        let fieldWidth = max(120, isExpanded ? openWidth - height - 8 : barWidth - 2 * (height + 8))
        return VStack(spacing: 8) {
            if isAsking {
                Group {
                    OrbitMobileAskOfflineNotice(model: model)
                    queuedPrompts
                    OrbitMobileAskTabs(model: model).padding(.horizontal, 8)
                    if !model.pairedMacs.isEmpty { OrbitMobilePromptOptions(model: model) }
                }
                .opacity(isOpen ? 1 : 0)
            }
            GlassEffectContainer(spacing: 8) {
                HStack(alignment: .bottom, spacing: isExpanded ? 8 : 0) {
                    // The field is laid out at its full width throughout, so
                    // its text stays put while the glass opens around it.
                    field(offer)
                        .opacity(isOpen ? 1 : 0)
                        .overlay {
                            Text(verbatim: model.addressTitle)
                                .font(.body)
                                .lineLimit(1)
                                .padding(.horizontal, 46)
                                .modifier(OrbitMobileFieldHandover(progress: isOpen ? 1 : 0))
                                .accessibilityHidden(true)
                        }
                        .frame(width: fieldWidth)
                        .frame(minHeight: height)
                        .clipShape(.rect(cornerRadius: height / 2))
                        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: height / 2))
                    Button("Close", systemImage: "xmark") { model.send(.close) }
                        .labelStyle(.iconOnly)
                        .font(.title3)
                        .frame(width: height, height: height)
                        .contentShape(.circle)
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .scaleEffect(isExpanded ? 1 : OrbitMobileTokens.entranceScale)
                        .opacity(isOpen ? 1 : 0)
                        .frame(width: isExpanded ? height : 0)
                }
            }
            .modifier(OrbitMobileFieldArrival(progress: isOpen ? 1 : 0))
            .dynamicTypeSize(OrbitMobileTokens.barTextLimit)
        }
        .padding(.top, 8)
        .padding(.bottom, presentation.isKeyboardShown && isOpen ? 8 : 0)
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : OrbitMobileTokens.tabMotion, value: presentation.isKeyboardShown)
    }

    // MARK: - Actions - iPad

    @ViewBuilder
    private func regularBody(_ offer: Offer) -> some View {
        if floatsOverPage { floatingBody(offer) } else { barBody(offer) }
    }

    /// The toolbar's own field, open where it is, with what it offers in a panel under it.
    private func barBody(_ offer: Offer) -> some View {
        GeometryReader { proxy in
            let sections = offer.sections
            let origin = proxy.frame(in: .global).origin
            let bar = (model.barField.map { $0.convert($0.bounds, to: nil) } ?? .zero)
                .offsetBy(dx: -origin.x, dy: -origin.y)
            let room = proxy.size.width - 2 * OrbitMobileTokens.ipadBarButtonsWidth
            let openWidth = max(min(bar.width, room), min(Self.fieldMaximumWidth, room), 240)
            ZStack(alignment: .top) {
                // The bar itself stays in reach, so a tab or button there takes one tap.
                Color.clear
                    .contentShape(.rect)
                    .padding(.top, bar.maxY + model.tabStripHeight)
                    .ignoresSafeArea(edges: [.horizontal, .bottom])
                    .onTapGesture { model.send(.close) }
                    .accessibilityHidden(true)
                VStack(spacing: 8) {
                    // Laid out at its full width throughout, so its text stays put while the glass opens around it.
                    field(offer)
                        .frame(width: openWidth)
                        .frame(minHeight: bar.height)
                        .opacity(isOpen ? 1 : 0)
                        .overlay {
                            Text(verbatim: model.addressTitle)
                                .lineLimit(1)
                                .padding(.horizontal, bar.height)
                                .modifier(OrbitMobileFieldHandover(progress: isOpen ? 1 : 0))
                                .accessibilityHidden(true)
                        }
                        .frame(width: isExpanded ? openWidth : bar.width)
                        .clipShape(.rect(cornerRadius: bar.height / 2))
                        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: bar.height / 2))
                    Group {
                        if !sections.isEmpty {
                            suggestionList(sections)
                                .padding(.top, 8)
                                .frame(height: min(height(of: sections) + 8, proxy.size.height - bar.maxY - 20))
                        }
                    }
                    .frame(width: openWidth)
                    .clipShape(.rect(cornerRadius: Self.cardRadius))
                    // Glass alone lets a busy page through the words.
                    .background(
                        Color(uiColor: .systemBackground).opacity(0.85), in: .rect(cornerRadius: Self.cardRadius)
                    )
                    .glassEffect(.regular, in: .rect(cornerRadius: Self.cardRadius))
                    .opacity(isOpen ? 1 : 0)
                }
                // The toolbar it opens out of takes a page's own light or dark.
                .environment(\.colorScheme, model.barScheme ?? colorScheme)
                .modifier(OrbitMobileFieldArrival(progress: isOpen ? 1 : 0))
                .offset(x: isExpanded ? 0 : bar.midX - proxy.size.width / 2, y: bar.minY)
            }
        }
    }

    /// The field over the page, in one card with what it offers, when the bar it belongs to is the sidebar.
    private func floatingBody(_ offer: Offer) -> some View {
        GeometryReader { proxy in
            let sections = offer.sections
            ZStack(alignment: .top) {
                Color.black.opacity(isOpen ? 0.24 : 0)
                    .contentShape(.rect)
                    .ignoresSafeArea()
                    .onTapGesture { model.send(.close) }
                    .accessibilityHidden(true)
                VStack(spacing: 0) {
                    field(offer)
                        .frame(minHeight: OrbitMobileTokens.ipadFieldHeight)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                    if !sections.isEmpty {
                        suggestionList(sections)
                            .frame(height: min(height(of: sections), proxy.size.height * 0.7))
                    }
                }
                .frame(width: min(Self.cardMaximumWidth, max(320, proxy.size.width * Self.cardWidthShare)))
                .clipShape(.rect(cornerRadius: Self.cardRadius))
                .glassEffect(.regular, in: .rect(cornerRadius: Self.cardRadius))
                .scaleEffect(isExpanded ? 1 : OrbitMobileTokens.entranceScale, anchor: .top)
                .opacity(isOpen ? 1 : 0)
                .padding(.top, min(proxy.size.height * 0.22, 220))
            }
        }
    }

    // MARK: - Actions - Field

    private func field(_ offer: Offer) -> some View {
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
                OrbitMobileSearchField(
                    model: model, completes: $completes,
                    completion: selectedIndex ?? 0 == 0 ? offer.completion : nil
                ) { submitSelection() }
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
        if let row = selectedRow(in: offer.sections) { row.action() } else { model.send(.submit) }
    }

    private func moveSelection(by step: Int) -> KeyPress.Result {
        let count = offer.sections.reduce(0) { $0 + $1.rows.count }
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
    @Binding var completes: Bool
    /// The address the words begin, whose rest shows after them as if it were selected.
    let completion: AddressCompletion?
    let submit: () -> Void

    @State private var selection: TextSelection?
    /// The words on their way out once the search has closed.
    @State private var lastText = ""
    @FocusState private var isFocused: Bool

    private var text: String { model.presentation.search?.text ?? lastText }

    // MARK: - Body

    var body: some View {
        HStack(spacing: 4) {
            TextField(
                "Search or enter website name",
                text: Binding(
                    get: { text },
                    set: {
                        guard $0 != text else { return }
                        completes = $0.count > text.count || model.presentation.search?.selectsAddress == true
                        model.send(.typedSearch($0))
                    }),
                selection: $selection
            )
            .keyboardType(.webSearch)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.go)
            .focused($isFocused)
            .onSubmit(submit)
            .onKeyPress(.rightArrow) {
                guard completion != nil else { return .ignored }
                accept()
                return .handled
            }
            .overlay(alignment: .leading) {
                if let completion {
                    HStack(spacing: 0) {
                        Text(verbatim: text).hidden()
                        Text(verbatim: completion.suffix)
                            .background { Rectangle().fill(.tint).opacity(0.25) }
                            .onTapGesture(perform: accept)
                    }
                    .lineLimit(1)
                    .accessibilityHidden(true)
                }
            }
            if !text.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { model.send(.typedSearch("")) }
                    .labelStyle(.iconOnly)
                    .font(.body)
                    .frame(width: 36, height: 36)
                    .contentShape(.rect)
                    .buttonStyle(.plain)
            }
        }
        .onChange(of: model.presentation.search?.text, initial: true) { _, text in
            if let text { lastText = text }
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

extension OrbitMobileSearchField {
    /// Makes the whole address the words, to go on writing it.
    private func accept() {
        guard let completion else { return }
        completes = false
        let address = completion.typed + completion.suffix
        model.send(.typedSearch(address))
        selection = TextSelection(insertionPoint: address.endIndex)
    }
}

/// The other half of `OrbitMobileFieldHandover`: the field shows from the first
/// moment it leaves the bar to the last before it is back.
private struct OrbitMobileFieldArrival: ViewModifier, Animatable {
    var progress: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content.animation(nil) { $0.opacity(Double(min(1, max(0, progress) * 8))) }
    }
}
