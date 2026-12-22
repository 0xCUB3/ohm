import XCTest

@testable import Ohm

@MainActor
final class OrbitCommandPaletteTests: XCTestCase {
    func testLocationReturnRequiresVisibleCurrentResultOrExplicitHistorySelection() {
        let controller = OrbitCommandPaletteController()
        controller.open(mode: .search)
        let ids = ["history", "tab"]
        XCTAssertNil(controller.selection(in: ids))
        controller.revealsMatches = true
        controller.query = "  "
        XCTAssertNil(controller.selection(in: ids))
        controller.selectedID = "tab"
        XCTAssertEqual(controller.selection(in: ids), "tab")
        XCTAssertNil(controller.selection(in: ["history"]))
        controller.query = "example"
        controller.selectedID = nil
        XCTAssertEqual(controller.selection(in: ids), "history")
        controller.reselectLocation()
        XCTAssertNil(controller.selection(in: ids))
        XCTAssertEqual(controller.query, "example")
        XCTAssertTrue(controller.selectAllOnFocus)
        controller.dismiss(restoreFocus: false)
    }

    func testDefaultCommandBarModePersistence() {
        let suiteName = "ohm.tests.commandbar.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = BrowserDeviceAppearanceStore(defaults: defaults)
        XCTAssertEqual(store.defaultCommandBarMode, .search)

        store.defaultCommandBarMode = .ask
        let reloaded = BrowserDeviceAppearanceStore(defaults: defaults)
        XCTAssertEqual(reloaded.defaultCommandBarMode, .ask)
    }

    func testTabModeTogglePreservesQueryAndRespectsGuards() {
        let controller = OrbitCommandPaletteController()
        controller.open(mode: .search, canUseAsk: true, initialQuery: "https://example.com")
        XCTAssertEqual(controller.mode, .search)
        XCTAssertTrue(controller.selectAllOnFocus)

        // The page's own address never becomes a question, and Search gets it back selected.
        XCTAssertTrue(controller.toggleMode(canUseAsk: true))
        XCTAssertEqual(controller.query, "")
        XCTAssertTrue(controller.toggleMode(canUseAsk: true))
        XCTAssertEqual(controller.query, "https://example.com")
        XCTAssertTrue(controller.selectAllOnFocus)

        controller.query = "compare flight prices"
        XCTAssertTrue(controller.toggleMode(canUseAsk: true))
        XCTAssertEqual(controller.mode, .ask)
        XCTAssertEqual(controller.query, "compare flight prices")
        XCTAssertFalse(controller.selectAllOnFocus)

        XCTAssertTrue(controller.toggleMode(canUseAsk: true))
        XCTAssertEqual(controller.mode, .search)
        XCTAssertEqual(controller.query, "compare flight prices")

        controller.query = "> sidebar"
        XCTAssertFalse(controller.toggleMode(canUseAsk: true))
        XCTAssertEqual(controller.mode, .search)

        controller.query = "hello"
        XCTAssertFalse(controller.toggleMode(canUseAsk: false))
        XCTAssertEqual(controller.mode, .search)
    }

    func testOpenHonorsDefaultModeAndExplicitShortcutOverrides() {
        let controller = OrbitCommandPaletteController()

        // ⌘K / ⌘T (`mode: nil`) respects the persisted default mode when Ask is available.
        controller.open(mode: nil, canUseAsk: true, defaultMode: .ask, opensInNewTab: true)
        XCTAssertEqual(controller.mode, .ask)
        XCTAssertTrue(controller.opensInNewTab)

        // Private / locked windows fall back cleanly to `.search`.
        controller.open(mode: nil, canUseAsk: false, defaultMode: .ask)
        XCTAssertEqual(controller.mode, .search)

        // Explicit ⌘L (`mode: .search`) overrides an `.ask` default.
        controller.open(mode: .search, canUseAsk: true, defaultMode: .ask, initialQuery: "apple.com")
        XCTAssertEqual(controller.mode, .search)
        XCTAssertTrue(controller.selectAllOnFocus)

        // Explicit Ask (`mode: .ask`) overrides a `.search` default.
        controller.open(mode: .ask, canUseAsk: true, defaultMode: .search)
        XCTAssertEqual(controller.mode, .ask)
    }

    func testInlineURLAutocompletionFromRecentHistoryAndTabs() {
        let history = [
            "https://www.reddit.com/r/swift",
            "https://github.com/0xCUB3/ohm",
            "https://news.ycombinator.com/",
        ]

        // Strips www. and auto-completes recently visited host on 2+ characters.
        let reddit = OrbitPaletteCompletionHelper.inlineCompletion(for: "red", historyURLs: history, tabURLs: [])
        XCTAssertEqual(reddit?.typed, "red")
        XCTAssertEqual(reddit?.suffix, "dit.com")
        XCTAssertEqual(reddit?.accepted, "https://www.reddit.com")

        // Matches host + path when the user types a slash.
        let repo = OrbitPaletteCompletionHelper.inlineCompletion(
            for: "github.com/0x", historyURLs: history, tabURLs: [])
        XCTAssertEqual(repo?.suffix, "CUB3/ohm")
        XCTAssertEqual(repo?.accepted, "https://github.com/0xCUB3/ohm")

        // Prefers open tabs over older history entries.
        let tabPreferred = OrbitPaletteCompletionHelper.inlineCompletion(
            for: "gi",
            historyURLs: ["https://gist.github.com/test"],
            tabURLs: ["https://github.com/0xCUB3/ohm"]
        )
        XCTAssertEqual(tabPreferred?.suffix, "thub.com")

        // Single characters and multi-word queries do not inline-complete.
        XCTAssertNil(OrbitPaletteCompletionHelper.inlineCompletion(for: "r", historyURLs: history, tabURLs: []))
        XCTAssertNil(OrbitPaletteCompletionHelper.inlineCompletion(for: "red swift", historyURLs: history, tabURLs: []))

        XCTAssertEqual(
            OrbitPaletteCompletionHelper.dedupKey(for: "https://www.Reddit.com/"),
            OrbitPaletteCompletionHelper.dedupKey(for: "https://reddit.com")
        )
    }

