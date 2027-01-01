import GameController
import SwiftUI

/// The address field while presented and until back in its bar, driven by one animation.
struct OrbitMobileAddressPresenter<Field: View>: View {
    let isPresented: Bool
    /// Whether the bar it closes into is on screen. Without one it goes at once.
    let returnsToBar: Bool
    @ViewBuilder let field: (_ isOpen: Bool) -> Field
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isOnScreen = false
    @State private var isOpen = false
    private var motion: Animation { reduceMotion ? OrbitMobileTokens.contentMotion : OhmMotion.tabs }

    var body: some View {
        ZStack {
            if isPresented || isOnScreen && returnsToBar {
                field(isOpen)
                    .allowsHitTesting(isPresented)
                    .accessibilityHidden(!isPresented)
                    .transition(.identity)
            }
        }
        // Keeps the field riding down with the keyboard as it leaves.
        .animation(returnsToBar || isPresented ? motion : nil, value: isPresented)
        .onChange(of: isPresented, initial: true) { _, presented in
            guard isOpen != presented else { return }
            guard returnsToBar || presented else {
                (isOpen, isOnScreen) = (false, false)
                return
            }
            isOnScreen = true
            withAnimation(motion) {
                isOpen = presented
            } completion: {
                if !isOpen { isOnScreen = false }
            }
        }
    }
}

/// Cross-fades the bar address (`isArrival: false`) and the opening field (`isArrival: true`).
struct OrbitMobileFieldHandover: ViewModifier, Animatable {
    var progress: CGFloat
    var isArrival = false
    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let ramp = min(1, max(0, progress) * 8)
        content
            .animation(nil) { $0.opacity(Double(isArrival ? ramp : 1 - ramp)) }
            .accessibilityHidden(isArrival ? ramp <= 0.05 : ramp >= 0.95)
    }
}

/// Editing the address and searching, above the keyboard on iPhone or in a card at the top on iPad.
struct OrbitMobileAddressView: View {
    // MARK: - Types

    private enum Library: Hashable { case startPage, history, archive }
    private typealias Offer = OrbitMobileAddressSuggestions.Offer

    // MARK: - Static Variables

    private static let cardRadius: CGFloat = 28
    private static let fieldMaximumWidth: CGFloat = 640
    private static let cardMinimumSuggestionsHeight: CGFloat = 80

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let isOpen: Bool
    let isCompact: Bool
    let keyboardOverlap: CGFloat
    let togglePrivateBrowsing: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var engine = OrbitPaletteSearchEngine()
    /// The last search, whose suggestions stay while the field leaves.
    @State private var lastSearch: BrowserAddressSearch?
    @State private var library = Library.startPage
    @State private var selectedIndex: Int?
    @State private var completes = false
    @State private var askCount = 0
    @State private var width: CGFloat = 0
    @State private var holdsSplitKeys = false

    private var presentation: BrowserPresentation { model.presentation }
    private var compactBarHeight: CGFloat {
        OrbitMobileTokens.iphoneCapsuleHeight + 8 + (presentation.isKeyboardShown && isOpen ? 8 : 0)
    }
    private var canAsk: Bool { model.offersAgents && presentation.conversation != nil }
    private var isExpanded: Bool { isOpen || reduceMotion }
    private var fieldHeight: CGFloat {
        isCompact ? OrbitMobileTokens.iphoneCapsuleHeight : OrbitMobileTokens.ipadFieldHeight
    }
    private var search: BrowserAddressSearch? { presentation.search ?? lastSearch }
    private var suggestions: OrbitMobileAddressSuggestions {
        OrbitMobileAddressSuggestions(
            model: model, search: search, engine: engine, completes: completes,
            supportsSplit: !isCompact, toggleLayout: isCompact ? nil : { model.toggleSidebar() },
            togglePrivateBrowsing: togglePrivateBrowsing)
    }
    // MARK: - Body

