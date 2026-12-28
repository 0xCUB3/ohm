import GameController
import SwiftUI

/// The address field while presented and until back in its bar, mounted early so building it never stalls animation.
struct OrbitMobileAddressPresenter<Field: View>: View {
    let isPresented: Bool
    @ViewBuilder let field: (_ isOpen: Bool) -> Field
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isOnScreen = false
    @State private var isOpen = false
    private var motion: Animation { reduceMotion ? OrbitMobileTokens.contentMotion : OrbitMobileTokens.tabMotion }

    var body: some View {
        ZStack {
            if isPresented || isOnScreen {
                field(isOpen)
                    .allowsHitTesting(isPresented)
                    .accessibilityHidden(!isPresented)
                    .transition(.identity)
                    .onAppear { follow(isPresented) }
            }
        }
        // Only this makes the field ride down with the keyboard as it leaves.
        .animation(motion, value: isPresented)
        .onChange(of: isPresented) { _, isPresented in follow(isPresented) }
    }

    private func follow(_ isPresented: Bool) {
        guard isPresented != isOpen else {
            if !isPresented { isOnScreen = false }
            return
        }
        if isPresented { isOnScreen = true }
        withAnimation(motion) {
            isOpen = isPresented
        } completion: {
            if !self.isPresented, !isOpen { isOnScreen = false }
        }
    }
}

/// Editing the address, searching and asking, above the keyboard on iPhone or in a card at the top on iPad.
struct OrbitMobileAddressView: View {
    // MARK: - Types

    private enum Library: Hashable {
        case startPage
        case history
        case archive
    }
    private struct Offer {
        var completion: AddressCompletion?
        var sections: [OrbitMobileAddressSuggestions.Section] = []
        var showsLibrary = false
    }

    // MARK: - Static Variables

    private static let rowIconSize: CGFloat = 30
    private static let cardRadius: CGFloat = 28
    private static let cardWidthShare: CGFloat = 0.75
    private static let cardMaximumWidth: CGFloat = 750
    private static let fieldMaximumWidth: CGFloat = 640
    /// How tall the card's suggestions get before the card moves up for them, and how short before it covers the toolbar.
    private static let cardSuggestionsHeight: CGFloat = 280
    private static let cardMinimumSuggestionsHeight: CGFloat = 80

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let isOpen: Bool
    let isCompact: Bool
    let floatsOverPage: Bool
    let windowWidth: CGFloat
    let keyboardOverlap: CGFloat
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
    @State private var showsChatList = false
    @State private var width: CGFloat = 0
    @State private var compactBarHeight = OrbitMobileTokens.iphoneCapsuleHeight + 16
    @State private var wasAsking = false
    @State private var holdsSplitKeys = false

    private var presentation: BrowserPresentation { model.presentation }
    private var isAsking: Bool {
        OhmAIFeatures.shared.isEnabled && (presentation.isComposing ? presentation.isAsking : wasAsking)
    }
    private var isFindingChat: Bool { isAsking && isSearchingChats && model.openedChatID == nil }
    /// How much of the bottom the field and what goes with it cover above the keyboard.
    private var compactBottomInset: CGFloat { isFindingChat ? 0 : compactBarHeight }
    private var isExpanded: Bool { isOpen || reduceMotion }
    private var fieldHeight: CGFloat {
        isCompact ? OrbitMobileTokens.iphoneCapsuleHeight : OrbitMobileTokens.ipadFieldHeight
    }
    private var suggestions: OrbitMobileAddressSuggestions {
        OrbitMobileAddressSuggestions(
            model: model, engine: engine, completes: completes, supportsSplit: !isCompact,
            toggleLayout: toggleLayout, togglePrivateBrowsing: togglePrivateBrowsing)
    }
    private var offer: Offer {
        guard !isAsking else { return Offer() }
        let suggestions = suggestions
        let completion = suggestions.completion
        return Offer(
            completion: completion, sections: suggestions.sections(with: completion),
            showsLibrary: !suggestions.isSearching && !model.browser.isPrivateBrowsing)
    }