    func testHistoryDedupKeyNormalizesRepeatsWhilePreservingDistinctTargets() {
        let canonical = OrbitPaletteCompletionHelper.historyDedupKey(for: "https://www.Reddit.com/")
        XCTAssertEqual(canonical, "reddit.com")
        XCTAssertEqual(OrbitPaletteCompletionHelper.historyDedupKey(for: "https://reddit.com"), canonical)
        XCTAssertEqual(OrbitPaletteCompletionHelper.historyDedupKey(for: "http://www.reddit.com/"), canonical)
        XCTAssertEqual(OrbitPaletteCompletionHelper.historyDedupKey(for: "https://reddit.com/?"), canonical)
        XCTAssertEqual(OrbitPaletteCompletionHelper.historyDedupKey(for: "https://reddit.com/#top"), canonical)

        XCTAssertEqual(
            OrbitPaletteCompletionHelper.historyDedupKey(for: "https://www.reddit.com/r/swift/"),
            OrbitPaletteCompletionHelper.historyDedupKey(for: "https://reddit.com/r/swift#comments")
        )
        XCTAssertEqual(
            OrbitPaletteCompletionHelper.historyDedupKey(for: "https://example.com/search?b=2&a=1"),
            OrbitPaletteCompletionHelper.historyDedupKey(for: "https://example.com/search?a=1&b=2")
        )
        XCTAssertNotEqual(
            OrbitPaletteCompletionHelper.historyDedupKey(for: "https://youtube.com/watch?v=abc"),
            OrbitPaletteCompletionHelper.historyDedupKey(for: "https://youtube.com/watch?v=xyz")
        )
        XCTAssertNotEqual(
            OrbitPaletteCompletionHelper.historyDedupKey(for: "https://localhost:3000/"),
            OrbitPaletteCompletionHelper.historyDedupKey(for: "https://localhost:8080/")
        )
        XCTAssertEqual(
            OrbitPaletteCompletionHelper.historyDedupKey(for: "http://localhost:80/"),
            OrbitPaletteCompletionHelper.historyDedupKey(for: "http://localhost/")
        )
    }

