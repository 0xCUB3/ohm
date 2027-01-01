import SwiftUI
import UIKit

/// Address field suggestions, inline completion, and row actions.
@MainActor
struct OrbitMobileAddressSuggestions {
    // MARK: - Types

    struct Offer {
        let completion: AddressCompletion?
        let sections: [Section]
        let showsLibrary: Bool
    }

    struct Row: Identifiable {
        let id: String
        let symbol: String
        let title: String
        var subtitle: String? = nil
        var faviconData: Data? = nil
        var canOpenInSplit = false
        let action: @MainActor (PaletteOpening) -> Void

        @MainActor @ViewBuilder var icon: some View {
            if let faviconData, let image = OrbitFaviconCache.shared.image(for: faviconData) {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
                    .frame(width: 30, height: 30).clipShape(.rect(cornerRadius: 7))
            } else {
                Image(systemName: symbol).font(.callout).foregroundStyle(.secondary)
                    .frame(width: 30, height: 30).background(.fill.tertiary, in: .rect(cornerRadius: 7))
            }
        }
    }

    struct Section: Identifiable {
        let title: String
        let rows: [Row]
        var id: String { title }
        var height: CGFloat { rows.reduce(40) { $0 + ($1.subtitle?.isEmpty == false ? 58 : 52) } }
    }

    // MARK: - Static Variables

    private static let sectionLimit = 4
    private static let namedCommandLimit = 2

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let search: BrowserAddressSearch?
    let engine: OrbitPaletteSearchEngine
    let completes: Bool
    let supportsSplit: Bool
    let toggleLayout: (() -> Void)?
    let togglePrivateBrowsing: () -> Void
    private var browser: BrowserStore { model.browser }
    private var pages: MobileBrowserPageStore { model.pages }
    private var text: String { search?.text ?? "" }
    private var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canAsk: Bool { model.presentation.conversation != nil }
    var isSearching: Bool { engine.site != nil || search?.typed != nil && !trimmedText.isEmpty }

    private var autocompleteText: String {
        engine.site == nil ? Self.strippingSchemeForAutocomplete(text) : text
    }

    var completion: AddressCompletion? {
        guard completes, engine.site == nil, isSearching, !model.selectedSpaceIsLocked, let space = browser.shownSpace
        else { return nil }
        let query = autocompleteText
        if let found = engine.inlineCompletion, !found.suffix.isEmpty,
            found.typed.lowercased() == query.lowercased()
        {
            return AddressCompletion(typed: text, suffix: found.suffix, accepted: found.accepted)
        }
        return engine.knownCompletion(for: text, in: space, access: model.spaceAccess)
    }

    var offer: Offer {
        let completion = completion
        return Offer(
            completion: completion, sections: sections(with: completion),
            showsLibrary: !isSearching && !browser.isPrivateBrowsing)
    }

    func sections(with completion: AddressCompletion?) -> [Section] {
        guard !model.selectedSpaceIsLocked, isSearching else { return [] }
        if engine.site != nil {
            let section = Section(title: String(localized: "Suggestions"), rows: allowedItems.map(row(from:)))
            return section.rows.isEmpty ? [] : [section]
        }
        if trimmedText.hasPrefix("?"), canAsk { return [question] }
        return (trimmedText.hasPrefix(">") ? [commands] : searchSections(with: completion)).filter { !$0.rows.isEmpty }
    }

    private var question: Section {
        let prompt = trimmedText.dropFirst().trimmingCharacters(in: .whitespaces)
        let title = prompt.isEmpty ? String(localized: "Ask Ohm") : String(localized: "Ask “\(prompt)”")
        return Section(
            title: String(localized: "Ask"),
            rows: [Row(id: "ask", symbol: "sparkles", title: title) { _ in model.ask(prompt) }])
    }

    private var origin: PaletteOrigin? {
        browser.shownSpace.map {
            PaletteOrigin(
                windowID: browser.windowID, spaceID: $0.id, tabID: browser.shownTab?.id,
                pageID: pages.activePage?.corePage.id, surface: .location)
        }
    }

    private var access: OrbitPaletteSpaceAccess {
        OrbitPaletteSpaceAccess(
            spaces: browser.spaceModels, shownSpace: browser.shownSpace, isSpaceLocked: model.spaceAccess.isLocked)
    }

    private var allowedItems: [OrbitPaletteNavigationItem] {
        guard let origin else { return [] }
        return access.allowed(
            engine.mappedNavigationItems(
                for: autocompleteText, origin: origin, favicons: browser.core.state.favicons, includeFolders: false,
                limit: 12))
    }