    // MARK: - Body

    var body: some View {
        let offer = offer
        Group { if isCompact { compactBody(offer) } else { regularBody(offer) } }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(isOpen ? .isModal : [])
            .accessibilityHidden(!isOpen && !presentation.isComposing)
            .accessibilityAction(.escape) { model.send(.close) }
            .onKeyPress(.escape) {
                model.send(.close)
                return .handled
            }
            .onKeyPress(.return, phases: .down) { press in
                guard !isAsking, !isCompact, press.modifiers == .shift else { return .ignored }
                submitSelection(.splitView)
                return .handled
            }
            .onKeyPress(.upArrow) { moveSelection(by: -1) }.onKeyPress(.downArrow) { moveSelection(by: 1) }
            .background {
                if !isCompact, presentation.isComposing, !isAsking {
                    OrbitMobileSplitKeyObserver(isHeld: $holdsSplitKeys)
                }
            }
            .onChange(of: presentation.search?.text, initial: true) {
                selectedIndex = nil
                suggestions.refresh()
            }
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
            .onChange(of: presentation.isAsking, initial: true) { _, isAsking in
                if presentation.isComposing { wasAsking = isAsking }
            }
            .onChange(of: presentation.isComposing) { _, composing in
                if !composing {
                    showsChatList = false
                    holdsSplitKeys = false
                }
            }
            .onChange(of: model.openedChatID) { _, id in
                if id != nil { showsChatList = false }
            }
            .onDisappear {
                holdsSplitKeys = false
                engine.cancel()
            }
            .sensoryFeedback(.selection, trigger: switchCount)
            .animation(OhmMotion.resolved(OrbitMobileTokens.contentMotion, reduceMotion: reduceMotion), value: isAsking)
    }

    // MARK: - Actions - iPhone

    private func compactBody(_ offer: Offer) -> some View {
        ZStack(alignment: .bottom) {
            compactStack(offer)
            if !isFindingChat {
                compactBar(offer).onGeometryChange(for: CGFloat.self, of: \.size.height) { height in
                    // The transcript moves along with a prompt that grows.
                    withAnimation(
                        isAsking && isOpen ? OhmMotion.resolved(OhmMotion.micro, reduceMotion: reduceMotion) : nil
                    ) { compactBarHeight = height }
                }
            }
        }
        .background {
            Color(uiColor: isAsking || !offer.sections.isEmpty ? .systemBackground : .systemGroupedBackground)
                .opacity(isOpen ? 1 : 0)
                .ignoresSafeArea()
        }
    }

    private func compactStack(_ offer: Offer) -> some View {
        ZStack {
            Color(uiColor: isAsking || !offer.sections.isEmpty ? .systemBackground : .systemGroupedBackground)
            if isAsking {
                let hasChats = !model.chats().isEmpty
                if model.openedChatID == nil, !isSearchingChats, !showsChatList || !hasChats {
                    NavigationStack {
                        OrbitMobileAskConversation(model: model, chatID: model.shownChat?.id)
                            .orbitMobileAskPage(bottomInset: compactBottomInset)
                            .toolbar {
                                if hasChats {
                                    ToolbarItem(placement: .topBarLeading) {
                                        Button("Chats", systemImage: "bubble.left.and.text.bubble.right") {
                                            showsChatList = true
                                        }
                                    }
                                }
                                if model.canChat {
                                    ToolbarItem(placement: .topBarTrailing) {
                                        Button(
                                            "Open as Tab", systemImage: "arrow.up.left.and.arrow.down.right",
                                            action: model.openAskTab)
                                    }
                                }
                            }
                    }
                } else {
                    OrbitMobileAskStack(
                        model: model, isSearching: $isSearchingChats, showsChatList: $showsChatList,
                        bottomInset: compactBottomInset, expand: model.openAskTab)
                }
            } else {
                let showsBottomScrollEdge = !offer.sections.isEmpty || library != .startPage
                NavigationStack {
                    compactContent(offer)
                        .safeAreaBar(edge: .bottom, spacing: 0) {
                            Color.clear.frame(height: compactBottomInset).allowsHitTesting(false)
                        }
                        .scrollEdgeEffectStyle(showsBottomScrollEdge ? .soft : nil, for: .bottom)
                        .scrollEdgeEffectHidden(!showsBottomScrollEdge, for: .bottom)
                        .toolbar(offer.showsLibrary ? .visible : .hidden, for: .navigationBar)
                        .containerBackground(
                            Color(uiColor: offer.sections.isEmpty ? .systemGroupedBackground : .systemBackground),
                            for: .navigation
                        )
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { if offer.showsLibrary { ToolbarItem(placement: .principal) { libraryPicker } } }
                }
            }
        }
        // Take back the keyboard's room at once so contents do not shift while fading out.
        .transaction(value: presentation.isComposing) { $0.animation = nil }
        .opacity(isOpen ? 1 : 0)
        .ignoresSafeArea(edges: .top)
    }