    func testGroupedHistoryDeduplicatesRepeatsPreservesTargetAndSelection() {
        let older = Date(timeIntervalSince1970: 1_000)
        let newer = Date(timeIntervalSince1970: 2_000)
        let redditIcon = Data([0x01, 0x02, 0x03])

        let entries = [
            HistoryEntryState(
                id: UUID(), url: "https://www.reddit.com/", title: "",
                firstVisitedAt: older, lastVisitedAt: newer, visitCount: 3
            ),
            HistoryEntryState(
                id: UUID(), url: "https://reddit.com", title: "Reddit",
                firstVisitedAt: older, lastVisitedAt: older, visitCount: 1
            ),
        ]
        let meta = OrbitPaletteCompletionHelper.historyMetadata(for: entries)
        XCTAssertEqual(meta["reddit.com"]?.lastVisitedAt, newer)
        XCTAssertEqual(meta["reddit.com"]?.title, "Reddit")

        let firstCommit = CommitPalettePick(
            origin: PaletteOrigin(
                windowID: UUID(), spaceID: UUID(), tabID: nil, pageID: nil, surface: .location),
            text: "red",
            target: .paletteAddressTarget(
                PaletteAddressTarget(address: "https://www.reddit.com/r/swift", httpFallback: nil)),
            opening: .here,
            remember: nil
        )
        let items = [
            OrbitPaletteNavigationItem(
                id: "hist-excluded", title: "Top Hit", subtitle: "top.example", symbol: "clock",
                faviconData: nil, kind: .history, action: .openAddress("https://www.top.example/")),
            OrbitPaletteNavigationItem(
                id: "hist-reddit-1", title: "reddit.com", subtitle: "reddit.com", symbol: "clock",
                faviconData: nil, kind: .history, action: .openAddress("https://www.reddit.com/")),
            OrbitPaletteNavigationItem(
                id: "hist-reddit-2", title: "Reddit: Dive into anything", subtitle: "reddit.com", symbol: "clock",
                faviconData: redditIcon, kind: .history, action: .openAddress("https://reddit.com")),
            OrbitPaletteNavigationItem(
                id: "hist-swift-1", title: "r/swift", subtitle: "reddit.com", symbol: "clock",
                faviconData: nil, kind: .history,
                action: .commitPick(firstCommit, fallbackInput: "https://www.reddit.com/r/swift")),
            OrbitPaletteNavigationItem(
                id: "hist-swift-2", title: "r/swift", subtitle: "reddit.com", symbol: "clock",
                faviconData: nil, kind: .history, action: .openAddress("https://reddit.com/r/swift/")),
            OrbitPaletteNavigationItem(
                id: "hist-video-a", title: "Video A", subtitle: "youtube.com", symbol: "clock",
                faviconData: nil, kind: .history, action: .openAddress("https://youtube.com/watch?v=a")),
            OrbitPaletteNavigationItem(
                id: "hist-video-b", title: "Video B", subtitle: "youtube.com", symbol: "clock",
                faviconData: nil, kind: .history, action: .openAddress("https://youtube.com/watch?v=b")),
        ]

        let grouped = OrbitPaletteCompletionHelper.groupedHistoryItems(
            from: items,
            excludedKeys: ["top.example"],
            metadataByKey: meta,
            faviconByHost: ["reddit.com": redditIcon],
            limit: 4
        )

        XCTAssertEqual(
            grouped.map(\.key),
            ["reddit.com", "reddit.com/r/swift", "youtube.com/watch?v=a", "youtube.com/watch?v=b"]
        )
        XCTAssertEqual(grouped[0].id, "hist-url-reddit.com")
        XCTAssertEqual(grouped[0].title, "Reddit: Dive into anything")
        XCTAssertEqual(grouped[0].faviconData, redditIcon)
        XCTAssertEqual(grouped[0].lastVisitedAt, newer)
        XCTAssertEqual(grouped[0].repeatCount, 2)
        XCTAssertEqual(OrbitPaletteCompletionHelper.targetURL(of: grouped[0].action), "https://www.reddit.com/")

        // The winning commitPick action for /r/swift is preserved instead of overwritten by its duplicate.
        guard case .commitPick(let chosen, _) = grouped[1].action else {
            return XCTFail("Expected winning commitPick target to be preserved")
        }
        XCTAssertEqual(chosen.origin.spaceID, firstCommit.origin.spaceID)
        XCTAssertEqual(grouped[1].repeatCount, 2)
        XCTAssertEqual(grouped[1].faviconData, redditIcon)

        // Selection by grouped ID remains intact when duplicates reorder on a later ranking pass.
        let initialRows = grouped.map {
            OrbitOmniboxRow(id: $0.id, title: $0.title, symbol: "clock", action: .navigation($0.action))
        }
        let selectedID = OrbitOmniboxRow.moveSelection(nil, by: 1, in: initialRows)
        XCTAssertEqual(selectedID, "hist-url-reddit.com/r/swift")

        let reordered = OrbitPaletteCompletionHelper.groupedHistoryItems(
            from: [items[4], items[3], items[2], items[1], items[5], items[6]],
            excludedKeys: ["top.example"],
            metadataByKey: meta,
            faviconByHost: ["reddit.com": redditIcon],
            limit: 4
        ).map {
            OrbitOmniboxRow(id: $0.id, title: $0.title, symbol: "clock", action: .navigation($0.action))
        }
        XCTAssertEqual(OrbitOmniboxRow.resolvedSelectedID(selectedID, in: reordered), "hist-url-reddit.com/r/swift")
    }

    func testReturnCannotUseResultsFromAPrefixWhileTheAddressIsStillRanking() async throws {
        let space = SpaceState.Seed(
            name: "Main", symbol: "circle", accent: .indigo, folders: [], tabs: [.startPage()]
        )
        let browser = BrowserStore.hostingPages(SessionState.Seed(spaces: [space]))
        let engine = OrbitPaletteSearchEngine()
        func rank(_ text: String) {
            engine.queryLocation(
                text: text, windowID: browser.windowID, spaceID: space.id,
                tabID: browser.shownTab?.id, pageID: nil, core: browser.core,
                allowsCompletion: true, allowsRemoteSuggestions: false
            )
        }

        rank("ht")
        try await waitUntil("the prefix to have a search result") { !engine.rows(for: "ht").isEmpty }
        let address = "https://example.com"
        XCTAssertTrue(engine.rows(for: address).isEmpty)
        var origin = PaletteOrigin(
            windowID: browser.windowID, spaceID: space.id, tabID: browser.shownTab?.id,
            pageID: nil, surface: .location)
        rank(address)
        XCTAssertFalse(engine.displayRows(for: address, origin: origin).isEmpty)
        XCTAssertTrue(engine.displayRows(for: "different", origin: origin).isEmpty)
        origin.spaceID = UUID()
        XCTAssertTrue(engine.displayRows(for: address, origin: origin).isEmpty)
        XCTAssertTrue(engine.rows(for: address).isEmpty)
        try await waitUntil("the full address to be ranked") { !engine.rows(for: address).isEmpty }
        XCTAssertTrue(engine.rows(for: "ht").isEmpty)
    }

    func testRemoteSuggestionsOnlyReceiveShortSearchText() {
        XCTAssertTrue(OrbitCommandPaletteController.allowsSuggestions("weather boston", isPrivate: false))
        XCTAssertFalse(OrbitCommandPaletteController.allowsSuggestions("weather boston", isPrivate: true))
        for text in ["", "  > open settings", "github.com", "fix this\nbug", String(repeating: "a", count: 81)] {
            XCTAssertFalse(OrbitCommandPaletteController.allowsSuggestions(text, isPrivate: false))
        }
    }

