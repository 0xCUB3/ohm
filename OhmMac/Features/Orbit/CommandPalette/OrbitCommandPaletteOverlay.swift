import AppKit
import SwiftUI

/// Destination when dispatching a prompt from Command Bar `Ask` mode.
enum OrbitAskDispatchDestination: Equatable, Sendable {
    /// Default `Return`: opens the full-screen Ask Tab.
    case fullTab
    /// `Option+Return`: opens side-by-side in Ask Side.
    case sidebar
    /// `Cmd+Return`: launches in the background into the `Working` shelf.
    case background

    static func resolve(modifiers: NSEvent.ModifierFlags) -> OrbitAskDispatchDestination {
        if modifiers.contains(.command) { return .background }
        if modifiers.contains(.option) { return .sidebar }
        return .fullTab
    }

    /// Contextual Command Bar resolution: when a web page is attached, plain `Return` keeps
    /// the page in view by opening Ask Side and `Option+Return` opens a full Tab. When no web
    /// page is attached, both `Return` and `Option+Return` open a full Tab so neither no-ops.
    static func resolve(
        modifiers: NSEvent.ModifierFlags,
        hasAttachedPage: Bool
    ) -> OrbitAskDispatchDestination {
        if modifiers.contains(.command) { return .background }
        if hasAttachedPage {
            return modifiers.contains(.option) ? .fullTab : .sidebar
        }
        return .fullTab
    }
}

/// Minimal, native two-mode center Command Bar (`Search` | `Ask`).
/// - `Tab` (or clicking the right-side segmented pill) switches cleanly between `Search` and `Ask`
///   without mutating the user's typed query.
/// - `Ask` mode dispatches to Ask Side (`Return` when a web page is attached), full Tab
///   (`⌥Return`, or `Return` with no web page attached), or background `Working` shelf (`⌘Return`).
/// - `Search` mode shows up to 6 crisp rows (inline URL completion, open tabs, history, web search)
///   and a scrollable list of all matching `>` browser commands.
struct OrbitCommandPaletteOverlay: View {
    let model: BrowserRootModel
    let controller: OrbitCommandPaletteController
    let onOpenInTab: (UUID) -> Void
    let onOpenInDrawer: (UUID) -> Void
    var onRunInBackground: ((UUID) -> Void)? = nil
    let onToggleSidebar: () -> Void
    let onOpenSettings: (BrowserSettingsDestination?) -> Void

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var modePillNamespace

    @State private var searchEngine = OrbitPaletteSearchEngine()
    @State private var selectedIndex: Int = 0
    @State private var hoveredIndex: Int? = nil
    @State private var allowsInlineCompletion: Bool = true
    @State private var lastObservedQuery: String = ""
    @State private var heldModifiers: NSEvent.ModifierFlags = []

    private static let cardWidth: CGFloat = 504
    private static let cornerRadius = OrbitTokens.peekCornerRadius
    private static let inputHeight: CGFloat = 46
    private static let rowHeight: CGFloat = 34
    private static let footerHeight: CGFloat = 30
    private static let maxRows: Int = 6
    private static let maxListHeight: CGFloat = 300

    private var canUseAsk: Bool {
        !model.browser.isPrivateBrowsing && !model.selectedSpaceIsLocked && ohm != nil
    }

    private var activeMode: OrbitCommandBarMode {
        (controller.mode == .ask && canUseAsk) ? .ask : .search
    }