    @ViewBuilder private func compactContent(_ offer: Offer) -> some View {
        if offer.sections.isEmpty {
            libraryContent.scrollDismissesKeyboard(.interactively).background(Color(uiColor: .systemGroupedBackground))
        } else {
            suggestionList(offer.sections).background(Color(uiColor: .systemBackground))
        }
    }

    @ViewBuilder private var libraryContent: some View {
        switch library {
        case .startPage: OrbitMobileEmptyView(model: model) { model.send(.close) }
        case .history: OrbitMobileHistoryList(model: model, showsClearInToolbar: false)
        case .archive: OrbitMobileArchiveList(model: model)
        }
    }

    private var libraryPicker: some View {
        Picker("Library", selection: $library) {
            Label("Start Page", systemImage: "square.grid.3x3.fill").tag(Library.startPage)
            Label("History", systemImage: "clock").tag(Library.history)
            Label("Archive", systemImage: "archivebox").tag(Library.archive)
        }
        .pickerStyle(.segmented).labelStyle(.iconOnly).frame(width: max(0, width - 32))
    }

    private func compactBar(_ offer: Offer) -> some View {
        let height = OrbitMobileTokens.iphoneCapsuleHeight
        let openWidth = max(120, windowWidth > 32 ? windowWidth - 32 : OrbitMobileTokens.iphoneBarWidth)
        let barWidth = min(OrbitMobileTokens.iphoneBarWidth, openWidth)
        let fieldWidth = max(120, isExpanded ? openWidth - height - 8 : barWidth - 2 * (height + 8))
        let otherReturnTab =
            isAsking ? model.returnWebTab.flatMap { $0.id == model.browser.shownTab?.id ? nil : $0 } : nil
        return VStack(spacing: 8) {
            if isAsking {
                Group {
                    OrbitMobileAskOfflineNotice(model: model).padding(.horizontal, 12)
                    queuedPrompts
                    if let otherReturnTab {
                        OrbitMobileWebTabReturnChip(
                            tab: otherReturnTab,
                            favicons: model.browser.core.state.favicons
                        ) {
                            model.returnToWebTab(otherReturnTab.id)
                        }
                        .padding(.horizontal, 16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .transition(OhmMotion.inPlaceTransition)
                    }
                    OrbitMobileAskQuestion(model: model).padding(.horizontal, 16)
                    OrbitMobileAskTabs(model: model).padding(.horizontal, 16)
                    OrbitMobileAskDraftAttachments(model: model, edgeInset: 16)
                    if model.pendingQuestion == nil, !model.pairedMacs.isEmpty || model.canAskLocally {
                        OrbitMobilePromptOptions(model: model, edgeInset: 0)
                    }
                }
                .opacity(isOpen ? 1 : 0)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            GlassEffectContainer(spacing: 8) {
                HStack(alignment: .bottom, spacing: isExpanded ? 8 : 0) {
                    handoverField(
                        offer, openWidth: fieldWidth, frameWidth: fieldWidth,
                        minHeight: height, titlePadding: 46, titleFont: .body)
                    Button {
                        model.send(.close)
                    } label: {
                        Image(systemName: "xmark").font(.title3).frame(width: height, height: height)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain).accessibilityLabel("Close")
                    .glassEffect(OrbitMobileTokens.barGlass(for: colorScheme), in: .circle)
                    .scaleEffect(isExpanded ? 1 : OrbitMobileTokens.entranceScale)
                    .opacity(isOpen ? 1 : 0).frame(width: isExpanded ? height : 0)
                    .allowsHitTesting(isOpen)
                    .accessibilityHidden(!isOpen)
                }
            }
            .accessibilityElement(children: .contain)
            .modifier(OrbitMobileFieldHandover(progress: isOpen ? 1 : 0, isArrival: true))
            .dynamicTypeSize(OrbitMobileTokens.barTextLimit)
        }
        .padding(.top, 8).padding(.bottom, presentation.isKeyboardShown && isOpen ? 8 : 0).frame(maxWidth: .infinity)
        .background {
            if !isAsking, offer.sections.isEmpty, library == .startPage {
                Color(uiColor: .systemGroupedBackground)
                    .opacity(isOpen ? 1 : 0)
                    .ignoresSafeArea(edges: .bottom)
            }
        }
        .animation(
            OhmMotion.resolved(OrbitMobileTokens.tabMotion, reduceMotion: reduceMotion),
            value: presentation.isKeyboardShown
        )
        .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: otherReturnTab?.id)
        .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: model.pendingQuestion?.id)
    }

