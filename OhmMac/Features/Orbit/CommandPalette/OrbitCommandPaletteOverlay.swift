import AppKit
import Observation
import SwiftUI

/// Destination when dispatching a prompt from Command Bar `Ask` mode.
enum OrbitAskDispatchDestination: Equatable, Sendable {
    /// Default `Return`: opens the full-screen Ask workspace tab.
    case fullTab
    /// `Option+Return`: opens side-by-side in the right-hand Ask sidebar.
    case sidebar
    /// `Cmd+Return`: launches in the background into the `Working` shelf.
    case background

    static func resolve(modifiers: NSEvent.ModifierFlags) -> OrbitAskDispatchDestination {
        if modifiers.contains(.command) { return .background }
        if modifiers.contains(.option) { return .sidebar }
        return .fullTab
    }
}

/// Minimal, native two-mode center Command Bar (`Search` | `Ask`).
/// - `Tab` (or clicking the right-side segmented pill) switches cleanly between `Search` and `Ask`
///   without mutating the user's typed query.
/// - `Ask` mode dispatches straight to the full-screen Ask tab (`Return`), right-hand Ask sidebar
///   (`⌥Return`), or background `Working` shelf (`⌘Return`).
/// - `Search` mode shows up to 6 crisp rows (inline URL completion, open tabs, history, web search, and `>` commands).
struct OrbitCommandPaletteOverlay: View {
    let model: BrowserRootModel
    let controller: OrbitCommandPaletteController
    let onOpenInTab: (UUID) -> Void
    let onOpenInSplit: (UUID) -> Void
    let onToggleSidebar: () -> Void
    let onOpenSettings: (BrowserSettingsDestination?) -> Void

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var searchEngine = OrbitPaletteSearchEngine()
    @State private var selectedIndex: Int = 0
    @State private var hoveredIndex: Int? = nil
    @State private var allowsInlineCompletion: Bool = true
    @State private var lastObservedQuery: String = ""

    private static let cardWidth: CGFloat = 504
    private static let cornerRadius = OrbitTokens.peekCornerRadius
    private static let inputHeight: CGFloat = 46
    private static let rowHeight: CGFloat = 34
    private static let footerHeight: CGFloat = 30
    private static let maxRows: Int = 6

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

    private var hasOnlineLinkedMac: Bool {
        ohm?.intelligence?.ask.hosts.contains { !$0.isLocal && $0.isReachable } == true
    }

    private var activeInlineCompletion: AddressCompletion? {
        guard activeMode == .search, allowsInlineCompletion, selectedIndex == 0, !isCommandQuery else { return nil }
        let query = controller.query
        guard !query.isEmpty else { return nil }
        if let coreCompletion = searchEngine.inlineCompletion,
            coreCompletion.typed.lowercased() == query.lowercased(),
            !coreCompletion.suffix.isEmpty
        {
            return coreCompletion
        }
        let historyEntries = model.browser.shownSpace?.history.entries ?? []
        let tabURLs = (model.browser.shownSpace?.tabs.models ?? []).compactMap(\.url)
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
        activeMode == .ask && (currentPageContext != nil || hasOnlineLinkedMac)
    }

    // MARK: - Body