    private var trimmedQuery: String {
        controller.query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isCommandQuery: Bool {
        activeMode == .search && trimmedQuery.hasPrefix(">")
    }

    private var activeWebPage: BrowserPage? {
        guard !model.selectedSpaceIsLocked, let assignment = model.browser.shownTabAssignment else { return nil }
        return model.pages.activePage(matching: assignment)
    }

    private var currentPageContext: BrowserAskPageContext? {
        canUseAsk ? BrowserAskPageContext(page: activeWebPage) : nil
    }

    private var hasAttachedWebPage: Bool {
        guard canUseAsk, !model.isShowingAskSurface,
            model.browser.shownTab?.surface.showsPage == true
        else { return false }
        return currentPageContext != nil
    }

    private var activeAskDestinationHint: String? {
        guard activeMode == .ask else { return nil }
        if heldModifiers.contains(.command) {
            return String(localized: "⌘↵ Background")
        }
        if heldModifiers.contains(.option) {
            return String(localized: "⌥↵ Tab")
        }
        return nil
    }

    private var shouldOpenSearchInNewTab: Bool {
        Self.shouldOpenInNewTab(
            opensInNewTab: controller.opensInNewTab,
            shownTabShowsPage: model.browser.shownTab?.surface.showsPage == true
        )
    }

    static func shouldOpenInNewTab(opensInNewTab: Bool, shownTabShowsPage: Bool) -> Bool {
        opensInNewTab && shownTabShowsPage
    }

    private var hasOnlineLinkedMac: Bool {
        ohm?.intelligence?.ask.hosts.contains { !$0.isLocal && $0.isReachable } == true
    }

    private var activeInlineCompletion: AddressCompletion? {
        guard !model.selectedSpaceIsLocked, activeMode == .search, allowsInlineCompletion,
            selectedIndex == 0, !isCommandQuery
        else { return nil }
        let query = controller.query
        guard !query.isEmpty else { return nil }
        if let coreCompletion = searchEngine.inlineCompletion,
            coreCompletion.typed.lowercased() == query.lowercased(),
            !coreCompletion.suffix.isEmpty
        {
            return coreCompletion
        }
        guard let space = model.browser.shownSpace, !model.spaceAccess.isLocked(space) else { return nil }
        let historyEntries = space.history.entries
        let tabURLs = space.tabs.models.compactMap(\.url)
        return OrbitPaletteCompletionHelper.inlineCompletion(
            for: query,
            historyURLs: historyEntries.map(\.url),
            tabURLs: tabURLs
        )
    }

    private var visibleItems: [OrbitPaletteItem] {
        guard activeMode == .search else { return [] }
        return buildSearchItems()
    }

    private var inputPlaceholder: String {
        activeMode == .ask ? String(localized: "Ask anything…") : String(localized: "Search or enter address")
    }

    private var leadingIconName: String {
        if activeMode == .ask { return "sparkle" }
        if isCommandQuery { return "chevron.right" }
        return "magnifyingglass"
    }

    private var showsAskAccessoryBar: Bool {
        activeMode == .ask && (currentPageContext != nil || hasOnlineLinkedMac || activeAskDestinationHint != nil)
    }

    // MARK: - Body

    var body: some View {
        ZStack {
            if controller.isPresented && !model.selectedSpaceIsLocked {
                GeometryReader { proxy in
                    let items = visibleItems
                    let rawListHeight =
                        CGFloat(items.count) * Self.rowHeight + CGFloat(max(0, items.count - 1)) * 2 + 12
                    let bodyHeight: CGFloat = {
                        if showsAskAccessoryBar { return Self.footerHeight }
                        guard !items.isEmpty else { return 0 }
                        return min(rawListHeight, Self.maxListHeight)
                    }()
                    let totalHeight = Self.inputHeight + (bodyHeight > 0 ? 0.5 + bodyHeight : 0)
                    let baseTopInset = max(60, proxy.size.height * 0.24)
                    let topInset = max(28, min(baseTopInset, proxy.size.height - totalHeight - 28))

                    ZStack(alignment: .top) {
                        Color.clear
                            .ignoresSafeArea()
                            .contentShape(Rectangle())
                            .onTapGesture { controller.dismiss() }
                            .accessibilityHidden(true)

                        paletteCard(items: items)
                            .padding(.top, topInset)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .orbitEscapeMonitor(isActive: controller.isPresented) {
                        controller.dismiss()
                    }
                }
                .transition(
                    reduceMotion
                        ? .opacity
                        : .orbitFluidPop(
                            anchor: .center,
                            appearScale: CGFloat(DesignMotion.entranceScale),
                            dismissScale: CGFloat(DesignMotion.entranceScale),
                            appearBlur: 3,
                            dismissBlur: 3
                        )
                )
                .onAppear {
                    selectedIndex = 0
                    hoveredIndex = nil
                    allowsInlineCompletion = false
                    heldModifiers = []
                    lastObservedQuery = controller.query
                    model.chrome.setPaletteAskMode(activeMode == .ask)
                    scheduleSearchRefresh(for: controller.query)
                }
                .onChange(of: controller.query) { _, newValue in
                    let grew = newValue.count > lastObservedQuery.count
                    allowsInlineCompletion = grew && !newValue.isEmpty
                    lastObservedQuery = newValue
                    selectedIndex = 0
                    hoveredIndex = nil
                    scheduleSearchRefresh(for: newValue)
                }
                .onChange(of: controller.mode) { _, newMode in
                    selectedIndex = 0
                    hoveredIndex = nil
                    allowsInlineCompletion = false
                    lastObservedQuery = controller.query
                    model.chrome.setPaletteAskMode(newMode == .ask && canUseAsk)
                    scheduleSearchRefresh(for: controller.query)
                }
                .onChange(of: controller.focusRevision) { _, _ in
                    selectedIndex = 0
                    hoveredIndex = nil
                    allowsInlineCompletion = false
                    heldModifiers = []
                    lastObservedQuery = controller.query
                    scheduleSearchRefresh(for: controller.query)
                }
                .onDisappear {
                    heldModifiers = []
                    searchEngine.cancel()
                }
                .accessibilityIdentifier("orbit-command-palette")
            }
        }
        .animation(
            reduceMotion
                ? nil
                : (controller.isPresented ? OrbitTokens.floatAppearSpring : OrbitTokens.floatDismissSpring),
            value: controller.isPresented
        )
        .onChange(of: model.browser.shownSpace?.id) { _, _ in
            controller.clearAskDraft()
            if controller.isPresented {
                lastObservedQuery = controller.query
                selectedIndex = 0
                hoveredIndex = nil
                allowsInlineCompletion = false
                scheduleSearchRefresh(for: controller.query)
            }
        }
        .onChange(of: model.selectedSpaceIsLocked, initial: true) { _, isLocked in
            if isLocked {
                clearAndDismissForLock()
            }
        }
        .onChange(of: model.lockedSpaceIDs) { _, lockedIDs in
            searchEngine.clear()
            selectedIndex = 0
            hoveredIndex = nil
            allowsInlineCompletion = false
            if let spaceID = model.browser.shownSpace?.id, lockedIDs.contains(spaceID) {
                clearAndDismissForLock()
            } else if controller.isPresented {
                scheduleSearchRefresh(for: controller.query)
            }
        }
    }

    private func clearAndDismissForLock() {
        searchEngine.clear()
        selectedIndex = 0
        hoveredIndex = nil
        allowsInlineCompletion = false
        heldModifiers = []
        lastObservedQuery = ""
        controller.query = ""
        controller.clearAskDraft()
        if controller.isPresented {
            controller.dismiss(restoreFocus: false)
        }
    }

    // MARK: - Card Surface

    private func paletteCard(items: [OrbitPaletteItem]) -> some View {
        let showsBottom = showsAskAccessoryBar || !items.isEmpty

        return VStack(spacing: 0) {
            inputRow

            if showsBottom {
                Rectangle()
                    .fill(OrbitTokens.hairlineDivider(for: colorScheme))
                    .frame(height: 0.5)
            }

            if showsAskAccessoryBar {
                askAccessoryBar
            } else if !items.isEmpty {
                suggestionsList(items: items)
            }
        }
        .frame(width: Self.cardWidth)
        .orbitFloatCard(cornerRadius: Self.cornerRadius, colorScheme: colorScheme)
    }

    // MARK: - Input Row + Right-Side Mode Pill

    private var inputRow: some View {
        HStack(spacing: 10) {
            Image(systemName: leadingIconName)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(activeMode == .ask ? Color.accentColor : Color.secondary)
                .frame(width: 18)

            OrbitPaletteTextField(
                text: Binding(
                    get: { controller.query },
                    set: { controller.query = $0 }
                ),
                placeholder: inputPlaceholder,
                inlineSuffix: activeInlineCompletion?.suffix ?? "",
                focusRevision: controller.focusRevision,
                selectAllOnFocus: controller.selectAllOnFocus,
                onMoveUp: activeMode == .search ? { moveSelectionUp() } : nil,
                onMoveDown: activeMode == .search ? { moveSelectionDown() } : nil,
                onReturn: { modifiers in
                    handleReturn(modifiers: modifiers)
                },
                onEscape: { controller.dismiss() },
                onTab: { handleTabToggle() },
                onAcceptInlineCompletion: {
                    if let completion = activeInlineCompletion {
                        allowsInlineCompletion = false
                        let acceptedText = completion.typed + completion.suffix
                        lastObservedQuery = acceptedText
                        controller.query = acceptedText
                    }
                },
                onDeleteInlineCompletion: {
                    allowsInlineCompletion = false
                },
                onFieldChange: { field in
                    controller.setPaletteTextField(field)
                },
                onModifiersChange: { mods in
                    withAnimation(reduceMotion ? nil : OrbitTokens.microSpring) {
                        heldModifiers = mods
                    }
                }
            )
            .frame(maxWidth: .infinity)

            if canUseAsk {
                modeTogglePill
            }
        }
        .padding(.horizontal, 14)
        .frame(height: Self.inputHeight)
    }

    private var modeTogglePill: some View {
        HStack(spacing: 2) {
            ForEach(OrbitCommandBarMode.allCases) { candidate in
                let isSelected = activeMode == candidate
                Button {
                    withAnimation(reduceMotion ? nil : OrbitTokens.microSpring) {
                        controller.setMode(candidate, canUseAsk: canUseAsk)
                    }
                } label: {
                    Text(candidate.title)
                        .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background {
                            if isSelected {
                                Capsule(style: .continuous)
                                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.09))
                                    .matchedGeometryEffect(id: "modePill", in: modePillNamespace)
                            }
                        }
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("orbit-palette-mode-\(candidate.rawValue)")
            }
        }
        .padding(2)
        .background {
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.045))
        }
        .fixedSize()
        .animation(reduceMotion ? nil : OrbitTokens.microSpring, value: activeMode)
    }

    // MARK: - Search Results & Footers

    @ViewBuilder
    private func suggestionsList(items: [OrbitPaletteItem]) -> some View {
        let rawHeight = CGFloat(items.count) * Self.rowHeight + CGFloat(max(0, items.count - 1)) * 2 + 12
        let needsScroll = rawHeight > Self.maxListHeight
        let clampedIndex = min(max(0, selectedIndex), max(0, items.count - 1))
        let selectedID = items.indices.contains(clampedIndex) ? items[clampedIndex].id : nil

        let scrollView = ScrollViewReader { scrollProxy in
            ScrollView(.vertical, showsIndicators: needsScroll) {
                VStack(spacing: 2) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        OrbitPaletteSuggestionRow(
                            title: item.title,
                            subtitle: item.subtitle,
                            isSelected: index == clampedIndex,
                            isHovered: hoveredIndex == index,
                            height: Self.rowHeight,
                            usesPrimaryFill: true,
                            onSelect: { executeSearchItem(item, openInNewTab: shouldOpenSearchInNewTab) },
                            onHover: { hovering in
                                hoveredIndex = hovering ? index : (hoveredIndex == index ? nil : hoveredIndex)
                            }
                        ) {
                            OrbitPaletteItemIcon(symbol: item.symbol, faviconData: item.faviconData)
                        }
                        .id(item.id)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
            }
            .frame(height: min(rawHeight, Self.maxListHeight))
            .onChange(of: selectedID) { _, id in
                guard needsScroll, let id else { return }
                scrollProxy.scrollTo(id)
            }
        }

        if needsScroll {
            scrollView.orbitScrollEdgeFade(top: 6, bottom: 8)
        } else {
            scrollView
        }
    }

    private var askAccessoryBar: some View {
        HStack(spacing: 8) {
            if let page = currentPageContext {
                Button {
                    controller.attachesActivePage.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: controller.attachesActivePage ? "globe" : "globe.badge.chevron.backward")
                            .font(.system(size: 10))
                        Text(verbatim: page.displayTitle)
                            .font(.system(size: 11, weight: controller.attachesActivePage ? .medium : .regular))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 240)
                    }
                    .foregroundStyle(controller.attachesActivePage ? Color.accentColor : Color.secondary)
                    .padding(.horizontal, 7)
                    .frame(height: 20)
                    .background {
                        Capsule(style: .continuous)
                            .fill(
                                controller.attachesActivePage
                                    ? Color.accentColor.opacity(colorScheme == .dark ? 0.18 : 0.11)
                                    : Color.primary.opacity(0.05)
                            )
                    }
                }
                .buttonStyle(.plain)
                .help(controller.attachesActivePage ? "Detach current page context" : "Attach current page context")
            }

            Spacer(minLength: 6)

            if let hint = activeAskDestinationHint {
                Text(verbatim: hint)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.secondary)
                    .transition(.opacity)
            }

            if hasOnlineLinkedMac, let ask = ohm?.intelligence?.ask {
                OrbitAskHostMenu(
                    ask: ask,
                    selectedHostID: controller.selectedAskHostID,
                    onSelect: { controller.selectedAskHostID = $0 }
                )
            }
        }
        .padding(.horizontal, 12)
        .frame(height: Self.footerHeight)
    }

    // MARK: - Keyboard & Dispatch

    private func handleTabToggle() -> Bool {
        let animation: Animation? = reduceMotion ? nil : OrbitTokens.microSpring
        return withAnimation(animation) {
            controller.toggleMode(canUseAsk: canUseAsk)
        }
    }

    private func moveSelectionUp() {
        let count = visibleItems.count
        guard count > 0 else { return }
        selectedIndex = (selectedIndex - 1 + count) % count
    }

    private func moveSelectionDown() {
        let count = visibleItems.count
        guard count > 0 else { return }
        selectedIndex = (selectedIndex + 1) % count
    }

    private func handleReturn(modifiers: NSEvent.ModifierFlags) {
        if activeMode == .ask {
            dispatchAsk(
                destination: OrbitAskDispatchDestination.resolve(
                    modifiers: modifiers,
                    hasAttachedPage: hasAttachedWebPage
                )
            )
            return
        }

        let items = visibleItems
        let openInNewTab = shouldOpenSearchInNewTab || modifiers.contains(.command)
        if !items.isEmpty {
            let index = min(max(0, selectedIndex), items.count - 1)
            executeSearchItem(items[index], openInNewTab: openInNewTab)
        } else if !isCommandQuery, !trimmedQuery.isEmpty {
            navigateDirect(trimmedQuery, openInNewTab: openInNewTab)
        }
    }

    private func dispatchAsk(destination: OrbitAskDispatchDestination) {
        let prompt = trimmedQuery
        guard !prompt.isEmpty, canUseAsk, let ask = ohm?.activate().ask else { return }
        let host = controller.selectedAskHostID
        let page = controller.attachesActivePage ? currentPageContext : nil
        let thread = ask.startTask(
            prompt: prompt,
            page: page,
            tabID: page != nil && host == nil ? model.browser.shownTab?.id : nil,
            spaceID: model.browser.shownSpace?.id,
            hostDeviceID: host,
            select: destination == .fullTab
        )
        controller.clearAskDraft()
        controller.dismiss(restoreFocus: destination == .background)
        switch destination {
        case .fullTab:
            onOpenInTab(thread.id)
        case .sidebar:
            onOpenInDrawer(thread.id)
        case .background:
            onRunInBackground?(thread.id)
        }
    }

    private func executeSearchItem(_ item: OrbitPaletteItem, openInNewTab: Bool) {
        switch item.action {
        case .command(let run):
            controller.dismiss(restoreFocus: false)
            run()
        case .navigation(let action):
            if action.execute(in: model, openInNewTab: openInNewTab) {
                controller.dismiss(restoreFocus: false)
            }
        }
    }

    private func navigateDirect(_ input: String, openInNewTab: Bool) {
        if OrbitPaletteNavigationAction.openAddress(input).execute(in: model, openInNewTab: openInNewTab) {
            controller.dismiss(restoreFocus: false)
        }
    }

    // MARK: - Search Ranking & Browser Commands

    private func scheduleSearchRefresh(for text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if activeMode == .ask || trimmed.hasPrefix(">") || model.selectedSpaceIsLocked {
            searchEngine.clear()
            return
        }
        guard let space = model.browser.shownSpace, !model.spaceAccess.isLocked(space) else {
            searchEngine.clear()
            return
        }
        searchEngine.queryLocation(
            text: text,
            model: model,
            spaceID: space.id,
            pageID: activeWebPage?.corePage.id,
            allowsCompletion: allowsInlineCompletion
        )
    }

    static func isNavigationItemAllowed(_ item: OrbitPaletteNavigationItem, in model: BrowserRootModel) -> Bool {
        guard let space = model.browser.shownSpace, !model.spaceAccess.isLocked(space) else { return false }
        let spaces = model.browser.spaceModels
        let lockedSpaces = spaces.filter(model.spaceAccess.isLocked)
        let unlockedSpaces = spaces.filter { !model.spaceAccess.isLocked($0) }
        let lockedIDs = Set(lockedSpaces.map(\.id))

        switch item.action {
        case .switchToTab(let tabID):
            return !lockedSpaces.contains { candidate in
                candidate.tabs.model(tabID) != nil || candidate.folders.model(tabID) != nil
            }
        case .switchToSpace(let targetSpaceID, let commit):
            return !lockedIDs.contains(targetSpaceID) && !lockedIDs.contains(commit.origin.spaceID)
        case .commitDirect(let commit), .commitPick(let commit, _):
            guard !lockedIDs.contains(commit.origin.spaceID) else { return false }
            switch commit.target {
            case .paletteArchiveTarget(let archiveTarget):
                return !lockedSpaces.contains { candidate in
                    candidate.archive.entries.contains { $0.tab.id == archiveTarget.tabID }
                }
            case .paletteTabTarget(let tabTarget):
                return !lockedSpaces.contains { candidate in
                    candidate.tabs.model(tabTarget.tabID) != nil || candidate.folders.model(tabTarget.tabID) != nil
                }
            case .paletteSpaceTarget(let spaceTarget):
                return !lockedIDs.contains(spaceTarget.spaceID)
            case .paletteAddressTarget(let addressTarget):
                guard item.kind == .history else { return true }
                return isHistoryURLAllowed(
                    addressTarget.address, lockedSpaces: lockedSpaces, unlockedSpaces: unlockedSpaces)
            }
        case .openAddress(let address):
            guard item.kind == .history else { return true }
            return isHistoryURLAllowed(address, lockedSpaces: lockedSpaces, unlockedSpaces: unlockedSpaces)
        case .copyText:
            return true
        }
    }

    private static func isHistoryURLAllowed(
        _ url: String,
        lockedSpaces: [SpaceModel],
        unlockedSpaces: [SpaceModel]
    ) -> Bool {
        if unlockedSpaces.contains(where: { $0.history.entries.contains { $0.url == url } }) {
            return true
        }
        return !lockedSpaces.contains(where: { $0.history.entries.contains { $0.url == url } })
    }

    private func isNavigationItemAllowed(_ item: OrbitPaletteNavigationItem) -> Bool {
        Self.isNavigationItemAllowed(item, in: model)
    }

    private func buildSearchItems() -> [OrbitPaletteItem] {
        guard !model.selectedSpaceIsLocked else { return [] }
        let raw = trimmedQuery

        if isCommandQuery {
            let filter = String(raw.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            return matchedBrowserCommands(matching: filter, allowAllWhenEmpty: true)
        }

        var items = searchEngine.mappedNavigationItems(
            favicons: model.browser.core.state.favicons,
            includeFolders: true,
            limit: Self.maxRows
        )
        .filter(isNavigationItemAllowed)
        .map(OrbitPaletteItem.init(navigation:))

        // When inline URL completion is active from recent history, make sure row 0 opens that site.
        if let completion = activeInlineCompletion {
            let completedDisplay = completion.typed + completion.suffix
            let topOpensCompleted: Bool = {
                guard let first = items.first else { return false }
                guard case .navigation(let action) = first.action else { return false }
                switch action {
                case .openAddress(let addr):
                    return addr.lowercased().contains(completedDisplay.lowercased())
                case .commitPick(_, let fallback):
                    return fallback.lowercased().contains(completedDisplay.lowercased())
                case .switchToTab:
                    return first.subtitle?.lowercased().hasPrefix(completedDisplay.lowercased()) == true
                default:
                    return false
                }
            }()
            if !topOpensCompleted {
                items.insert(
                    OrbitPaletteItem(
                        id: "inline-complete-\(completion.accepted)",
                        title: completedDisplay,
                        subtitle: String(localized: "Go to site"),
                        symbol: "globe",
                        faviconData: nil,
                        action: .navigation(.openAddress(completion.accepted))
                    ),
                    at: 0
                )
            }
        }

        // When opening the palette empty, fill remaining rows with recently visited sites from history.
        if raw.isEmpty, items.count < Self.maxRows,
            let space = model.browser.shownSpace, !model.spaceAccess.isLocked(space)
        {
            var seenKeys: Set<String> = Set(
                space.tabs.models.compactMap { $0.url.map(OrbitPaletteCompletionHelper.dedupKey(for:)) }
            )
            for item in items {
                if let sub = item.subtitle {
                    seenKeys.insert(sub.lowercased())
                }
            }
            for entry in space.history.entries {
                guard let parsedURL = URL(string: entry.url), parsedURL.webScheme != nil else { continue }
                let key = OrbitPaletteCompletionHelper.dedupKey(for: entry.url)
                guard seenKeys.insert(key).inserted else { continue }
                let host = parsedURL.host().map(OrbitPaletteNavigationItem.stripWWW)
                let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
                items.append(
                    OrbitPaletteItem(
                        id: "recent-history-\(entry.id.uuidString)",
                        title: title.isEmpty ? (host ?? entry.url) : title,
                        subtitle: host,
                        symbol: "clock",
                        faviconData: nil,
                        action: .navigation(.openAddress(entry.url))
                    )
                )
                if items.count >= Self.maxRows { break }
            }
        }

        if items.isEmpty, !raw.isEmpty {
            let looksURL = OrbitNewTabOmniboxRouter.looksLikeAddress(raw)
            items.append(
                OrbitPaletteItem(
                    id: "direct-\(raw)",
                    title: looksURL ? raw : "Search for “\(raw)”",
                    symbol: looksURL ? "globe" : "magnifyingglass",
                    faviconData: nil,
                    action: .navigation(.openAddress(raw))
                )
            )
        }

        if raw.count >= 2 && !OrbitNewTabOmniboxRouter.looksLikeAddress(raw) && activeInlineCompletion == nil {
            if let topCommand = matchedBrowserCommands(matching: raw, allowAllWhenEmpty: false).first {
                items.insert(topCommand, at: min(items.count, 1))
            }
        }

        return Array(items.prefix(Self.maxRows))
    }

    private func matchedBrowserCommands(matching filter: String, allowAllWhenEmpty: Bool) -> [OrbitPaletteItem] {
        OrbitPaletteBrowserCommands.matched(
            query: filter,
            allowAllWhenEmpty: allowAllWhenEmpty,
            model: model,
            activeWebPage: activeWebPage,
            onToggleSidebar: onToggleSidebar,
            onOpenSettings: onOpenSettings
        )
        .map(OrbitPaletteItem.init(command:))
    }
}

// MARK: - Palette Item Model

private struct OrbitPaletteItem: Identifiable {
    enum Action {
        case command(@MainActor () -> Void)
        case navigation(OrbitPaletteNavigationAction)
    }

    let id: String
    let title: String
    var subtitle: String? = nil
    let symbol: String
    let faviconData: Data?
    let action: Action

    init(id: String, title: String, subtitle: String? = nil, symbol: String, faviconData: Data?, action: Action) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.faviconData = faviconData
        self.action = action
    }

    init(navigation item: OrbitPaletteNavigationItem) {
        self.id = item.id
        self.title = item.title
        self.subtitle = item.subtitle
        self.symbol = item.symbol
        self.faviconData = item.faviconData
        self.action = .navigation(item.action)
    }

    init(command: OrbitPaletteBrowserCommand) {
        self.id = command.id
        self.title = command.title
        self.subtitle = nil
        self.symbol = command.symbol
        self.faviconData = nil
        self.action = .command(command.action)
    }
}