    // MARK: - Actions - iPad

    @ViewBuilder private func regularBody(_ offer: Offer) -> some View {
        if floatsOverPage { floatingBody(offer) } else { barBody(offer) }
    }

    private func visibleBottom(in proxy: GeometryProxy) -> CGFloat {
        let globalFrame = proxy.frame(in: .global)
        guard keyboardOverlap > 0 else { return proxy.size.height }
        let windowMaxY =
            model.overview.hostView?.window?.bounds.maxY
            ?? model.barField?.window?.bounds.maxY
            ?? globalFrame.maxY
        return max(0, windowMaxY - keyboardOverlap - globalFrame.minY)
    }

    private func barBody(_ offer: Offer) -> some View {
        GeometryReader { proxy in
            let sections = offer.sections
            let origin = proxy.frame(in: .global).origin
            let bar = (model.barField.map { $0.convert($0.bounds, to: nil) } ?? .zero)
                .offsetBy(dx: -origin.x, dy: -origin.y)
            let room = proxy.size.width - 2 * OrbitMobileTokens.ipadBarButtonsWidth
            let openWidth = max(min(bar.width, room), min(Self.fieldMaximumWidth, room), 240)
            let maxSuggestionHeight = max(Self.cardMinimumSuggestionsHeight, visibleBottom(in: proxy) - bar.maxY - 20)
            ZStack(alignment: .top) {
                // Keep the bar reachable so a tab or button there takes one tap.
                Color.clear.contentShape(.rect).padding(.top, bar.maxY + model.tabStripHeight)
                    .ignoresSafeArea(edges: [.horizontal, .bottom])
                    .onTapGesture { model.send(.close) }.accessibilityHidden(true)
                VStack(spacing: 8) {
                    handoverField(
                        offer, openWidth: openWidth, frameWidth: isExpanded ? openWidth : bar.width,
                        minHeight: bar.height, titlePadding: bar.height)
                    Group {
                        if !sections.isEmpty {
                            suggestionList(sections).padding(.top, 8)
                                .frame(height: min(height(of: sections) + 8, maxSuggestionHeight))
                        }
                    }
                    .frame(width: openWidth).clipShape(.rect(cornerRadius: Self.cardRadius))
                    .background(
                        Color(uiColor: .systemBackground).opacity(0.85), in: .rect(cornerRadius: Self.cardRadius)
                    )
                    .glassEffect(.regular, in: .rect(cornerRadius: Self.cardRadius)).opacity(isOpen ? 1 : 0)
                }
                .environment(\.colorScheme, model.barScheme ?? colorScheme)
                .modifier(OrbitMobileFieldHandover(progress: isOpen ? 1 : 0, isArrival: true))
                .offset(x: isExpanded ? 0 : bar.midX - proxy.size.width / 2, y: bar.minY)
            }
        }
    }