    func testCommandAvailabilityRespectsCoreArchiveAndSplitRules() {
        let startPage = TabState.Seed.startPage()
        let extra = TabState.Seed(title: "Example", url: URL(string: "https://example.com"), placement: .current)
        let space = SpaceState.Seed(
            name: "Main", symbol: "circle", accent: .indigo, folders: [], tabs: [startPage, extra]
        )
        let browser = BrowserStore.hostingPages(SessionState.Seed(spaces: [space]))
        let spaceAccess = BrowserSpaceAccessController(authenticator: PaletteTestAuthenticator())
        browser.attachSpaceAccess(spaceAccess)
        let model = BrowserRootModel(
            browser: browser,
            pages: BrowserPagePool(browser: browser),
            chrome: BrowserChromeState(),
            spaceAccess: spaceAccess,
            windowState: nil,
            startupBehavior: .lastActiveTab,
            persistedSidebarWidth: BrowserChromeLayout.sidebarIdealWidth
        )

        guard let spaceID = browser.shownSpace?.id else {
            return XCTFail("Expected an active space")
        }

        // Start Page selected, empty archive: neither New Split Pane nor Reopen Closed Tab is offered.
        browser.selectTab(startPage.id)
        let initialIDs = Set(
            OrbitPaletteBrowserCommands.matched(
                query: "", allowAllWhenEmpty: true, model: model, activeWebPage: nil
            ).map(\.id)
        )
        XCTAssertFalse(initialIDs.contains("cmd-\(ShortcutCommand.splitWithNextTab.name)"))
        XCTAssertFalse(initialIDs.contains("cmd-\(ShortcutCommand.reopenClosedTab.name)"))

        // Closing a tab archives it; Reopen Closed Tab becomes available.
        XCTAssertTrue(browser.closeTab(extra.id, in: spaceID))
        let afterCloseIDs = Set(
            OrbitPaletteBrowserCommands.matched(
                query: "", allowAllWhenEmpty: true, model: model, activeWebPage: nil
            ).map(\.id)
        )
        XCTAssertTrue(afterCloseIDs.contains("cmd-\(ShortcutCommand.reopenClosedTab.name)"))
    }

    func testPaletteExcludesNonPaletteAndWindowlessCommandsAndClosesTabAfterDismiss() {
        let startPage = TabState.Seed.startPage()
        let activeTab = TabState.Seed(title: "Example", url: URL(string: "https://example.com"), placement: .current)
        let space = SpaceState.Seed(
            name: "Main", symbol: "circle", accent: .indigo, folders: [], tabs: [startPage, activeTab]
        )
        let browser = BrowserStore.hostingPages(SessionState.Seed(spaces: [space]))
        let spaceAccess = BrowserSpaceAccessController(authenticator: PaletteTestAuthenticator())
        browser.attachSpaceAccess(spaceAccess)
        let chrome = BrowserChromeState()
        let model = BrowserRootModel(
            browser: browser,
            pages: BrowserPagePool(browser: browser),
            chrome: chrome,
            spaceAccess: spaceAccess,
            windowState: nil,
            startupBehavior: .lastActiveTab,
            persistedSidebarWidth: BrowserChromeLayout.sidebarIdealWidth
        )

        browser.selectTab(activeTab.id)
        let commands = OrbitPaletteBrowserCommands.matched(
            query: "", allowAllWhenEmpty: true, model: model, activeWebPage: nil, windows: nil
        )
        let ids = Set(commands.map(\.id))

        // Core `offersInPalette == false` commands stay out of the palette.
        for excluded in [
            ShortcutCommand.toggleCommandBar,
            ShortcutCommand.newTab,
            ShortcutCommand.openLocation,
            ShortcutCommand.toggleReaderFocus,
        ] {
            XCTAssertFalse(ids.contains("cmd-\(excluded.name)"))
        }

        // Window-dependent commands stay out when no window service is available.
        for windowCommand in [
            ShortcutCommand.newWindow,
            ShortcutCommand.newBlankWindow,
            ShortcutCommand.newPrivateWindow,
            ShortcutCommand.newQuickWindow,
            ShortcutCommand.openPageInPrivateWindow,
        ] {
            XCTAssertFalse(ids.contains("cmd-\(windowCommand.name)"))
        }

        // Running Close Tab from the palette clears palette mode first so it closes the tab.
        chrome.toggleCommandBar()
        XCTAssertTrue(chrome.isCommandPalettePresented)
        guard let closeTab = commands.first(where: { $0.id == "cmd-\(ShortcutCommand.closeTabOrWindow.name)" }) else {
            return XCTFail("Expected Close Tab command in palette")
        }
        closeTab.action()
        XCTAssertFalse(chrome.isCommandPalettePresented)
        XCTAssertNotEqual(browser.shownTab?.id, activeTab.id)
    }

