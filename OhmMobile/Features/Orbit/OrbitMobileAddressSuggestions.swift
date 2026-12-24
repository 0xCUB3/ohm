import SwiftUI
import UIKit

/// What the address field offers for the words in it, and what choosing one
/// does.
@MainActor
struct OrbitMobileAddressSuggestions {
    // MARK: - Types

    struct Row: Identifiable {
        let id: String
        let symbol: String
        let title: String
        var subtitle: String? = nil
        var faviconData: Data? = nil
        let action: @MainActor () -> Void
    }

    struct Section: Identifiable {
        let title: String
        let rows: [Row]

        var id: String { title }
    }

    // MARK: - Static Variables

    private static let sectionLimit = 4

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let engine: OrbitPaletteSearchEngine
    /// Whether the last key added to the words, which one that took from them didn't mean to complete.
    let completes: Bool
    let supportsSplit: Bool
    let toggleLayout: (() -> Void)?
    let togglePrivateBrowsing: () -> Void

    private var browser: BrowserStore { model.browser }
    private var pages: MobileBrowserPageStore { model.pages }
    private var text: String { model.presentation.search?.text ?? "" }
    private var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canAsk: Bool { model.presentation.conversation != nil }

    /// Whether the words are something to look up rather than the address
    /// the field opened with.
    var isSearching: Bool { model.presentation.search?.typed != nil && !trimmedText.isEmpty }

    /// The known address the words begin, which Return opens.
    var completion: AddressCompletion? {
        guard completes, isSearching, !model.selectedSpaceIsLocked, let space = browser.shownSpace else { return nil }
        if let found = engine.inlineCompletion, !found.suffix.isEmpty, found.typed.lowercased() == text.lowercased() {
            return found
        }
        return OrbitPaletteCompletionHelper.inlineCompletion(
            for: text, historyURLs: space.groupHistory.map(\.url), tabURLs: space.tabs.models.compactMap(\.url))
    }

    /// What it offers, with `completion` first. Both are worked out from the
    /// whole history, so a view asks for each once.
    func sections(with completion: AddressCompletion?) -> [Section] {
        guard !model.selectedSpaceIsLocked, isSearching else { return [] }
        if trimmedText.hasPrefix("?"), canAsk { return [question] }
        let sections = trimmedText.hasPrefix(">") ? [commands] : searchSections(with: completion)
        return sections.filter { !$0.rows.isEmpty }
    }

    /// A question mark first asks instead of searching.
    private var question: Section {
        let prompt = trimmedText.dropFirst().trimmingCharacters(in: .whitespaces)
        let title = prompt.isEmpty ? String(localized: "Ask Ohm") : String(localized: "Ask “\(prompt)”")
        return Section(
            title: String(localized: "Ask"),
            rows: [
                Row(id: "ask", symbol: "sparkles", title: title) {
                    model.ask(prompt)
                }
            ])
    }

    /// Where the words are typed, which what ranks for them holds to.
    private var origin: PaletteOrigin? {
        browser.shownSpace.map {
            PaletteOrigin(
                windowID: browser.windowID, spaceID: $0.id, tabID: browser.shownTab?.id,
                pageID: pages.activePage?.corePage.id, surface: .location)
        }
    }

    private func searchSections(with completion: AddressCompletion?) -> [Section] {
        guard let origin else { return [] }
        let raw = trimmedText
        let items = engine.mappedNavigationItems(
            for: text, origin: origin, favicons: browser.core.state.favicons, includeFolders: false, limit: 12
        )
        .filter {
            $0.isAllowed(
                spaces: browser.spaceModels, shownSpace: browser.shownSpace,
                isSpaceLocked: model.spaceAccess.isLocked)
        }
        let library = items.filter(\.isInLibrary)
        // The first row already opens or searches for the words themselves.
        let guesses = items.filter { !$0.isInLibrary && $0.kind != .search && $0.kind != .openAddress }

        var suggestions = [
            Row(id: "typed", symbol: Self.looksLikeAddress(raw) ? "globe" : "magnifyingglass", title: raw) {
                model.send(.submit)
            }
        ]
        if let completion {
            let address = completion.typed + completion.suffix
            let known = library.first { $0.subtitle.map { address.hasPrefix($0) } == true }
            suggestions.insert(
                Row(id: "completion", symbol: "globe", title: address, faviconData: known?.faviconData) {
                    perform(.openAddress(completion.accepted))
                }, at: 0)
        }
        suggestions += guesses.prefix(Self.sectionLimit - 1).map(row(from:))
        if canAsk, !Self.looksLikeAddress(raw) {
            suggestions.append(
                Row(id: "ask", symbol: "sparkles", title: String(localized: "Ask “\(raw)”")) {
                    model.ask(raw)
                })
        }
        return [
            Section(title: String(localized: "Suggestions"), rows: suggestions),
            Section(
                title: String(localized: "History and Tabs"),
                rows: library.prefix(Self.sectionLimit).map(row(from:))),
            Section(title: String(localized: "On This Page"), rows: findRow(raw)),
        ]
    }

    private var commands: Section {
        let filter = trimmedText.dropFirst().trimmingCharacters(in: .whitespaces).lowercased()
        let rows = commandRows.filter { filter.isEmpty || $0.title.lowercased().contains(filter) }
        return Section(title: String(localized: "Commands"), rows: rows)
    }

    // MARK: - Actions - Search