    private func floatingBody(_ offer: Offer) -> some View {
        GeometryReader { proxy in
            let sections = offer.sections
            let visibleHeight = max(120, visibleBottom(in: proxy))
            let fieldChrome = OrbitMobileTokens.ipadFieldHeight + 18
            // Low on the page where the keyboard leaves room, and else clear of the toolbar unless that is too tight.
            let room = visibleHeight - fieldChrome - 16
            let topPadding = max(
                min(proxy.size.height * 0.22, 220, room - Self.cardSuggestionsHeight),
                min(OrbitMobileTokens.ipadTopbarHeight + 16, room - 2 * Self.cardMinimumSuggestionsHeight),
                12)
            let maxSuggestionHeight = max(
                Self.cardMinimumSuggestionsHeight, min(proxy.size.height * 0.7, room - topPadding))
            ZStack(alignment: .top) {
                Color.black.opacity(isOpen ? 0.24 : 0).contentShape(.rect).ignoresSafeArea()
                    .onTapGesture { model.send(.close) }.accessibilityHidden(true)
                VStack(spacing: 0) {
                    field(offer).frame(minHeight: OrbitMobileTokens.ipadFieldHeight)
                        .padding(.horizontal, 12).padding(.vertical, 9)
                    if !sections.isEmpty {
                        suggestionList(sections).frame(height: min(height(of: sections), maxSuggestionHeight))
                    }
                }
                .frame(width: min(Self.cardMaximumWidth, max(320, proxy.size.width * Self.cardWidthShare)))
                .clipShape(.rect(cornerRadius: Self.cardRadius))
                .background(
                    Color(uiColor: .systemBackground).opacity(0.85), in: .rect(cornerRadius: Self.cardRadius)
                )
                .glassEffect(.regular, in: .rect(cornerRadius: Self.cardRadius))
                .scaleEffect(isExpanded ? 1 : OrbitMobileTokens.entranceScale, anchor: .top)
                .opacity(isOpen ? 1 : 0).padding(.top, topPadding)
            }
        }
    }

    // MARK: - Actions - Field

    /// Laid out at its full width throughout so text stays put while the glass opens around it. One line makes a
    /// capsule, and a prompt of several a card with the same corners.
    private func handoverField(
        _ offer: Offer, openWidth: CGFloat, frameWidth: CGFloat, minHeight: CGFloat,
        titlePadding: CGFloat, titleFont: Font? = nil
    ) -> some View {
        field(offer).frame(width: openWidth)
            .modifier(OrbitMobileGrowingField(minHeight: minHeight, grows: isAsking && isOpen))
            .opacity(isOpen ? 1 : 0)
            .overlay {
                Text(verbatim: model.addressTitle).font(titleFont).lineLimit(1).padding(.horizontal, titlePadding)
                    .modifier(OrbitMobileFieldHandover(progress: isOpen ? 1 : 0)).accessibilityHidden(true)
            }
            .frame(width: frameWidth).clipShape(.rect(cornerRadius: minHeight / 2))
            .glassEffect(
                isCompact ? OrbitMobileTokens.barGlass(for: colorScheme) : .regular.interactive(),
                in: .rect(cornerRadius: minHeight / 2)
            )
            .allowsHitTesting(isOpen)
            .accessibilityElement(children: .contain)
            .accessibilityHidden(!isOpen)
    }