    func testInlineCompletionAndSelectedIDStayStableAcrossNavigationAndUpdates() {
        let history = ["https://www.reddit.com/r/swift", "https://github.com/0xCUB3/ohm"]
        let completion = OrbitPaletteCompletionHelper.activeCompletion(
            query: "red",
            isSpaceLocked: false,
            mode: .search,
            allowsInlineCompletion: true,
            isCommandQuery: false,
            coreCompletion: nil,
            historyURLs: history,
            tabURLs: []
        )
        XCTAssertEqual(completion?.accepted, "https://www.reddit.com")
        XCTAssertEqual(completion?.suffix, "dit.com")

        let initialRows = [
            OrbitOmniboxRow(
                id: "inline-complete-https://www.reddit.com",
                title: "reddit.com",
                symbol: "globe",
                action: .navigation(.openAddress("https://www.reddit.com"))
            ),
            OrbitOmniboxRow(
                id: "tab-reddit",
                title: "Reddit",
                symbol: "globe",
                action: .navigation(.openAddress("https://www.reddit.com/r/swift"))
            ),
            OrbitOmniboxRow(
                id: "history-github",
                title: "GitHub",
                symbol: "clock",
                action: .navigation(.openAddress("https://github.com/0xCUB3/ohm"))
            ),
        ]

        // Moving down keeps row 0 intact and advances selection by stable ID.
        var selectedID = OrbitOmniboxRow.moveSelection(nil, by: 1, in: initialRows)
        XCTAssertEqual(selectedID, "tab-reddit")

        // Async suggestion inserted above the chosen row does not hijack the selection.
        let updatedRows =
            [initialRows[0]]
            + [
                OrbitOmniboxRow(
                    id: "suggestion-async",
                    title: "reddit swift",
                    symbol: "magnifyingglass",
                    action: .navigation(.openAddress("reddit swift"))
                )
            ]
            + Array(initialRows.dropFirst())
        XCTAssertEqual(OrbitOmniboxRow.resolvedSelectedID(selectedID, in: updatedRows), "tab-reddit")

        // Navigating up from the top wraps cleanly, and removing the selected row falls back to row 0.
        selectedID = OrbitOmniboxRow.moveSelection(initialRows[0].id, by: -1, in: initialRows)
        XCTAssertEqual(selectedID, "history-github")
        XCTAssertEqual(
            OrbitOmniboxRow.resolvedSelectedID("removed-row", in: updatedRows),
            updatedRows.first?.id
        )
    }

    func testAskDraftPreservedAcrossDismissAndClearedOnReset() {
        let controller = OrbitCommandPaletteController()

        // Typing a draft in Ask mode and dismissing (Esc / outside click) preserves it.
        controller.open(mode: .ask, canUseAsk: true, defaultMode: .search)
        controller.query = "compare swift concurrency and actors"
        controller.dismiss()
        XCTAssertEqual(controller.askDraft, "compare swift concurrency and actors")

        // A subsequent ⌘L Search session does not clobber the preserved Ask draft.
        controller.open(mode: .search, canUseAsk: true, defaultMode: .ask, initialQuery: "https://example.com")
        XCTAssertEqual(controller.query, "https://example.com")
        XCTAssertTrue(controller.selectAllOnFocus)
        controller.dismiss()
        XCTAssertEqual(controller.askDraft, "compare swift concurrency and actors")

        // Reopening in Ask mode restores the draft without selecting all text.
        controller.open(mode: .ask, canUseAsk: true, defaultMode: .search)
        XCTAssertEqual(controller.query, "compare swift concurrency and actors")
        XCTAssertFalse(controller.selectAllOnFocus)

        // Toggling empty Search mode into Ask mode also restores the preserved draft.
        controller.dismiss()
        controller.open(mode: .search, canUseAsk: true, defaultMode: .search)
        XCTAssertEqual(controller.query, "")
        XCTAssertTrue(controller.toggleMode(canUseAsk: true))
        XCTAssertEqual(controller.mode, .ask)
        XCTAssertEqual(controller.query, "compare swift concurrency and actors")

        // Submitting clears the draft.
        controller.clearAskDraft()
        XCTAssertEqual(controller.askDraft, "")
        XCTAssertEqual(controller.query, "")
        controller.dismiss()

        controller.open(mode: .ask, canUseAsk: true, defaultMode: .search)
        XCTAssertEqual(controller.query, "")

        // Reopening while already presented in Ask mode preserves live text instead of a stale draft.
        controller.query = "live ask draft"
        controller.open(mode: .ask, canUseAsk: true, defaultMode: .search)
        XCTAssertEqual(controller.query, "live ask draft")
        XCTAssertEqual(controller.askDraft, "live ask draft")

        // Tabbing an Ask draft into Search and resetting for a Space change clears both draft and query.
        XCTAssertTrue(controller.toggleMode(canUseAsk: true))
        XCTAssertEqual(controller.mode, .search)
        XCTAssertEqual(controller.query, "live ask draft")
        controller.resetForSpaceChange()
        XCTAssertEqual(controller.askDraft, "")
        XCTAssertEqual(controller.query, "")
    }

    func testContextualAskReturnRouting() {
        // When a web page is attached: Return -> Side, Option+Return -> full Tab, Command+Return -> Background.
        XCTAssertEqual(OrbitAskDispatchDestination.resolve(modifiers: [], hasAttachedPage: true), .sidebar)
        XCTAssertEqual(OrbitAskDispatchDestination.resolve(modifiers: [.option], hasAttachedPage: true), .fullTab)
        XCTAssertEqual(OrbitAskDispatchDestination.resolve(modifiers: [.command], hasAttachedPage: true), .background)
        XCTAssertEqual(
            OrbitAskDispatchDestination.resolve(modifiers: [.command, .shift], hasAttachedPage: true), .background)

        // Without an attached web page (New Tab / Ask tab): Return and Option+Return both open full Tab cleanly.
        XCTAssertEqual(OrbitAskDispatchDestination.resolve(modifiers: [], hasAttachedPage: false), .fullTab)
        XCTAssertEqual(OrbitAskDispatchDestination.resolve(modifiers: [.option], hasAttachedPage: false), .fullTab)
        XCTAssertEqual(OrbitAskDispatchDestination.resolve(modifiers: [.command], hasAttachedPage: false), .background)
    }