    func refresh() {
        guard isSearching, !trimmedText.hasPrefix(">"), !trimmedText.hasPrefix("?"), !model.selectedSpaceIsLocked,
            let origin
        else {
            engine.clear()
            return
        }
        engine.query(
            text: text, origin: origin, core: browser.core, allowsCompletion: true,
            allowsRemoteSuggestions: !browser.isPrivateBrowsing)
    }

    private static func looksLikeAddress(_ input: String) -> Bool {
        guard !input.contains(" ") else { return false }
        let lower = input.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("localhost") { return true }
        return input.contains(".") && !input.hasPrefix(".") && !input.hasSuffix(".")
    }

    // MARK: - Actions - Rows

    private func row(from item: OrbitPaletteNavigationItem) -> Row {
        Row(
            id: item.id, symbol: item.symbol, title: item.title, subtitle: item.subtitle,
            faviconData: item.faviconData
        ) { perform(item.action) }
    }

    private func findRow(_ query: String) -> [Row] {
        guard model.selectedPage != nil else { return [] }
        return [
            Row(id: "find", symbol: "text.page.badge.magnifyingglass", title: String(localized: "Find “\(query)”")) {
                model.findOnPage(query)
            }
        ]
    }

    private var commandRows: [Row] {
        var rows: [Row] = []
        if let space = browser.shownSpace, let page = model.selectedPage,
            let blocking = SiteContentBlockingSwitch(core: browser.core, spaceID: space.id, url: page.live.documentURL)
        {
            rows.append(
                Row(id: "blocking", symbol: blocking.menuSystemImage, title: blocking.menuTitle) {
                    model.send(.close)
                    Task { await model.toggleAdBlocker(blocking) }
                })
            if model.canHideElements {
                rows.append(
                    Row(
                        id: "hide-elements", symbol: "eye.slash", title: String(localized: "Hide Elements"),
                        action: model.hideElements))
            }
        }
        rows.append(
            Row(id: "settings", symbol: "gearshape", title: String(localized: "Settings")) { model.openSettings() })
        if canAsk {
            rows.append(
                Row(id: "ask", symbol: "sparkles", title: String(localized: "Ask Ohm")) {
                    model.send(.typedSearch(""))
                    model.startAsking()
                })
        }
        if supportsSplit, browser.allows(.separateSplitTabs), let tabID = browser.shownTab?.id {
            rows.append(
                Row(id: "separate", symbol: "rectangle.split.2x1.slash", title: String(localized: "Separate Tabs")) {
                    model.send(.close)
                    model.separateSplit(containing: tabID)
                })
        }
        if let toggleLayout {
            rows.append(
                Row(id: "layout", symbol: "sidebar.left", title: String(localized: "Toggle Topbar / Sidebar")) {
                    model.send(.close)
                    toggleLayout()
                })
        }
        if let page = model.selectedPage {
            rows.append(
                Row(id: "find", symbol: "text.page.badge.magnifyingglass", title: String(localized: "Find on Page")) {
                    model.findOnPage()
                })
            rows.append(
                Row(id: "reload", symbol: "arrow.clockwise", title: String(localized: "Reload Page")) {
                    model.send(.close)
                    page.reload()
                })
        }
        for space in browser.spaceModels where space.id != browser.selectedSpaceID {
            rows.append(
                Row(
                    id: "space-\(space.id)",
                    symbol: OrbitSpacePicker.symbolName(for: space, isLocked: model.spaceAccess.isLocked(space)),
                    title: String(localized: "Switch Space: \(space.settings.name)")
                ) {
                    model.send(.close)
                    model.selectSpace(space.id)
                })
        }
        rows.append(
            Row(
                id: "private", symbol: "hand.raised",
                title: browser.isPrivateBrowsing
                    ? String(localized: "Exit Private Browsing") : String(localized: "Private Browsing")
            ) {
                model.send(.close)
                togglePrivateBrowsing()
            })
        return rows
    }

    // MARK: - Actions - Choosing

    private func perform(_ action: OrbitPaletteNavigationAction) {
        switch action {
        case .copyText(let text):
            UIPasteboard.general.string = text
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            pages.notices.show(.copied)
            model.send(.close)
        case .switchToTab(let tabID):
            showTab(tabID)
        case .switchToSpace(let spaceID, let commit):
            commitPick(commit, leavingFor: spaceID)
        case .commitDirect(let commit):
            commitPick(commit)
        case .commitPick(let commit, _):
            commitPick(
                CommitPalettePick(
                    origin: commit.origin, text: commit.text, target: commit.target,
                    opening: model.presentation.search?.opensNewTab == true ? .newTab : .here,
                    remember: commit.remember))
        case .openAddress(let input):
            model.send(.typedSearch(input))
            model.send(.submit)
        }
    }

    /// Sends a pick the core ranked, while it still answers the words, tab
    /// and Space it was ranked for.
    private func commitPick(_ commit: CommitPalettePick, leavingFor spaceID: UUID? = nil) {
        guard !isLocked(commit.origin.spaceID), spaceID.map(isLocked) != true,
            commit.origin.spaceID == browser.selectedSpaceID,
            spaceID != nil || commit.origin.tabID == browser.shownTab?.id,
            commit.text == text
        else {
            model.send(.close)
            return
        }
        model.send(.opened)
        guard (try? browser.core.send(commit)) != nil else { return }
        pages.select()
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
    /// Whether it is something this browser already has, not a guess at what
    /// the words mean.
    fileprivate var isInLibrary: Bool {
        [.history, .tab, .pinnedTab, .savedTab, .archivedTab, .space].contains(kind)
    }
}