    private func field(_ offer: Offer) -> some View {
        let canSwitchMode = OhmAIFeatures.shared.isEnabled && presentation.conversation != nil
        return HStack(alignment: .bottom, spacing: 8) {
            if isAsking, canSwitchMode {
                Button("Switch to Search", systemImage: "magnifyingglass") {
                    switchCount += 1
                    model.switchToSearch()
                }
                .labelStyle(.iconOnly).foregroundStyle(.secondary)
                .frame(width: isCompact ? 34 : 32, height: fieldHeight).contentShape(.rect).buttonStyle(.plain)
            } else if !isCompact {
                Image(systemName: isAsking ? "sparkles" : "magnifyingglass").foregroundStyle(.secondary)
                    .frame(width: 24, height: OrbitMobileTokens.ipadFieldHeight)
            }
            if isAsking {
                OrbitMobilePromptField(model: model, followsPresentation: true).padding(.vertical, isCompact ? 13 : 11)
                OrbitMobilePromptButton(model: model).padding(.bottom, isCompact ? 9 : 7)
            } else {
                OrbitMobileSearchField(
                    model: model, completes: $completes,
                    completion: selectedIndex ?? 0 == 0 ? offer.completion : nil,
                    isCompact: isCompact,
                    holdsSplitKeys: holdsSplitKeys,
                    submit: submitSelection
                )
                .frame(height: fieldHeight)
                if canSwitchMode {
                    Button("Switch to Agents", systemImage: "sparkles") {
                        switchCount += 1
                        model.startAsking()
                    }
                    .labelStyle(.iconOnly).frame(width: 36, height: fieldHeight).contentShape(.rect).buttonStyle(.plain)
                }
            }
        }
        .padding(.leading, isAsking && canSwitchMode ? 6 : (isCompact ? 14 : 8))
        .padding(.trailing, isAsking ? 8 : 6)
    }