    var body: some View {
        ZStack {
            if controller.isPresented {
                GeometryReader { proxy in
                    let items = visibleItems
                    let bodyHeight: CGFloat = {
                        if showsAskAccessoryBar { return Self.footerHeight }
                        guard !items.isEmpty else { return 0 }
                        return CGFloat(items.count) * Self.rowHeight + CGFloat(max(0, items.count - 1)) * 2 + 12
                    }()
                    let totalHeight = Self.inputHeight + (bodyHeight > 0 ? 0.5 + bodyHeight : 0)
                    let baseTopInset = max(60, proxy.size.height * 0.24)
                    let topInset = max(28, min(baseTopInset, proxy.size.height - totalHeight - 28))

                    ZStack(alignment: .top) {
                        Color.clear
                            .ignoresSafeArea()
                            .contentShape(Rectangle())
                            .onTapGesture { controller.dismiss() }

                        paletteCard(items: items)
                            .padding(.top, topInset)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onExitCommand { controller.dismiss() }
                    .background { OrbitPaletteEscapeFallback(onEscape: { controller.dismiss() }) }
                }
                .transition(
                    reduceMotion
                        ? .opacity
                        : .orbitFluidPop(
                            anchor: .center,
                            appearScale: 0.95,
                            dismissScale: 0.96,
                            appearBlur: 3,
                            dismissBlur: 3
                        )
                )
                .onAppear {
                    selectedIndex = 0
                    hoveredIndex = nil
                    allowsInlineCompletion = false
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
                    model.chrome.setPaletteAskMode(newMode == .ask && canUseAsk)
                    scheduleSearchRefresh(for: controller.query)
                }
                .onChange(of: controller.focusRevision) { _, _ in
                    selectedIndex = 0
                    hoveredIndex = nil
                    allowsInlineCompletion = false
                    lastObservedQuery = controller.query
                    scheduleSearchRefresh(for: controller.query)
                }
                .onDisappear {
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
    }

    // MARK: - Search Results & Footers

    private func suggestionsList(items: [OrbitPaletteItem]) -> some View {
        VStack(spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                let isSelected = index == min(selectedIndex, max(0, items.count - 1))
                let isHovered = hoveredIndex == index
                Button {
                    executeSearchItem(item, openInNewTab: controller.opensInNewTab)
                } label: {
                    HStack(spacing: 9) {
                        rowIcon(for: item)
                            .frame(width: 16, height: 16)
                        Text(verbatim: item.title)
                            .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                            .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.86))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 8)
                        if let subtitle = item.subtitle, !subtitle.isEmpty {
                            Text(verbatim: subtitle)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: 160, alignment: .trailing)
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: Self.rowHeight)
                    .background {
                        if isSelected || isHovered {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(
                                    Color.primary.opacity(
                                        isSelected
                                            ? (colorScheme == .dark ? 0.11 : 0.075)
                                            : (colorScheme == .dark ? 0.05 : 0.035)
                                    )
                                )
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredIndex = hovering ? index : (hoveredIndex == index ? nil : hoveredIndex)
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func rowIcon(for item: OrbitPaletteItem) -> some View {
        if let data = item.faviconData, let nsImage = OrbitPaletteNavigationItem.faviconImage(for: data) {
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
        } else {
            Image(systemName: item.symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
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
            dispatchAsk(destination: OrbitAskDispatchDestination.resolve(modifiers: modifiers))
            return
        }

        let items = visibleItems
        let openInNewTab = controller.opensInNewTab || modifiers.contains(.command)
        if !items.isEmpty {
            let index = min(max(0, selectedIndex), items.count - 1)
            executeSearchItem(items[index], openInNewTab: openInNewTab)
        } else if !trimmedQuery.isEmpty {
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
        controller.dismiss()
        switch destination {
        case .fullTab:
            onOpenInTab(thread.id)
        case .sidebar:
            onOpenInSplit(thread.id)
        case .background:
            break
        }
    }

    private func executeSearchItem(_ item: OrbitPaletteItem, openInNewTab: Bool) {
        switch item.action {
        case .command(let run):
            controller.dismiss()
            run()
        case .navigation(let action):
            if action.execute(in: model, openInNewTab: openInNewTab) {
                controller.dismiss()
            }
        }
    }

    private func navigateDirect(_ input: String, openInNewTab: Bool) {
        if OrbitPaletteNavigationAction.openAddress(input).execute(in: model, openInNewTab: openInNewTab) {
            controller.dismiss()
        }
    }

    // MARK: - Search Ranking & Browser Commands

    private func scheduleSearchRefresh(for text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if activeMode == .ask || trimmed.hasPrefix(">") {
            searchEngine.clear()
            return
        }
        guard let space = model.browser.shownSpace else {
            searchEngine.clear()
            return
        }
        let origin = PaletteOrigin(
            windowID: model.browser.windowID,
            spaceID: space.id,
            tabID: model.browser.shownTab?.id,
            pageID: activeWebPage?.corePage.id,
            surface: .location
        )
        searchEngine.query(
            text: text,
            origin: origin,
            core: model.browser.core,
            allowsCompletion: allowsInlineCompletion
        )
    }

    private func buildSearchItems() -> [OrbitPaletteItem] {
        let raw = trimmedQuery

        if isCommandQuery {
            let filter = String(raw.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            return Array(matchedBrowserCommands(matching: filter, allowAllWhenEmpty: true).prefix(Self.maxRows))
        }

        var items: [OrbitPaletteItem] = []
        let favicons = model.browser.core.state.favicons

        for ranked in searchEngine.rankedRows {
            guard let mapped = OrbitPaletteNavigationItem.map(ranked, favicons: favicons, includeFolders: true)
            else { continue }
            if !items.contains(where: { $0.id == mapped.id }) {
                items.append(OrbitPaletteItem(navigation: mapped))
            }
            if items.count >= Self.maxRows { break }
        }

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
        if raw.isEmpty, items.count < Self.maxRows, let space = model.browser.shownSpace {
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
            let looksURL = Self.looksLikeURL(raw)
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

        if raw.count >= 2 && !Self.looksLikeURL(raw) && activeInlineCompletion == nil {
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

    private static func looksLikeURL(_ text: String) -> Bool {
        guard !text.contains(" ") else { return false }
        let lower = text.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("localhost") {
            return true
        }
        return text.contains(".") && !text.hasPrefix(".") && !text.hasSuffix(".")
    }
}

// MARK: - Shared Browser Commands

/// A browser action shared by the Command Bar and the Universal New Tab omnibox.
struct OrbitPaletteBrowserCommand: Identifiable {
    // MARK: - Variables

    let id: String
    let title: String
    let symbol: String
    let keywords: [String]
    let action: @MainActor () -> Void
}

/// Single source of truth for `>` browser commands across Command Bar surfaces.
enum OrbitPaletteBrowserCommands {
    // MARK: - Actions

    @MainActor
    static func matched(
        query: String,
        allowAllWhenEmpty: Bool,
        model: BrowserRootModel,
        activeWebPage: BrowserPage?,
        onToggleSidebar: (() -> Void)? = nil,
        onOpenSettings: ((BrowserSettingsDestination?) -> Void)? = nil
    ) -> [OrbitPaletteBrowserCommand] {
        let commands = allCommands(
            model: model,
            activeWebPage: activeWebPage,
            onToggleSidebar: onToggleSidebar,
            onOpenSettings: onOpenSettings
        )
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if needle.isEmpty {
            return allowAllWhenEmpty ? commands : []
        }
        return
            commands
            .compactMap { command -> (score: Int, command: OrbitPaletteBrowserCommand)? in
                let titleLower = command.title.lowercased()
                if titleLower.hasPrefix(needle) { return (0, command) }
                if titleLower.contains(needle) { return (1, command) }
                if command.keywords.contains(where: { $0.contains(needle) || needle.contains($0) }) {
                    return (2, command)
                }
                return nil
            }
            .sorted { $0.score < $1.score }
            .map(\.command)
    }

    @MainActor
    private static func allCommands(
        model: BrowserRootModel,
        activeWebPage: BrowserPage?,
        onToggleSidebar: (() -> Void)?,
        onOpenSettings: ((BrowserSettingsDestination?) -> Void)?
    ) -> [OrbitPaletteBrowserCommand] {
        var list: [OrbitPaletteBrowserCommand] = []
        let space = model.browser.shownSpace
        let actions = model.commandActions(windows: nil, layoutDirection: .leftToRight)

        if let page = activeWebPage, page.live.documentURL != nil {
            list.append(
                OrbitPaletteBrowserCommand(
                    id: "cmd-copy-clean-link",
                    title: "Copy Clean Link",
                    symbol: "link",
                    keywords: ["copy link", "clean link", "copy url", "share link", "super copy"],
                    action: { [model] in copyCleanLink(of: page, chrome: model.chrome) }
                ))
            list.append(
                OrbitPaletteBrowserCommand(
                    id: "cmd-reader-focus",
                    title: "Toggle Reader Focus",
                    symbol: "text.alignleft",
                    keywords: ["reader", "reader focus", "focus", "reading"],
                    action: { [model] in
                        NotificationCenter.default.post(
                            name: .orbitToggleReaderFocus,
                            object: model.windowID
                        )
                    }
                ))
        }

        if let assignment = model.browser.shownTabAssignment,
            let session = model.pages.mediaSession(matching: assignment)
        {
            let isMuted = session.isMuted
            list.append(
                OrbitPaletteBrowserCommand(
                    id: "cmd-mute-tab",
                    title: isMuted ? "Unmute Tab" : "Mute Tab",
                    symbol: isMuted ? "speaker.wave.2" : "speaker.slash",
                    keywords: ["mute tab", "unmute", "silence"],
                    action: { [model] in model.pages.setMuted(!isMuted, matching: assignment) }
                ))
        }

        if let tab = model.browser.shownTab, !tab.isStartPage {
            let isPinned = tab.placement == .pinned
            list.append(
                OrbitPaletteBrowserCommand(
                    id: "cmd-pin-tab",
                    title: isPinned ? "Unpin Tab" : "Pin Tab",
                    symbol: isPinned ? "pin.slash" : "pin",
                    keywords: ["pin tab", "unpin", "favorite"],
                    action: { actions.toggleSelectedTabPinned() }
                ))
        }

        if space != nil {
            list.append(
                OrbitPaletteBrowserCommand(
                    id: "cmd-reopen-closed-tab",
                    title: "Reopen Closed Tab",
                    symbol: "arrow.uturn.backward",
                    keywords: ["reopen", "reopen tab", "undo close", "closed tab"],
                    action: { actions.reopenClosedTab() }
                ))
        }

        if let space, let pageURL = activeWebPage?.live.documentURL,
            let adBlockAction = OrbitAdBlockAction(core: model.browser.core, spaceID: space.id, url: pageURL)
        {
            list.append(
                OrbitPaletteBrowserCommand(
                    id: "cmd-adblock-site",
                    title: adBlockAction.title,
                    symbol: adBlockAction.systemImage,
                    keywords: ["adblock", "ad blocker", "pause", "resume", "shield", "ads"],
                    action: { [model] in
                        adBlockAction.perform(core: model.browser.core, pages: model.pages)
                    }
                ))
        }

        list.append(
            OrbitPaletteBrowserCommand(
                id: "cmd-toggle-sidebar",
                title: "Toggle Sidebar / Topbar",
                symbol: "sidebar.left",
                keywords: ["sidebar", "topbar", "layout", "toggle sidebar"],
                action: {
                    if let onToggleSidebar {
                        onToggleSidebar()
                    } else {
                        actions.toggleSidebar()
                    }
                }
            ))

        list.append(
            OrbitPaletteBrowserCommand(
                id: "cmd-new-split",
                title: "New Split Pane",
                symbol: "rectangle.split.2x1",
                keywords: ["split", "split pane", "new split", "side by side"],
                action: { [model] in performNewSplitPane(model: model) }
            ))

        if let page = activeWebPage, let otherEngine = page.corePage.otherEngines.first {
            let engineName = String(localized: otherEngine.title)
            list.append(
                OrbitPaletteBrowserCommand(
                    id: "cmd-switch-engine-page",
                    title: "Switch Engine to \(engineName)",
                    symbol: "arrow.triangle.2.circlepath",
                    keywords: ["engine", "switch engine", "webkit", "chromium"],
                    action: { page.corePage.move(to: otherEngine) }
                ))
        }

        if let onOpenSettings {
            list.append(
                OrbitPaletteBrowserCommand(
                    id: "cmd-settings",
                    title: "Settings",
                    symbol: "gearshape",
                    keywords: ["settings", "preferences", "options", "extensions", "devices"],
                    action: { onOpenSettings(nil) }
                ))
        }

        return list
    }

    @MainActor
    private static func copyCleanLink(of page: BrowserPage, chrome: BrowserChromeState) {
        let original = page.live.documentURL
        let cleaned = page.linkToCopy?.url
        guard page.copyPageLink() else {
            chrome.showNotice(.failure("Couldn’t copy this page’s link."))
            return
        }
        let removed = removedParameterCount(from: original, to: cleaned)
        let message =
            switch removed {
            case 0: "Copied clean link"
            case 1: "Copied clean link · 1 tracker removed"
            default: "Copied clean link · \(removed) trackers removed"
            }
        chrome.showNotice(BrowserNotice(message: message, systemImage: "link"))
    }

    private static func removedParameterCount(from original: URL?, to cleaned: URL?) -> Int {
        guard let original, let cleaned, original.host() == cleaned.host() else { return 0 }
        let before = URLComponents(url: original, resolvingAgainstBaseURL: false)?.queryItems?.count ?? 0
        let after = URLComponents(url: cleaned, resolvingAgainstBaseURL: false)?.queryItems?.count ?? 0
        return max(0, before - after)
    }

    @MainActor
    private static func performNewSplitPane(model: BrowserRootModel) {
        if let space = model.browser.shownSpace,
            let selectedID = model.browser.selectedTabID(in: space.id)
        {
            let candidates = [
                model.browser.nextSplitJoinCandidate,
                model.browser.swipeNeighbors.previousTabID,
                model.browser.swipeNeighbors.nextTabID,
            ].compactMap { $0 }.filter { $0 != selectedID }

            for candidate in candidates {
                if model.browser.addTabToSplit(
                    BrowserTabDragItem(tabID: candidate, spaceID: space.id, profileID: space.profileID),
                    joining: selectedID,
                    at: nil
                ) {
                    model.pages.select()
                    return
                }
            }
            if let newTabID = model.browser.openNewTab(), newTabID != selectedID {
                _ = model.browser.addTabToSplit(
                    BrowserTabDragItem(tabID: newTabID, spaceID: space.id, profileID: space.profileID),
                    joining: selectedID,
                    at: nil
                )
                model.pages.select()
                return
            }
        }
        _ = model.browser.openNewTab()
        model.pages.select()
    }
}

// MARK: - Shared Navigation Row Mapping & Dispatch

/// Shared action type executed by both the Command Palette and the universal New Tab omnibox.
enum OrbitPaletteNavigationAction {
    case copyText(String)
    case switchToTab(UUID)
    case switchToSpace(UUID, CommitPalettePick)
    case commitDirect(CommitPalettePick)
    case commitPick(CommitPalettePick, fallbackInput: String)
    case openAddress(String)

    @MainActor
    @discardableResult
    func execute(in model: BrowserRootModel, openInNewTab: Bool) -> Bool {
        switch self {
        case .copyText(let text):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            model.chrome.showNotice(
                BrowserNotice(message: String(localized: "Copied \(text)"), systemImage: "doc.on.doc")
            )
            return true

        case .switchToTab(let tabID):
            model.browser.selectTab(tabID)
            model.pages.select()
            model.paletteDidCommit()
            return true

        case .switchToSpace(let spaceID, let commit):
            do {
                _ = try model.browser.core.send(commit)
            } catch {
                guard model.browser.spaceModel(spaceID) != nil else {
                    model.chrome.showNotice(.failure(String(localized: "Couldn’t switch to that Space.")))
                    return false
                }
                model.browser.selectSpace(spaceID)
            }
            model.pages.selectSpace(accessController: model.spaceAccess)
            model.paletteDidCommit()
            return true

        case .commitDirect(let commit):
            do {
                _ = try model.browser.core.send(commit)
                model.pages.select()
                model.paletteDidCommit()
                return true
            } catch {
                model.chrome.showNotice(.failure(String(localized: "Couldn’t open that item.")))
                return false
            }

        case .commitPick(let commit, let fallbackInput):
            let effectiveCommit =
                openInNewTab
                ? CommitPalettePick(
                    origin: commit.origin,
                    text: commit.text,
                    target: commit.target,
                    opening: .newTab,
                    remember: commit.remember
                )
                : commit
            if openInNewTab || model.browser.shownTab != nil {
                do {
                    _ = try model.browser.core.send(effectiveCommit)
                    model.pages.select()
                    model.paletteDidCommit()
                    return true
                } catch {
                    return Self.navigateDirect(fallbackInput, in: model, openInNewTab: openInNewTab)
                }
            }
            return Self.navigateDirect(fallbackInput, in: model, openInNewTab: openInNewTab)

        case .openAddress(let input):
            return Self.navigateDirect(input, in: model, openInNewTab: openInNewTab)
        }
    }

    @MainActor
    private static func navigateDirect(_ input: String, in model: BrowserRootModel, openInNewTab: Bool) -> Bool {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let resolved = try? model.browser.core.query(
            ResolveAddress(
                workspaceID: model.browser.family.workspaceID,
                spaceID: model.browser.shownSpace?.id,
                input: trimmed
            )
        )
        let resolvedURL = resolved?.url.flatMap(URL.init(string:))

        if openInNewTab || model.browser.shownTab == nil {
            if let url = resolvedURL {
                _ = model.browser.openNewTab(url: url)
            } else if model.browser.openNewTab() != nil {
                _ = model.browser.navigateSelectedTab(to: trimmed)
            } else {
                return false
            }
            model.pages.select()
            model.paletteDidCommit()
            return true
        }

        if model.browser.shownTab?.surface.showsPage == false {
            if model.browser.navigateSelectedTab(to: trimmed) {
                model.pages.select()
                model.paletteDidCommit()
                return true
            }
            if let url = resolvedURL {
                _ = model.browser.openNewTab(url: url)
                model.pages.select()
                model.paletteDidCommit()
                return true
            }
            return false
        }

        model.pages.select()
        _ = model.pages.navigate(to: trimmed)
        model.paletteDidCommit()
        return true
    }
}

/// Shared ranked-row presentation model and bounded favicon decoder cache.
struct OrbitPaletteNavigationItem: Identifiable {
    // MARK: - Static Variables

    @MainActor private static var faviconCache: [Data: NSImage] = [:]
    @MainActor private static var faviconOrder: [Data] = []
    private static let maxCachedFavicons = 96

    // MARK: - Variables

    let id: String
    let title: String
    let subtitle: String?
    let symbol: String
    let faviconData: Data?
    let kind: PaletteRowKind
    let action: OrbitPaletteNavigationAction

    // MARK: - Actions

    @MainActor
    static func faviconImage(for data: Data) -> NSImage? {
        if let cached = faviconCache[data] { return cached }
        guard let image = NSImage(data: data) else { return nil }
        faviconCache[data] = image
        faviconOrder.append(data)
        if faviconOrder.count > maxCachedFavicons {
            let evicted = faviconOrder.removeFirst()
            faviconCache.removeValue(forKey: evicted)
        }
        return image
    }

    static func stripWWW(_ host: String) -> String {
        host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    @MainActor
    static func map(
        _ ranked: PaletteRankedRow,
        favicons: FaviconAssets,
        includeFolders: Bool
    ) -> OrbitPaletteNavigationItem? {
        let row = ranked.row
        let faviconData =
            row.tabID.flatMap { favicons.icon(of: $0)?.data }
            ?? row.iconTabIDs.lazy.compactMap { favicons.icon(of: $0)?.data }.first
        let host = row.address.flatMap { URL(string: $0)?.host() }.map(stripWWW)

        switch row.kind {
        case .calculation:
            guard case .paletteCopyMove(let copy) = ranked.primary.move else { return nil }
            return Self(
                id: ranked.id, title: row.title, subtitle: String(localized: "Copy"),
                symbol: "equal", faviconData: nil, kind: row.kind, action: .copyText(copy.text)
            )

        case .space:
            guard case .paletteSpaceMove(let spaceMove) = ranked.primary.move else { return nil }
            return Self(
                id: ranked.id, title: row.title, subtitle: String(localized: "Space"),
                symbol: "square.stack", faviconData: nil, kind: row.kind,
                action: .switchToSpace(spaceMove.spaceID, spaceMove.commit)
            )

        case .tab, .pinnedTab, .savedTab:
            guard let tabID = row.tabID else { return nil }
            return Self(
                id: ranked.id, title: row.title.isEmpty ? (host ?? "Tab") : row.title,
                subtitle: host, symbol: "globe", faviconData: faviconData,
                kind: row.kind, action: .switchToTab(tabID)
            )

        case .folder:
            guard includeFolders, let tabID = row.tabID else { return nil }
            return Self(
                id: ranked.id, title: row.title,
                subtitle: row.subtitle.isEmpty ? String(localized: "Folder") : row.subtitle,
                symbol: row.symbol ?? "folder", faviconData: nil,
                kind: row.kind, action: .switchToTab(tabID)
            )

        case .archivedTab:
            guard case .paletteCommitMove(let commitMove) = ranked.primary.move else { return nil }
            return Self(
                id: ranked.id, title: row.title,
                subtitle: host ?? (row.subtitle.isEmpty ? nil : row.subtitle),
                symbol: "archivebox", faviconData: faviconData,
                kind: row.kind, action: .commitDirect(commitMove.commit)
            )

        case .openAddress, .search, .searchSuggestion, .history:
            let fallbackInput = row.address ?? row.title
            let symbol: String =
                switch row.kind {
                case .openAddress: "globe"
                case .history: "clock"
                default: "magnifyingglass"
                }
            let subtitle: String? = (row.kind == .history) ? host : nil
            let action: OrbitPaletteNavigationAction =
                if case .paletteCommitMove(let commitMove) = ranked.primary.move {
                    .commitPick(commitMove.commit, fallbackInput: fallbackInput)
                } else {
                    .openAddress(fallbackInput)
                }
            return Self(
                id: ranked.id, title: row.title, subtitle: subtitle,
                symbol: symbol, faviconData: faviconData, kind: row.kind, action: action
            )

        default:
            return nil
        }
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

// MARK: - Inline URL Autocompletion Helper

enum OrbitPaletteCompletionHelper {
    /// Matches a typed prefix (e.g. `red` or `github.com/0x`) against open tabs and recent history
    /// so freshly visited sites auto-populate inline right away.
    static func inlineCompletion(
        for query: String,
        historyURLs: [String],
        tabURLs: [String]
    ) -> AddressCompletion? {
        guard query.count >= 2, !query.contains(where: \.isWhitespace) else { return nil }
        let lower = query.lowercased()
        let wantsPath = lower.contains("/")

        for raw in tabURLs + historyURLs {
            guard let url = URL(string: raw),
                let scheme = url.scheme?.lowercased(),
                scheme == "http" || scheme == "https",
                let rawHost = url.host(), !rawHost.isEmpty
            else { continue }

            let host = rawHost.hasPrefix("www.") ? String(rawHost.dropFirst(4)) : rawHost
            if wantsPath {
                let path = url.path
                guard !path.isEmpty, path != "/" else { continue }
                let display = host + path
                if display.lowercased().hasPrefix(lower), display.count > query.count {
                    let suffix = String(display.dropFirst(query.count))
                    return AddressCompletion(typed: query, suffix: suffix, accepted: url.absoluteString)
                }
            } else if host.lowercased().hasPrefix(lower), host.count > query.count {
                let suffix = String(host.dropFirst(query.count))
                return AddressCompletion(typed: query, suffix: suffix, accepted: "\(scheme)://\(rawHost)")
            }
        }
        return nil
    }

    static func dedupKey(for urlString: String) -> String {
        guard let url = URL(string: urlString), let rawHost = url.host()?.lowercased() else {
            return urlString.lowercased()
        }
        let host = rawHost.hasPrefix("www.") ? String(rawHost.dropFirst(4)) : rawHost
        let path = url.path == "/" ? "" : url.path.lowercased()
        return host + path
    }
}

// MARK: - Off-Main OhmKernel Ranking & OpenSearch Suggestions Engine

@MainActor
@Observable
final class OrbitPaletteSearchEngine {
    private(set) var rankedRows: [PaletteRankedRow] = []
    private(set) var inlineCompletion: AddressCompletion? = nil
    private(set) var lastQueryText: String = ""

    @ObservationIgnored private var sequence = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    func clear() {
        sequence &+= 1
        task?.cancel()
        task = nil
        if !rankedRows.isEmpty { rankedRows = [] }
        if inlineCompletion != nil { inlineCompletion = nil }
        if !lastQueryText.isEmpty { lastQueryText = "" }
    }

    func cancel() {
        sequence &+= 1
        task?.cancel()
        task = nil
    }

    func query(
        text: String,
        origin: PaletteOrigin,
        core: OhmKernel,
        allowsCompletion: Bool,
        allowsRemoteSuggestions: Bool = true
    ) {
        sequence &+= 1
        let revision = sequence
        task?.cancel()

        let match = PaletteMatches(
            origin: origin,
            text: text,
            narrowing: .paletteUnfiltered(PaletteUnfiltered()),
            allowsCompletion: allowsCompletion,
            pasteboard: nil,
            remote: nil,
            pageFacts: nil
        )

        task = Task { [weak self] in
            let initial = await Task.detached(priority: .userInitiated) {
                try? core.query(match)
            }.value
            guard !Task.isCancelled, let self, revision == self.sequence else { return }
            guard let frame = initial else {
                self.rankedRows = []
                self.inlineCompletion = nil
                self.lastQueryText = text
                return
            }
            self.rankedRows = frame.groups.flatMap(\.rows)
            self.inlineCompletion = frame.continuation?.completion
            self.lastQueryText = text

            guard allowsRemoteSuggestions,
                let suggestionAddress = frame.suggestionAddress,
                let url = URL(string: suggestionAddress)
            else { return }

            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, revision == self.sequence else { return }

            guard let data = try? await BrowserSearchSuggestionClient.shared.response(from: url),
                !data.isEmpty,
                data.count <= BrowserSearchSuggestionClient.maximumResponseByteCount
            else { return }

            let parsed = await Task.detached(priority: .userInitiated) {
                try? core.query(ParseOpenSearchSuggestions(body: data))
            }.value
            guard !Task.isCancelled, revision == self.sequence,
                let suggestions = parsed?.suggestions, !suggestions.isEmpty
            else { return }

            let mergedMatch = PaletteMatches(
                origin: origin,
                text: text,
                narrowing: .paletteUnfiltered(PaletteUnfiltered()),
                allowsCompletion: allowsCompletion,
                pasteboard: nil,
                remote: PaletteRemoteReply(address: suggestionAddress, suggestions: suggestions),
                pageFacts: nil
            )
            let merged = await Task.detached(priority: .userInitiated) {
                try? core.query(mergedMatch)
            }.value
            guard !Task.isCancelled, revision == self.sequence, let merged else { return }
            self.rankedRows = merged.groups.flatMap(\.rows)
            self.inlineCompletion = merged.continuation?.completion
            self.lastQueryText = text
        }
    }
}

// MARK: - Native Keyboard-Driven Input Field

struct OrbitPaletteTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    var inlineSuffix: String = ""
    let focusRevision: Int
    let selectAllOnFocus: Bool
    var onMoveUp: (() -> Void)?
    var onMoveDown: (() -> Void)?
    let onReturn: (NSEvent.ModifierFlags) -> Void
    let onEscape: () -> Void
    var onStopShortcut: (() -> Void)?
    /// Tab's own action; returning false lets Tab move the selection down as before.
    var onTab: (() -> Bool)? = nil
    var onAcceptInlineCompletion: (() -> Void)? = nil
    var onDeleteInlineCompletion: (() -> Void)? = nil

    func makeNSView(context: Context) -> FocusablePaletteTextField {
        let field = FocusablePaletteTextField(string: text)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 15, weight: .regular)
        field.placeholderString = placeholder
        field.lineBreakMode = .byClipping
        field.maximumNumberOfLines = 1
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        context.coordinator.field = field
        return field
    }

    func updateNSView(_ field: FocusablePaletteTextField, context: Context) {
        context.coordinator.parent = self
        if field.placeholderString != placeholder {
            field.placeholderString = placeholder
        }

        let desiredDisplay = text + inlineSuffix
        if let editor = field.currentEditor() as? NSTextView, !editor.hasMarkedText() {
            let currentSelection = editor.selectedRange()
            let typedLen = text.utf16.count
            let suffixLen = inlineSuffix.utf16.count
            let desiredSelection = NSRange(location: typedLen, length: suffixLen)

            if suffixLen > 0 {
                let caretAtEndOfTyped =
                    currentSelection.location == typedLen
                    && (currentSelection.length == 0
                        || currentSelection.location + currentSelection.length == editor.string.utf16.count)
                if editor.string != desiredDisplay || currentSelection != desiredSelection {
                    if caretAtEndOfTyped || editor.string == text {
                        context.coordinator.applyProgrammatic(
                            field: field, editor: editor, value: desiredDisplay, selection: desiredSelection)
                    }
                }
            } else if editor.string != text {
                context.coordinator.applyProgrammatic(
                    field: field,
                    editor: editor,
                    value: text,
                    selection: NSRange(location: typedLen, length: 0)
                )
            }
        } else if field.stringValue != desiredDisplay {
            context.coordinator.isApplyingProgrammatic = true
            field.stringValue = desiredDisplay
            context.coordinator.isApplyingProgrammatic = false
        }

        if context.coordinator.lastFocusRevision != focusRevision {
            context.coordinator.lastFocusRevision = focusRevision
            field.requestFocus(selectAll: selectAllOnFocus)
        }
    }

    static func dismantleNSView(_ field: FocusablePaletteTextField, coordinator: Coordinator) {
        coordinator.stopMonitor()
        if field.delegate === coordinator { field.delegate = nil }
    }

    @MainActor
    final class FocusablePaletteTextField: NSTextField {
        private var pendingFocus = false
        private var pendingSelectAll = false

        func requestFocus(selectAll: Bool) {
            pendingFocus = true
            pendingSelectAll = selectAll
            applyFocusIfInWindow()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil && pendingFocus {
                applyFocusIfInWindow()
            }
        }

        private func applyFocusIfInWindow() {
            guard let window else { return }
            let selectAll = pendingSelectAll
            let expectedText = stringValue
            pendingFocus = false
            window.makeFirstResponder(self)
            applySelection(selectAll: selectAll)
            DispatchQueue.main.async { [weak self] in
                guard let self, let win = self.window, self.stringValue == expectedText else { return }
                if win.firstResponder !== self.currentEditor() {
                    win.makeFirstResponder(self)
                    self.applySelection(selectAll: selectAll)
                }
            }
        }

        private func applySelection(selectAll: Bool) {
            if selectAll {
                currentEditor()?.selectAll(nil)
            } else if let editor = currentEditor() {
                let len = stringValue.utf16.count
                editor.selectedRange = NSRange(location: len, length: 0)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: OrbitPaletteTextField
        weak var field: NSTextField?
        var lastFocusRevision: Int = -1
        var isApplyingProgrammatic = false
        private var keyMonitor: Any?

        private static let returnKeyCodes: Set<UInt16> = [36, 76]

        init(parent: OrbitPaletteTextField) {
            self.parent = parent
        }

        func applyProgrammatic(
            field: NSTextField,
            editor: NSTextView,
            value: String,
            selection: NSRange
        ) {
            isApplyingProgrammatic = true
            field.stringValue = value
            editor.string = value
            editor.setSelectedRange(selection)
            isApplyingProgrammatic = false
        }

        private func hasHighlightedInlineSuffix(in textView: NSTextView) -> Bool {
            guard !parent.inlineSuffix.isEmpty else { return false }
            let range = textView.selectedRange()
            return range.location == parent.text.utf16.count && range.length == parent.inlineSuffix.utf16.count
                && textView.string == parent.text + parent.inlineSuffix
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            if let editor = field?.currentEditor() as? NSTextView {
                editor.isAutomaticQuoteSubstitutionEnabled = false
                editor.isAutomaticDashSubstitutionEnabled = false
                editor.isAutomaticTextCompletionEnabled = false
                editor.isAutomaticSpellingCorrectionEnabled = false
            }
            startMonitor()
        }

        func controlTextDidChange(_ notification: Notification) {
            guard !isApplyingProgrammatic, let field else { return }
            let value = (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
            if parent.text != value {
                parent.text = value
            }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            stopMonitor()
        }

        private func syncLiveText() {
            guard let field else { return }
            if let editor = field.currentEditor() as? NSTextView, hasHighlightedInlineSuffix(in: editor) {
                return
            }
            let latest = (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
            if parent.text != latest {
                parent.text = latest
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            let modifiers = NSApp.currentEvent?.modifierFlags ?? []
            switch selector {
            case #selector(NSResponder.deleteBackward(_:)) where hasHighlightedInlineSuffix(in: textView):
                if let field {
                    applyProgrammatic(
                        field: field,
                        editor: textView,
                        value: parent.text,
                        selection: NSRange(location: parent.text.utf16.count, length: 0)
                    )
                }
                parent.onDeleteInlineCompletion?()
                return true
            case #selector(NSResponder.moveRight(_:)) where hasHighlightedInlineSuffix(in: textView):
                let accepted = parent.text + parent.inlineSuffix
                if let field {
                    applyProgrammatic(
                        field: field,
                        editor: textView,
                        value: accepted,
                        selection: NSRange(location: accepted.utf16.count, length: 0)
                    )
                }
                parent.onAcceptInlineCompletion?()
                return true
            case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)):
                if let up = parent.onMoveUp {
                    up()
                    return true
                }
                return selector == #selector(NSResponder.insertBacktab(_:)) && parent.onTab?() == true
            case #selector(NSResponder.insertTab(_:)) where parent.onTab?() == true:
                return true
            case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)):
                guard let down = parent.onMoveDown else { return false }
                down()
                return true
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                syncLiveText()
                parent.onReturn(modifiers)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onEscape()
                return true
            default:
                return false
            }
        }

        private func startMonitor() {
            guard keyMonitor == nil else { return }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let window = event.window
                let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
                let chars = event.charactersIgnoringModifiers
                let keyCode = event.keyCode
                let consumed = MainActor.assumeIsolated { () -> Bool in
                    guard let self, let field = self.field, let editor = field.currentEditor(),
                        window === field.window, window?.firstResponder === editor
                    else { return false }

                    if mods == [.command], chars == ".", let stop = self.parent.onStopShortcut {
                        stop()
                        return true
                    }

                    if Self.returnKeyCodes.contains(keyCode),
                        !mods.intersection([.command, .shift, .option]).isEmpty,
                        (editor as? NSTextView)?.hasMarkedText() != true
                    {
                        self.syncLiveText()
                        self.parent.onReturn(mods)
                        return true
                    }

                    return false
                }
                return consumed ? nil : event
            }
        }

        func stopMonitor() {
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
            }
            keyMonitor = nil
        }

        isolated deinit {
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
            }
        }
    }
}

/// Ensures Escape always dismisses the open palette even if focus has not yet transferred from WKWebView.
private struct OrbitPaletteEscapeFallback: NSViewRepresentable {
    let onEscape: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.onEscape = onEscape
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        nsView.onEscape = onEscape
    }

    final class MonitorView: NSView {
        var onEscape: (() -> Void)?
        nonisolated(unsafe) private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let win = self.window, event.window === win else { return event }
                guard event.keyCode == 53,
                    event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
                else { return event }
                if let tv = win.firstResponder as? NSTextView, tv.hasMarkedText() {
                    return event
                }
                self.onEscape?()
                return nil
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}