    func testSteppingBetweenMacsPassesOverOfflineOnes() {
        let studio = UUID()
        let mini = UUID()
        func next(_ id: UUID?, _ step: Int, studioOnline: Bool = true, miniOnline: Bool = true) -> String? {
            BrowserAskHost.next(
                from: id, by: step,
                in: [
                    BrowserAskHost(id: nil, name: "Here", symbol: "laptopcomputer", isReachable: true),
                    BrowserAskHost(id: studio, name: "Studio", symbol: "macstudio", isReachable: studioOnline),
                    BrowserAskHost(id: mini, name: "Mini", symbol: "macmini", isReachable: miniOnline),
                ])?.name
        }

        XCTAssertEqual(next(nil, 1), "Studio")
        XCTAssertEqual(next(mini, 1), "Here")
        XCTAssertEqual(next(nil, -1), "Mini")
        XCTAssertEqual(next(nil, 1, studioOnline: false), "Mini")
        XCTAssertEqual(next(mini, -1, studioOnline: false), "Here")
        // A Mac that went offline while chosen can still be left.
        XCTAssertEqual(next(studio, 1, studioOnline: false), "Mini")
        XCTAssertNil(next(nil, 1, studioOnline: false, miniOnline: false))
        XCTAssertNil(BrowserAskHost.next(from: nil, by: 1, in: []))
    }

    func testNavigationItemFilterBlocksLockedSpaceTabsArchivesAndHistory() {
        let openTab = TabState.Seed(
            title: "Open", url: URL(string: "https://shared.example"), placement: .current)
        let lockedTab = TabState.Seed(
            title: "Secret", url: URL(string: "https://vault.example"), placement: .current)
        let archivedTab = TabState.Seed(
            title: "Archived Secret", url: URL(string: "https://archived.example"), placement: .current)

        let openSpace = SpaceState.Seed(
            name: "Work",
            symbol: "briefcase",
            accent: .indigo,
            folders: [],
            tabs: [openTab],
            history: [
                HistoryEntryState(
                    id: UUID(),
                    url: "https://shared.example",
                    title: "Shared",
                    firstVisitedAt: Date(),
                    lastVisitedAt: Date(),
                    visitCount: 1
                )
            ]
        )
        let lockedSpace = SpaceState.Seed(
            name: "Vault",
            symbol: "lock",
            accent: .teal,
            folders: [],
            tabs: [lockedTab],
            archivedTabs: [
                ArchivedTabState.Seed(tab: archivedTab, archivedAt: Date(), reason: .closed)
            ],
            history: [
                HistoryEntryState(
                    id: UUID(),
                    url: "https://vault-only.example",
                    title: "Vault Only",
                    firstVisitedAt: Date(),
                    lastVisitedAt: Date(),
                    visitCount: 1
                ),
                HistoryEntryState(
                    id: UUID(),
                    url: "https://shared.example",
                    title: "Shared",
                    firstVisitedAt: Date(),
                    lastVisitedAt: Date(),
                    visitCount: 2
                ),
            ],
            accessPolicy: .deviceOwnerAuthentication
        )

        let browser = BrowserStore.hostingPages(SessionState.Seed(spaces: [openSpace, lockedSpace]))
        let spaceAccess = BrowserSpaceAccessController(authenticator: PaletteTestAuthenticator())
        browser.attachSpaceAccess(spaceAccess)
        let model = BrowserRootModel(
            browser: browser,
            pages: BrowserPagePool(browser: browser),
            chrome: BrowserChromeState(),
            spaceAccess: spaceAccess,
            windowState: nil,
            startupBehavior: .lastActiveTab,
            persistedSidebarWidth: BrowserChromeLayout.sidebarIdealWidth
        )

        guard let openSpaceID = browser.spaceModels.first(where: { $0.settings.name == "Work" })?.id,
            let lockedSpaceID = browser.spaceModels.first(where: { $0.settings.name == "Vault" })?.id
        else {
            return XCTFail("Expected both spaces")
        }
        browser.selectSpace(openSpaceID)
        XCTAssertTrue(spaceAccess.isLocked(browser.spaceModels.first { $0.id == lockedSpaceID }!))

        let openOrigin = PaletteOrigin(
            windowID: browser.windowID, spaceID: openSpaceID, tabID: openTab.id, pageID: nil, surface: .location)
        let lockedOrigin = PaletteOrigin(
            windowID: browser.windowID, spaceID: lockedSpaceID, tabID: lockedTab.id, pageID: nil, surface: .location)

        let lockedTabItem = OrbitPaletteNavigationItem(
            id: "tab-locked", title: "Secret", subtitle: "vault.example", symbol: "globe",
            faviconData: nil, kind: .tab, action: .switchToTab(lockedTab.id))
        XCTAssertFalse(OrbitCommandPaletteOverlay.isNavigationItemAllowed(lockedTabItem, in: model))

        let archivedCommit = CommitPalettePick(
            origin: openOrigin,
            text: "archived",
            target: .paletteArchiveTarget(PaletteArchiveTarget(tabID: archivedTab.id)),
            opening: .here,
            remember: nil)
        let lockedArchiveItem = OrbitPaletteNavigationItem(
            id: "archive-locked", title: "Archived Secret", subtitle: "archived.example", symbol: "archivebox",
            faviconData: nil, kind: .archivedTab, action: .commitDirect(archivedCommit))
        XCTAssertFalse(OrbitCommandPaletteOverlay.isNavigationItemAllowed(lockedArchiveItem, in: model))

        let lockedHistoryCommit = CommitPalettePick(
            origin: openOrigin,
            text: "vault",
            target: .paletteAddressTarget(
                PaletteAddressTarget(address: "https://vault-only.example", httpFallback: nil)),
            opening: .here,
            remember: nil)
        let lockedHistoryItem = OrbitPaletteNavigationItem(
            id: "history-locked", title: "Vault Only", subtitle: "vault-only.example", symbol: "clock",
            faviconData: nil, kind: .history,
            action: .commitPick(lockedHistoryCommit, fallbackInput: "https://vault-only.example"))
        XCTAssertFalse(OrbitCommandPaletteOverlay.isNavigationItemAllowed(lockedHistoryItem, in: model))

        let sharedHistoryCommit = CommitPalettePick(
            origin: openOrigin,
            text: "shared",
            target: .paletteAddressTarget(PaletteAddressTarget(address: "https://shared.example", httpFallback: nil)),
            opening: .here,
            remember: nil)
        let sharedHistoryItem = OrbitPaletteNavigationItem(
            id: "history-shared", title: "Shared", subtitle: "shared.example", symbol: "clock",
            faviconData: nil, kind: .history,
            action: .commitPick(sharedHistoryCommit, fallbackInput: "https://shared.example"))
        XCTAssertTrue(OrbitCommandPaletteOverlay.isNavigationItemAllowed(sharedHistoryItem, in: model))

        let staleOriginItem = OrbitPaletteNavigationItem(
            id: "stale-origin", title: "Shared", subtitle: "shared.example", symbol: "clock",
            faviconData: nil, kind: .history,
            action: .commitPick(
                CommitPalettePick(
                    origin: lockedOrigin,
                    text: "shared",
                    target: .paletteAddressTarget(
                        PaletteAddressTarget(address: "https://shared.example", httpFallback: nil)),
                    opening: .here,
                    remember: nil),
                fallbackInput: "https://shared.example"))
        XCTAssertFalse(OrbitCommandPaletteOverlay.isNavigationItemAllowed(staleOriginItem, in: model))

        let lockedSpaceSwitch = OrbitPaletteNavigationItem(
            id: "space-locked", title: "Vault", subtitle: "Space", symbol: "square.stack",
            faviconData: nil, kind: .space,
            action: .switchToSpace(
                lockedSpaceID,
                CommitPalettePick(
                    origin: openOrigin,
                    text: "vault",
                    target: .paletteSpaceTarget(PaletteSpaceTarget(spaceID: lockedSpaceID)),
                    opening: .here,
                    remember: nil)))
        XCTAssertFalse(OrbitCommandPaletteOverlay.isNavigationItemAllowed(lockedSpaceSwitch, in: model))
    }