    @ViewBuilder private var queuedPrompts: some View {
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
                        Text(verbatim: section.title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 16).padding(.bottom, 6)
                            .padding(.top, section.id == sections.first?.id ? 4 : 16).accessibilityAddTraits(.isHeader)
                        ForEach(section.rows) { row in suggestionRow(row, isSelected: row.id == selectedID).id(row.id) }
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: selectedID) { _, id in if let id { scroll.scrollTo(id) } }
        }
    }

    private func suggestionRow(_ row: OrbitMobileAddressSuggestions.Row, isSelected: Bool) -> some View {
        Button(action: { row.action(holdsSplitKeys ? .splitView : .here) }) {
            HStack(spacing: 12) {
                suggestionIcon(row)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: row.title)
                    if let subtitle = row.subtitle, !subtitle.isEmpty {
                        Text(verbatim: subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if isSelected, holdsSplitKeys, row.canOpenInSplit, let title = PaletteOpening.splitView.title {
                    Text(title)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 52)
            .background {
                RoundedRectangle(cornerRadius: 26, style: .continuous).fill(.fill.tertiary).opacity(isSelected ? 1 : 0)
            }
            .contentShape(.rect(cornerRadius: 26))
        }
        .buttonStyle(.plain).hoverEffect(.highlight).accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private func suggestionIcon(_ row: OrbitMobileAddressSuggestions.Row) -> some View {
        if let data = row.faviconData, let image = OrbitFaviconCache.shared.image(for: data) {
            Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
                .frame(width: Self.rowIconSize, height: Self.rowIconSize).clipShape(.rect(cornerRadius: 7))
        } else {
            Image(systemName: row.symbol).font(.callout).foregroundStyle(.secondary)
                .frame(width: Self.rowIconSize, height: Self.rowIconSize)
                .background(.fill.tertiary, in: .rect(cornerRadius: 7))
        }
    }

    private func height(of sections: [OrbitMobileAddressSuggestions.Section]) -> CGFloat {
        sections.reduce(12) { total, section in
            total + 40 + section.rows.reduce(0) { $0 + ($1.subtitle?.isEmpty == false ? 58 : 52) }
        }
    }

    // MARK: - Actions - Completion

    /// Whether a hardware-keyboard press should accept the inline completion
    /// rather than letting `UITextField` handle cursor or selection movement.
    static func shouldAcceptCompletion(
        for key: KeyEquivalent,
        modifiers: EventModifiers,
        selection: TextSelection?,
        text: String,
        hasCompletion: Bool,
        layoutDirection: LayoutDirection
    ) -> Bool {
        guard hasCompletion,
            key == .rightArrow,
            modifiers.isEmpty,
            layoutDirection == .leftToRight,
            let selection,
            selection.isInsertion,
            case .selection(let range) = selection.indices
        else { return false }
        return range.lowerBound == text.endIndex && range.upperBound == text.endIndex
    }

    // MARK: - Actions - Choosing

    private func selectedRow(
        in sections: [OrbitMobileAddressSuggestions.Section]
    ) -> OrbitMobileAddressSuggestions.Row? {
        var remaining = selectedIndex ?? 0
        guard remaining >= 0 else { return nil }
        for section in sections {
            if remaining < section.rows.count { return section.rows[remaining] }
            remaining -= section.rows.count
        }
        return nil
    }

    private func submitSelection(_ opening: PaletteOpening = .here) {
        if let row = selectedRow(in: offer.sections) {
            row.action(opening)
        } else if opening == .splitView {
            suggestions.openTyped(opening: .splitView)
        } else {
            model.send(.submit)
        }
    }

    private func moveSelection(by step: Int) -> KeyPress.Result {
        let count = offer.sections.reduce(0) { $0 + $1.rows.count }
        guard !isAsking, count > 0 else { return .ignored }
        selectedIndex = ((selectedIndex ?? 0) + step + count) % count
        return .handled
    }
}

/// The address or search being typed, selected whole when it opens on an address.
private struct OrbitMobileSearchField: View {
    let model: MobileBrowserRootModel
    @Binding var completes: Bool
    let completion: AddressCompletion?
    let isCompact: Bool
    let holdsSplitKeys: Bool
    let submit: (PaletteOpening) -> Void
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var selection: TextSelection?
    @State private var lastText = ""
    @FocusState private var isFocused: Bool
    private var text: String { model.presentation.search?.text ?? lastText }

    var body: some View {
        let text = text
        return HStack(spacing: 4) {
            TextField(
                "Search or enter website name",
                text: Binding(
                    get: { text },
                    set: { next in
                        let current = self.text
                        guard next != current else { return }
                        completes = next.count > current.count || model.presentation.search?.selectsAddress == true
                        model.send(.typedSearch(next))
                    }),
                selection: $selection
            )
            .keyboardType(.webSearch).textInputAutocapitalization(.never).autocorrectionDisabled()
            .submitLabel(.go).focused($isFocused).onSubmit { submit(holdsSplitKeys ? .splitView : .here) }
            .onKeyPress(.return, phases: .down) { press in
                guard !isCompact, press.modifiers == .shift else { return .ignored }
                submit(.splitView)
                return .handled
            }
            .onKeyPress(.rightArrow, phases: .down) { press in
                guard
                    OrbitMobileAddressView.shouldAcceptCompletion(
                        for: press.key, modifiers: press.modifiers, selection: selection,
                        text: self.text, hasCompletion: completion != nil, layoutDirection: layoutDirection)
                else { return .ignored }
                accept()
                return .handled
            }
            .overlay(alignment: .leading) {
                if let completion {
                    HStack(spacing: 0) {
                        Text(verbatim: text).hidden()
                        Text(verbatim: completion.suffix).background { Rectangle().fill(.tint).opacity(0.25) }
                            .onTapGesture(perform: accept)
                    }
                    .lineLimit(1).accessibilityHidden(true)
                }
            }
            if !text.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { model.send(.typedSearch("")) }
                    .labelStyle(.iconOnly).font(.body).foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(.circle).buttonStyle(.plain)
            }
        }
        .accessibilityElement(children: .contain)
        .onChange(of: model.presentation.search?.text, initial: true) { _, text in if let text { lastText = text } }
        .onChange(of: model.presentation.isFieldFocused, initial: true) { _, focused in isFocused = focused }
        .onChange(of: isFocused) { _, focused in
            model.send(.focusChanged(focused))
            guard focused, model.presentation.search?.selectsAddress == true else { return }
            Task { @MainActor in
                guard model.presentation.search?.selectsAddress == true else { return }
                selection = TextSelection(range: text.startIndex..<text.endIndex)
            }
        }
    }

    private func accept() {
        guard let completion else { return }
        completes = false
        let address = completion.typed + completion.suffix
        model.send(.typedSearch(address))
        selection = TextSelection(insertionPoint: address.endIndex)
    }
}

/// Tracks whether only the Shift key is held on a hardware keyboard so iPad
/// shows the Split View badge on the selected suggestion row, matching Mac.
private struct OrbitMobileSplitKeyObserver: View {
    @Binding var isHeld: Bool
    @State private var monitor = Monitor()

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                monitor.start { held in
                    if isHeld != held { isHeld = held }
                }
            }
            .onDisappear {
                monitor.stop()
                isHeld = false
            }
    }

    @MainActor
    private final class Monitor {
        private var onChange: ((Bool) -> Void)?
        private var observers: [NSObjectProtocol] = []
        private weak var attachedInput: GCKeyboardInput?

        func start(onChange: @escaping (Bool) -> Void) {
            stop()
            self.onChange = onChange
            let center = NotificationCenter.default
            observers = [
                center.addObserver(forName: .GCKeyboardDidConnect, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.attach() }
                },
                center.addObserver(forName: .GCKeyboardDidDisconnect, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.detach()
                        self?.onChange?(false)
                    }
                },
                center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) {
                    [weak self] _ in
                    MainActor.assumeIsolated { self?.onChange?(false) }
                },
            ]
            attach()
        }

        func stop() {
            detach()
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers.removeAll()
            onChange = nil
        }

        private func attach() {
            detach()
            guard let input = GCKeyboard.coalesced?.keyboardInput else {
                onChange?(false)
                return
            }
            attachedInput = input
            input.keyChangedHandler = { [weak self] keyboard, _, _, _ in
                let holdsOnlyShift = Self.holdsOnlyShift(keyboard)
                Task { @MainActor [weak self] in
                    self?.onChange?(holdsOnlyShift)
                }
            }
            onChange?(Self.holdsOnlyShift(input))
        }

        private func detach() {
            attachedInput?.keyChangedHandler = nil
            attachedInput = nil
        }

        nonisolated private static func holdsOnlyShift(_ keyboard: GCKeyboardInput) -> Bool {
            let holdsShift =
                keyboard.button(forKeyCode: .leftShift)?.isPressed == true
                || keyboard.button(forKeyCode: .rightShift)?.isPressed == true
            let holdsOther =
                keyboard.button(forKeyCode: .leftGUI)?.isPressed == true
                || keyboard.button(forKeyCode: .rightGUI)?.isPressed == true
                || keyboard.button(forKeyCode: .leftAlt)?.isPressed == true
                || keyboard.button(forKeyCode: .rightAlt)?.isPressed == true
                || keyboard.button(forKeyCode: .leftControl)?.isPressed == true
                || keyboard.button(forKeyCode: .rightControl)?.isPressed == true
            return holdsShift && !holdsOther
        }
    }
}