    var body: some View {
        let offer = suggestions.offer
        Group { if isCompact { compactBody(offer) } else { barBody(offer).ignoresSafeArea(.keyboard) } }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(isOpen ? .isModal : [])
            .accessibilityHidden(!isOpen && !presentation.isComposing)
            .accessibilityAction(.escape) { model.send(.close) }
            .onKeyPress(.escape) {
                model.send(.close)
                return .handled
            }
            .onKeyPress(.upArrow) { moveSelection(by: -1) }.onKeyPress(.downArrow) { moveSelection(by: 1) }
            .background {
                if !isCompact, presentation.isComposing {
                    OrbitMobileSplitKeyObserver(isHeld: $holdsSplitKeys)
                }
            }
            .onChange(of: presentation.search, initial: true) { old, search in
                guard let search else { return }
                if old == nil { engine.site = nil }
                lastSearch = search
                guard old?.text != search.text || old == search else { return }
                selectedIndex = nil
                suggestions.refresh()
            }
            .onChange(of: engine.site) {
                selectedIndex = nil
                suggestions.refresh(now: true)
            }
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
            .onDisappear { engine.cancel() }
            .sensoryFeedback(.selection, trigger: askCount)
    }

    // MARK: - Actions - iPhone

    private func compactBody(_ offer: Offer) -> some View {
        let ground = Color(uiColor: offer.sections.isEmpty ? .systemGroupedBackground : .systemBackground)
        let showsBottomScrollEdge = !offer.sections.isEmpty || library != .startPage
        return ZStack(alignment: .bottom) {
            NavigationStack {
                Group {
                    if offer.sections.isEmpty { libraryContent } else { suggestionList(offer.sections) }
                }
                .scrollDismissesKeyboard(.interactively).background(ground)
                .safeAreaBar(edge: .bottom, spacing: 0) {
                    Color.clear.frame(height: compactBarHeight).allowsHitTesting(false)
                }
                .scrollEdgeEffectStyle(showsBottomScrollEdge ? .soft : nil, for: .bottom)
                .scrollEdgeEffectHidden(!showsBottomScrollEdge, for: .bottom)
                .toolbar(offer.showsLibrary ? .visible : .hidden, for: .navigationBar)
                .containerBackground(ground, for: .navigation)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { if offer.showsLibrary { ToolbarItem(placement: .principal) { libraryPicker } } }
            }
            // Take back the keyboard's room at once so contents do not shift while fading out.
            .transaction(value: presentation.isComposing) { $0.animation = nil }
            .opacity(isOpen ? 1 : 0).ignoresSafeArea(edges: .top)
            compactBar(offer)
        }
        .background { ground.opacity(isOpen ? 1 : 0).ignoresSafeArea() }
    }