    private func searchSections(with completion: AddressCompletion?) -> [Section] {
        let raw = trimmedText
        var library: [OrbitPaletteNavigationItem] = []
        var guesses: [OrbitPaletteNavigationItem] = []
        for item in allowedItems {
            if item.isInLibrary {
                library.append(item)
            } else if item.site != nil || item.kind != .search && item.kind != .openAddress {
                guesses.append(item)
            }
        }
        let isAddress = Self.looksLikeAddress(raw)
        var suggestions = [
            Row(
                id: "typed", symbol: isAddress ? "globe" : "magnifyingglass", title: raw,
                canOpenInSplit: canOpenInSplit(.openAddress(raw)), action: openTyped(opening:))
        ]
        if let completion {
            let address = completion.typed + completion.suffix
            let known = library.first { $0.subtitle.map { address.hasPrefix($0) } == true }
            let completionAction = OrbitPaletteNavigationAction.openAddress(completion.accepted)
            suggestions.insert(
                Row(
                    id: "completion", symbol: "globe", title: address, faviconData: known?.faviconData,
                    canOpenInSplit: canOpenInSplit(completionAction)
                ) { opening in
                    guard let current = self.completion else { return }
                    perform(.openAddress(current.accepted), opening: opening)
                }, at: 0)
        }
        if let site = engine.offeredSite(completing: completion != nil) {
            suggestions.append(
                Row(id: "site", symbol: site.kind.symbol, title: site.actionTitle) { _ in _ = enterSite() })
        }
        suggestions += guesses.prefix(Self.sectionLimit - 1).map(row(from:))
        if canAsk, !isAddress {
            suggestions.append(
                Row(id: "ask", symbol: "sparkles", title: String(localized: "Ask “\(raw)”")) { _ in model.ask(raw) })
        }
        let namedCommands = isAddress || completion != nil ? [] : commandsNamed(by: raw)
        return [
            Section(title: String(localized: "Suggestions"), rows: suggestions),
            Section(title: String(localized: "Commands"), rows: namedCommands),
            Section(
                title: String(localized: "History and Tabs"),
                rows: library.prefix(Self.sectionLimit).map(row(from:))),
            Section(title: String(localized: "On This Page"), rows: findRow(raw)),
        ]
    }

    private var commands: Section {
        let filter = Self.words(in: trimmedText)
        let rows = commandRows.filter { row in
            let title = Self.words(in: row.title)
            return filter.allSatisfy { word in title.contains { $0.contains(word) } }
        }
        return Section(title: String(localized: "Commands"), rows: rows)
    }

    /// The commands whose title words match every prefix in `query`, for a search that has no `>`.
    /// The search already offers Ask and Find in rows of their own.
    private func commandsNamed(by query: String) -> [Row] {
        let words = Self.words(in: query)
        guard query.count > 2, !words.isEmpty else { return [] }
        let named = commandRows.filter { row in
            let title = Self.words(in: row.title)
            return row.id != "ask" && row.id != "find"
                && words.allSatisfy { word in title.contains { $0.hasPrefix(word) } }
        }
        return Array(named.prefix(Self.namedCommandLimit))
    }