    func testSubSpaceAllowsGroupHistoryAndSharedPinsWhileBlockingLockedSpace() throws {
        let joinedAt = Date(timeIntervalSince1970: 1_000)
        let sharedPin = TabState.Seed(
            title: "Shared Pin", url: URL(string: "https://pin.example"), placement: .pinned)
        let primaryNormalTab = TabState.Seed(
            title: "Primary Only", url: URL(string: "https://primary.example"), placement: .current)
        let subSpaceTab = TabState.Seed(
            title: "Sub-Space Tab", url: URL(string: "https://subspace.example"), placement: .current)
        let lockedTab = TabState.Seed(
            title: "Secret", url: URL(string: "https://vault.example"), placement: .current)

        let primarySeed = SpaceState.Seed(
            name: "Work",
            symbol: "briefcase",
            accent: .indigo,
            folders: [],
            tabs: [sharedPin, primaryNormalTab],
            history: [
                HistoryEntryState(
                    id: UUID(),
                    url: "https://group-visit.example",
                    title: "Group Visit",
                    firstVisitedAt: joinedAt,
                    lastVisitedAt: joinedAt,
                    visitCount: 1
                )
            ]
        )
        var subSpaceSeed = SpaceState.Seed(
            name: "Client",
            symbol: "folder",
            accent: .indigo,
            folders: [],
            tabs: [subSpaceTab]
        )
        subSpaceSeed.membership = SpaceMembership(
            primaryID: primarySeed.id, sharedProfileID: primarySeed.ownProfileID, modifiedAt: joinedAt)
        let lockedSeed = SpaceState.Seed(
            name: "Vault",
            symbol: "lock",
            accent: .teal,
            folders: [],
            tabs: [lockedTab],
            history: [
                HistoryEntryState(
                    id: UUID(),
                    url: "https://vault-only.example",
                    title: "Vault Only",
                    firstVisitedAt: joinedAt,
                    lastVisitedAt: joinedAt,
                    visitCount: 1
                )
            ],
            accessPolicy: .deviceOwnerAuthentication
        )

        let browser = BrowserStore.hostingPages(SessionState.Seed(spaces: [primarySeed, subSpaceSeed, lockedSeed]))
        let spaceAccess = BrowserSpaceAccessController(authenticator: PaletteTestAuthenticator())
        browser.attachSpaceAccess(spaceAccess)
        let model = BrowserRootModel(
            browser: browser,
            pages: BrowserPagePool(browser: browser),
            chrome: BrowserChromeState(),
            spaceAccess: spaceAccess,
            windowState: nil,
            startupBehavior: .lastActiveTab,
            persistedSidebarWidth: BrowserChromeLayout.sidebarIdealWidth
        )

        let primaryModel = try XCTUnwrap(browser.spaceModel(primarySeed.id))
        let subSpaceModel = try XCTUnwrap(browser.spaceModel(subSpaceSeed.id))
        let lockedModel = try XCTUnwrap(browser.spaceModel(lockedSeed.id))
        browser.selectSpace(subSpaceModel.id)
        XCTAssertTrue(spaceAccess.isLocked(lockedModel))

        let origin = PaletteOrigin(
            windowID: browser.windowID, spaceID: subSpaceModel.id, tabID: subSpaceTab.id, pageID: nil,
            surface: .location)
        let groupHistoryItem = OrbitPaletteNavigationItem(
            id: "history-group", title: "Group Visit", subtitle: "group-visit.example", symbol: "clock",
            faviconData: nil, kind: .history,
            action: .commitPick(
                CommitPalettePick(
                    origin: origin,
                    text: "group",
                    target: .paletteAddressTarget(
                        PaletteAddressTarget(address: "https://group-visit.example", httpFallback: nil)),
                    opening: .here,
                    remember: nil),
                fallbackInput: "https://group-visit.example"))
        let sharedPinSwitch = OrbitPaletteNavigationItem(
            id: "pin-switch", title: "Shared Pin", subtitle: "pin.example", symbol: "pin",
            faviconData: nil, kind: .tab, action: .switchToTab(sharedPin.id))
        let sharedPinTarget = OrbitPaletteNavigationItem(
            id: "pin-target", title: "Shared Pin", subtitle: "pin.example", symbol: "pin",
            faviconData: nil, kind: .tab,
            action: .commitDirect(
                CommitPalettePick(
                    origin: origin,
                    text: "pin",
                    target: .paletteTabTarget(PaletteTabTarget(tabID: sharedPin.id)),
                    opening: .here,
                    remember: nil)))
        let primaryNormalTabSwitch = OrbitPaletteNavigationItem(
            id: "primary-tab", title: "Primary Only", subtitle: "primary.example", symbol: "globe",
            faviconData: nil, kind: .tab, action: .switchToTab(primaryNormalTab.id))
        let lockedTabItem = OrbitPaletteNavigationItem(
            id: "tab-locked", title: "Secret", subtitle: "vault.example", symbol: "globe",
            faviconData: nil, kind: .tab, action: .switchToTab(lockedTab.id))
        let lockedHistoryItem = OrbitPaletteNavigationItem(
            id: "history-locked", title: "Vault Only", subtitle: "vault-only.example", symbol: "clock",
            faviconData: nil, kind: .history,
            action: .commitPick(
                CommitPalettePick(
                    origin: origin,
                    text: "vault",
                    target: .paletteAddressTarget(
                        PaletteAddressTarget(address: "https://vault-only.example", httpFallback: nil)),
                    opening: .here,
                    remember: nil),
                fallbackInput: "https://vault-only.example"))

        XCTAssertTrue(OrbitCommandPaletteOverlay.isNavigationItemAllowed(groupHistoryItem, in: model))
        XCTAssertTrue(OrbitCommandPaletteOverlay.isNavigationItemAllowed(sharedPinSwitch, in: model))
        XCTAssertTrue(OrbitCommandPaletteOverlay.isNavigationItemAllowed(sharedPinTarget, in: model))
        XCTAssertFalse(OrbitCommandPaletteOverlay.isNavigationItemAllowed(lockedTabItem, in: model))
        XCTAssertFalse(OrbitCommandPaletteOverlay.isNavigationItemAllowed(lockedHistoryItem, in: model))

        let perSpaceLocked: (SpaceModel) -> Bool = { $0.id == primaryModel.id || $0.id == lockedModel.id }
        XCTAssertTrue(
            groupHistoryItem.isAllowed(
                spaces: browser.spaceModels, shownSpace: subSpaceModel, isSpaceLocked: perSpaceLocked))
        XCTAssertTrue(
            sharedPinSwitch.isAllowed(
                spaces: browser.spaceModels, shownSpace: subSpaceModel, isSpaceLocked: perSpaceLocked))
        XCTAssertTrue(
            sharedPinTarget.isAllowed(
                spaces: browser.spaceModels, shownSpace: subSpaceModel, isSpaceLocked: perSpaceLocked))
        XCTAssertFalse(
            primaryNormalTabSwitch.isAllowed(
                spaces: browser.spaceModels, shownSpace: subSpaceModel, isSpaceLocked: perSpaceLocked))
        XCTAssertFalse(
            lockedTabItem.isAllowed(
                spaces: browser.spaceModels, shownSpace: subSpaceModel, isSpaceLocked: perSpaceLocked))
        XCTAssertFalse(
            lockedHistoryItem.isAllowed(
                spaces: browser.spaceModels, shownSpace: subSpaceModel, isSpaceLocked: perSpaceLocked))
    }
}

@MainActor
private final class PaletteTestAuthenticator: BrowserDeviceAuthenticating {
    func authenticate(reason: String) async throws -> Bool { true }
}