    @ViewBuilder private var libraryContent: some View {
        switch library {
        case .startPage: OrbitMobileEmptyView(model: model) { model.send(.close) }
        case .history: OrbitMobileLibraryList(model: model, source: .history, showsClearInToolbar: false)
        case .archive: OrbitMobileLibraryList(model: model, source: .archive)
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
        let openWidth = max(120, width > 32 ? width - 32 : OrbitMobileTokens.iphoneBarWidth)
        let barWidth = min(OrbitMobileTokens.iphoneBarWidth, openWidth)
        let fieldWidth = max(120, isExpanded ? openWidth - height - 8 : barWidth - 2 * (height + 8))
        return GlassEffectContainer(spacing: 8) {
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
        .padding(.top, 8).padding(.bottom, presentation.isKeyboardShown && isOpen ? 8 : 0).frame(maxWidth: .infinity)
        .background {
            if offer.sections.isEmpty, library == .startPage {
                Color(uiColor: .systemGroupedBackground)
                    .opacity(isOpen ? 1 : 0)
                    .ignoresSafeArea(edges: .bottom)
            }
        }
    }

    // MARK: - Actions - iPad

    private func visibleBottom(in proxy: GeometryProxy) -> CGFloat {
        let globalFrame = proxy.frame(in: .global)
        guard keyboardOverlap > 0 else { return proxy.size.height }
        let windowMaxY =
            model.zoom.pageView?.window?.bounds.maxY
            ?? model.barField?.window?.bounds.maxY
            ?? globalFrame.maxY
        return max(0, windowMaxY - keyboardOverlap - globalFrame.minY)
    }

    /// Overview can start editing before the toolbar has returned to the window.
    private func addressFrame(in proxy: GeometryProxy) -> CGRect {
        let origin = proxy.frame(in: .global).origin
        if let field = model.barField, field.window != nil, !field.bounds.isEmpty {
            return field.convert(field.bounds, to: nil).offsetBy(dx: -origin.x, dy: -origin.y)
        }
        let width = min(OrbitMobileTokens.ipadFieldWidth, max(1, proxy.size.width - 16))
        return CGRect(
            x: (proxy.size.width - width) / 2, y: proxy.safeAreaInsets.top + 8,
            width: width, height: OrbitMobileTokens.ipadFieldHeight)
    }

    private func barBody(_ offer: Offer) -> some View {
        GeometryReader { proxy in
            let sections = offer.sections
            let bar = addressFrame(in: proxy)
            let room = min(
                proxy.size.width - 2 * OrbitMobileTokens.ipadBarButtonsWidth,
                2 * min(bar.midX, proxy.size.width - bar.midX) - 16)
            let openWidth = max(min(bar.width, room), min(Self.fieldMaximumWidth, room), 240)
            // In a split window only the suggestions can grow beyond the toolbar's address slot.
            let editorWidth = model.showsSidebar && bar.width > 0 ? bar.width : openWidth
            let maxSuggestionHeight = max(Self.cardMinimumSuggestionsHeight, visibleBottom(in: proxy) - bar.maxY - 20)
            ZStack(alignment: .top) {
                // Keep the bar reachable so a tab or button there takes one tap.
                Color.clear.contentShape(.rect).padding(.top, bar.maxY + model.tabStripHeight)
                    .ignoresSafeArea(edges: [.horizontal, .bottom])
                    .onTapGesture { model.send(.close) }.accessibilityHidden(true)
                VStack(spacing: 8) {
                    handoverField(
                        offer, openWidth: editorWidth, frameWidth: isExpanded ? editorWidth : bar.width,
                        minHeight: bar.height, titlePadding: bar.height)
                    Group {
                        if !sections.isEmpty {
                            suggestionList(sections).padding(.top, 8)
                                .frame(height: min(sections.reduce(20) { $0 + $1.height }, maxSuggestionHeight))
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
                .offset(x: bar.midX - proxy.size.width / 2, y: bar.minY)
            }
        }
    }

    // MARK: - Actions - Field

    /// Laid out at its full width throughout so text stays put while the glass opens around it.
    private func handoverField(
        _ offer: Offer, openWidth: CGFloat, frameWidth: CGFloat, minHeight: CGFloat,
        titlePadding: CGFloat, titleFont: Font? = nil
    ) -> some View {
        field(offer).frame(width: openWidth, height: minHeight)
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
        HStack(spacing: 8) {
            if let provider = engine.site?.provider {
                Button(action: { suggestions.leaveSite() }) {
                    Label(provider.title, systemImage: provider.kind.symbol).font(.subheadline.weight(.medium))
                        .lineLimit(1).fixedSize().padding(.horizontal, 10).padding(.vertical, 5)
                        .background(OrbitMobileTokens.fieldFill(for: colorScheme), in: .capsule)
                }
                .buttonStyle(.plain).hoverEffect(.highlight)
                .accessibilityLabel(String(localized: "Stop searching \(provider.title)"))
            } else if !isCompact, !model.showsSidebar || (model.barField?.bounds.width ?? 0) >= 260 {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).frame(width: 24)
            }
            OrbitMobileSearchField(
                model: model, text: search?.text ?? "", site: engine.site, completes: $completes,
                completion: selectedIndex ?? 0 == 0 ? offer.completion : nil,
                isCompact: isCompact,
                holdsSplitKeys: holdsSplitKeys,
                submit: submitSelection, tab: handleTab(isAtEnd:), deleteWhenEmpty: suggestions.leaveSite
            )
            if canAsk {
                Button(AgentTerminology.shared.switchToAgents, systemImage: "sparkles", action: ask)
                    .labelStyle(.iconOnly).frame(width: 44, height: fieldHeight).contentShape(.rect).buttonStyle(.plain)
            }
        }
        .frame(height: fieldHeight)
        .padding(.leading, isCompact ? 14 : 8)
        .padding(.trailing, 6)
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
                row.icon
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

    // MARK: - Actions - Completion

    /// Whether a hardware-keyboard press should accept the inline completion
    /// rather than letting `UITextField` handle cursor or selection movement.
    static func shouldAcceptCompletion(
        for key: KeyEquivalent, modifiers: EventModifiers, selection: TextSelection?, text: String,
        hasCompletion: Bool, layoutDirection: LayoutDirection
    ) -> Bool {
        hasCompletion && key == .rightArrow && modifiers.isEmpty && layoutDirection == .leftToRight
            && isAtEnd(selection, of: text)
    }

    static func isAtEnd(_ selection: TextSelection?, of text: String) -> Bool {
        guard let selection, case .selection(let range) = selection.indices else { return false }
        return range.lowerBound == text.endIndex
    }

    // MARK: - Actions - Choosing

    private func selectedRow(in sections: [OrbitMobileAddressSuggestions.Section]) -> OrbitMobileAddressSuggestions.Row?
    {
        sections.lazy.flatMap(\.rows).dropFirst(selectedIndex ?? 0).first
    }

    /// Tab searches the site the text names, and in one asks Ohm instead.
    private func handleTab(isAtEnd: Bool) -> Bool {
        if isAtEnd, suggestions.enterSite() { return true }
        guard engine.site != nil, canAsk else { return false }
        ask()
        return true
    }

    private func ask() {
        askCount += 1
        suggestions.leaveSite()
        model.askOhm()
    }

    private func submitSelection(_ opening: PaletteOpening = .here) {
        if engine.site != nil { suggestions.refresh(now: true) }
        if let row = selectedRow(in: suggestions.offer.sections) {
            row.action(opening)
        } else {
            suggestions.openTyped(opening: opening)
        }
    }

    private func moveSelection(by step: Int) -> KeyPress.Result {
        let count = suggestions.offer.sections.reduce(0) { $0 + $1.rows.count }
        guard count > 0 else { return .ignored }
        selectedIndex = ((selectedIndex ?? 0) + step + count) % count
        return .handled
    }
}

/// The address or search being typed, selected whole when it opens on an address.
private struct OrbitMobileSearchField: View {
    let model: MobileBrowserRootModel
    let text: String
    let site: OrbitSiteSearch?
    @Binding var completes: Bool
    let completion: AddressCompletion?
    let isCompact: Bool
    let holdsSplitKeys: Bool
    let submit: (PaletteOpening) -> Void
    let tab: (_ isAtEnd: Bool) -> Bool
    let deleteWhenEmpty: () -> Bool
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var selection: TextSelection?
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 4) {
            TextField(
                site?.placeholder ?? String(localized: "Search or enter website name"),
                text: Binding(
                    get: { text },
                    set: { next in
                        let current = model.presentation.search?.text ?? text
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
            .onKeyPress(.tab, phases: .down) { press in
                press.modifiers.isEmpty && tab(OrbitMobileAddressView.isAtEnd(selection, of: self.text))
                    ? .handled : .ignored
            }
            .onKeyPress(.delete, phases: .down) { _ in
                self.text.isEmpty && deleteWhenEmpty() ? .handled : .ignored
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
                    .frame(width: 40, height: 40)
                    .contentShape(.circle).buttonStyle(.plain)
            }
        }
        .accessibilityElement(children: .contain)
        .onChange(of: site) { selection = TextSelection(insertionPoint: self.text.endIndex) }
        .onChange(of: model.presentation.search?.isFocused == true, initial: true) { _, focused in
            // Ask's message field takes the keyboard over, which would leave and come back otherwise.
            if focused || !model.presentation.promptWantsFocus { isFocused = focused }
        }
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

/// The Split View badge follows Shift while this window edits the address.
private struct OrbitMobileSplitKeyObserver: View {
    @Binding var isHeld: Bool
    @Environment(\.scenePhase) private var phase
    @State private var input: GCKeyboardInput?

    var body: some View {
        Color.clear
            .onChange(of: phase, initial: true) { followKeyboard() }
            .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidConnect)) { _ in followKeyboard() }
            .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidDisconnect)) { _ in detach() }
            .onDisappear(perform: detach)
    }

    private func detach() {
        input?.keyChangedHandler = nil
        input = nil
        isHeld = false
    }

    private func followKeyboard() {
        detach()
        guard phase == .active, let keyboard = GCKeyboard.coalesced?.keyboardInput else { return }
        input = keyboard
        isHeld = Self.shiftOnly(keyboard)
        keyboard.keyChangedHandler = { keyboard, _, _, _ in
            let held = Self.shiftOnly(keyboard)
            Task { @MainActor in if input === keyboard { isHeld = held } }
        }
    }

    nonisolated private static func shiftOnly(_ keyboard: GCKeyboardInput) -> Bool {
        func pressed(_ key: GCKeyCode) -> Bool { keyboard.button(forKeyCode: key)?.isPressed == true }
        return (pressed(.leftShift) || pressed(.rightShift))
            && ![.leftGUI, .rightGUI, .leftAlt, .rightAlt, .leftControl, .rightControl].contains(where: pressed)
    }
}