    private static func words(in text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    // MARK: - Actions - Search

    /// Ranks the text, with `now` before it returns.
    func refresh(now: Bool = false) {
        guard isSearching, !model.selectedSpaceIsLocked, let origin else { return engine.clear() }
        let queryText = autocompleteText
        if engine.site == nil {
            guard !trimmedText.hasPrefix(">"), !trimmedText.hasPrefix("?"),
                queryText.contains(where: { !$0.isWhitespace })
            else { return engine.clear() }
        }
        engine.query(
            text: queryText, origin: origin, core: browser.core, allowsCompletion: true,
            allowsRemoteSuggestions: !browser.isPrivateBrowsing, now: now)
    }

    /// Searches only the site the text names. Returns `false` when it names none.
    func enterSite() -> Bool {
        guard engine.site == nil else { return false }
        refresh(now: true)
        guard let provider = engine.offeredSite(completing: completion != nil) else { return false }
        engine.site = OrbitSiteSearch(provider: provider, word: text)
        model.send(.typedSearch(""))
        return true
    }

    /// Searches everything again, with the word that named the site if nothing followed it. Returns `false` when the
    /// field searched no site.
    @discardableResult
    func leaveSite() -> Bool {
        guard let site = engine.site else { return false }
        engine.site = nil
        if text.isEmpty { model.send(.typedSearch(site.word)) }
        return true
    }

    private static func strippingSchemeForAutocomplete(_ input: String) -> String {
        let lower = input.lowercased()
        if lower.hasPrefix("https://") { return String(input.dropFirst(8)) }
        if lower.hasPrefix("http://") { return String(input.dropFirst(7)) }
        return input
    }

    private static func looksLikeAddress(_ input: String) -> Bool {
        guard !input.contains(" ") else { return false }
        let lower = input.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("localhost")
            || (input.contains(".") && !input.hasPrefix(".") && !input.hasSuffix("."))
    }

    // MARK: - Actions - Rows

    /// A row for `item`, which can stay on screen while the results for a later edit are ranked. Choosing it runs what
    /// the live text's results hold under its ID, and nothing when they hold none or its Space has locked.
    private func row(from item: OrbitPaletteNavigationItem) -> Row {
        Row(
            id: item.id, symbol: item.symbol, title: item.title, subtitle: item.subtitle,
            faviconData: item.faviconData, canOpenInSplit: canOpenInSplit(item.action)
        ) { opening in
            guard let origin,
                let live = engine.item(
                    item.id, for: autocompleteText, origin: origin, favicons: browser.core.state.favicons,
                    includeFolders: false),
                !access.allowed([live]).isEmpty
            else { return }
            perform(live.action, opening: opening)
        }
    }

    /// Opens the text itself. A site never hands its query to the default search.
    func openTyped(opening: PaletteOpening) {
        guard engine.site == nil else { return }
        if opening == .here {
            model.send(.submit)
        } else if !trimmedText.isEmpty {
            perform(.openAddress(trimmedText), opening: opening)
        }
    }

    private func canOpenInSplit(_ action: OrbitPaletteNavigationAction) -> Bool {
        supportsSplit && action.canOpenInSplit(in: browser, access: model.spaceAccess)
    }

    private func findRow(_ query: String) -> [Row] {
        guard !Self.looksLikeAddress(query),
            browser.shownTab?.surface == .webPage,
            let page = model.selectedPage,
            page.live.displayURL != nil
        else { return [] }
        return [
            Row(id: "find", symbol: "text.page.badge.magnifyingglass", title: String(localized: "Find “\(query)”")) {
                _ in
                model.findOnPage(query)
            }
        ]
    }

    private var commandRows: [Row] {
        func cmd(_ id: String, _ symbol: String, _ title: String, _ action: @escaping @MainActor () -> Void) -> Row {
            Row(id: id, symbol: symbol, title: title) { _ in
                model.send(.close)
                action()
            }
        }
        var rows: [Row] = []
        if let space = browser.shownSpace, let page = model.selectedPage,
            let blocking = SiteContentBlockingSwitch(core: browser.core, spaceID: space.id, url: page.live.documentURL)
        {
            rows.append(
                cmd("blocking", blocking.menuSystemImage, blocking.menuTitle) {
                    Task { await model.toggleAdBlocker(blocking) }
                })
            if model.canHideElements {
                rows.append(
                    Row(
                        id: "hide-elements", symbol: "eye.slash", title: String(localized: "Hide Elements"),
                        action: { _ in model.hideElements() }))
            }
        }
        rows.append(
            Row(id: "settings", symbol: "gearshape", title: String(localized: "Settings")) { _ in model.openSettings() }
        )
        if !model.selectedSpaceIsLocked {
            rows.append(
                Row(id: "new-tab", symbol: "plus", title: String(localized: "New Tab")) { _ in
                    model.openNewTabAndSearch()
                })
        }
        if canAsk {
            rows.append(
                Row(id: "ask", symbol: "sparkles", title: String(localized: "Ask Ohm")) { _ in
                    model.send(.typedSearch(""))
                    model.askOhm()
                })
        }
        if supportsSplit, browser.allows(.separateSplitTabs), let tabID = browser.shownTab?.id {
            rows.append(
                cmd("separate", "rectangle.split.2x1.slash", String(localized: "Separate Tabs")) {
                    model.separateSplit(containing: tabID)
                })
        }
        if let toggleLayout {
            let title =
                model.showsSidebar ? String(localized: "Hide Sidebar") : String(localized: "Show Sidebar")
            rows.append(cmd("layout", "sidebar.left", title) { toggleLayout() })
        }
        if let page = model.selectedPage {
            rows.append(
                Row(id: "find", symbol: "text.page.badge.magnifyingglass", title: String(localized: "Find on Page")) {
                    _ in
                    model.findOnPage()
                })
            if let item = model.websiteModeItem {
                rows.append(cmd("website-mode", item.symbol, item.title, item.perform))
            }
            rows.append(cmd("reload", "arrow.clockwise", String(localized: "Reload Page")) { page.reload() })
        }
        for space in browser.availableSpaces where space.id != browser.selectedSpaceID {
            rows.append(
                cmd(
                    "space-\(space.id)",
                    OrbitSpacePicker.symbolName(for: space, isLocked: model.spaceAccess.isLocked(space)),
                    String(localized: "Switch Space: \(space.settings.name)")
                ) { model.selectSpace(space.id) })
        }
        let privateTitle =
            browser.isPrivateBrowsing
            ? String(localized: "Exit Private Browsing") : String(localized: "Private Browsing")
        rows.append(cmd("private", "hand.raised", privateTitle) { togglePrivateBrowsing() })
        return rows
    }

    // MARK: - Actions - Choosing

    private func perform(_ action: OrbitPaletteNavigationAction, opening requested: PaletteOpening = .here) {
        let opening = requested == .splitView && !canOpenInSplit(action) ? .newTab : requested
        switch action {
        case .copyText(let text):
            UIPasteboard.general.string = text
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            pages.notices.show(.copied)
            model.send(.close)
        case .switchToTab(let tabID):
            if opening == .splitView {
                splitWithTab(tabID)
            } else {
                showTab(tabID)
            }
        case .switchToSpace(let spaceID, let commit):
            commitPick(commit, leavingFor: spaceID)
        case .commitDirect(let commit):
            commitPick(commit)
        case .commitPick(let commit, let fallback):
            let effective =
                opening == .here
                ? (model.presentation.search?.opensNewTab == true ? .newTab : .here)
                : opening
            let updated = CommitPalettePick(
                origin: commit.origin, text: commit.text, target: commit.target,
                opening: effective, remember: commit.remember)
            commitPick(updated, fallback: fallback)
        case .openAddress(let input):
            if opening == .here {
                model.send(.typedSearch(input))
                model.send(.submit)
            } else {
                openAddress(input, opening: opening)
            }
        }
    }

    private func openAddress(_ input: String, opening: PaletteOpening) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return model.send(.close) }
        if opening == .splitView, !model.selectedSpaceIsLocked, let url = browser.resolvedAddress(trimmed),
            browser.openBesideShownTab(url)
        {
            model.send(.opened)
            model.prepareSplitCardPages()
            return
        }
        if opening == .newTab {
            model.send(.opened)
            model.open(trimmed, inNewTab: true)
            return
        }
        model.send(.typedSearch(trimmed))
        model.send(.submit)
    }

    private func splitWithTab(_ tabID: UUID) {
        model.send(.close)
        guard let space = browser.shownSpace, !model.spaceAccess.isLocked(space),
            browser.splitTabWithSelectedTab(tabID, matching: BrowserSpaceRuntimeAssignment(space: space))
        else { return showTab(tabID) }
        model.prepareSplitCardPages()
    }

    private func commitPick(
        _ commit: CommitPalettePick, leavingFor spaceID: UUID? = nil, fallback: String? = nil
    ) {
        guard !isLocked(commit.origin.spaceID), spaceID.map(isLocked) != true,
            commit.origin.spaceID == browser.selectedSpaceID,
            spaceID != nil || commit.origin.tabID == browser.shownTab?.id
        else { return model.send(.close) }
        guard (try? browser.core.send(commit)) != nil else {
            if let fallback { openAddress(fallback, opening: commit.opening) }
            return
        }
        model.send(.opened)
        if commit.opening == .splitView {
            model.prepareSplitCardPages()
        } else {
            pages.select()
        }
    }

    private func isLocked(_ spaceID: UUID) -> Bool {
        browser.spaceModel(spaceID).map(model.spaceAccess.isLocked) ?? true
    }

    private func showTab(_ tabID: UUID) {
        model.send(.close)
        guard
            let space = browser.spaceModels.first(where: {
                !model.spaceAccess.isLocked($0) && $0.shownTab(tabID) != nil
            })
        else { return }
        if browser.selectedSpaceID != space.id { model.selectSpace(space.id) }
        model.selectTab(tabID)
    }
}

extension OrbitPaletteNavigationItem {
    fileprivate var isInLibrary: Bool {
        switch kind {
        case .history, .tab, .pinnedTab, .savedTab, .archivedTab, .space: true
        default: false
        }
    }
}
