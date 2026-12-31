import SwiftUI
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

        // Strips www. and auto-completes recently visited host.
        let index = OrbitPaletteCompletionHelper.AddressIndex(history)
        let reddit = index.completion(for: "red")
        XCTAssertEqual(reddit?.typed, "red")
        XCTAssertEqual(reddit?.suffix, "dit.com")
        XCTAssertEqual(reddit?.accepted, "https://www.reddit.com")

        // Matches host + path when the user types a slash.
        let repo = index.completion(for: "github.com/0x")
        XCTAssertEqual(repo?.suffix, "CUB3/ohm")
        XCTAssertEqual(repo?.accepted, "https://github.com/0xCUB3/ohm")

        // One letter is enough, as in Safari. Nothing and several words complete nothing.
        XCTAssertEqual(index.completion(for: "r")?.suffix, "eddit.com")
        XCTAssertNil(index.completion(for: ""))
        XCTAssertNil(index.completion(for: "red swift"))
    }

    /// What was prepared for typing never outlives a visit, a tab's move to another page, a Space switch or a lock.
    func testKnownCompletionFollowsTabsHistoryAndTheSpacesLock() async throws {
        let tab = TabState.Seed(title: "Repo", url: URL(string: "https://github.com/ohm"), placement: .current)
        let work = SpaceState.Seed(
            name: "Work", symbol: "briefcase", accent: .indigo, folders: [], tabs: [tab],
            history: [visit("https://gist.example/a"), visit("https://reddit.com/r/swift")])
        let vault = SpaceState.Seed(
            name: "Vault", symbol: "lock", accent: .teal, folders: [], tabs: [.startPage()],
            history: [visit("https://vault.example")], accessPolicy: .deviceOwnerAuthentication)
        let model = makeModel([work, vault])
        let browser = model.browser
        let engine = OrbitPaletteSearchEngine()
        func completed(_ text: String, in id: UUID) throws -> String? {
            let space = try XCTUnwrap(browser.spaceModel(id))
            return engine.knownCompletion(for: text, in: space, access: model.spaceAccess).map { $0.typed + $0.suffix }
        }

        // An open tab comes before the history.
        XCTAssertEqual(try completed("g", in: work.id), "github.com")
        XCTAssertEqual(try completed("r", in: work.id), "reddit.com")

        XCTAssertTrue(browser.removeHistoryAddress("https://reddit.com/r/swift", in: work.id))
        XCTAssertNil(try completed("r", in: work.id))
        XCTAssertTrue(browser.closeTab(tab.id, in: work.id))
        XCTAssertEqual(try completed("g", in: work.id), "gist.example")

        XCTAssertNil(try completed("v", in: vault.id))
        let vaultSpace = try XCTUnwrap(browser.spaceModel(vault.id))
        let unlocked = await model.spaceAccess.unlock(vaultSpace)
        XCTAssertTrue(unlocked)
        XCTAssertEqual(try completed("v", in: vault.id), "vault.example")
        XCTAssertNil(try completed("v", in: work.id))
        XCTAssertEqual(try completed("v", in: vault.id), "vault.example")
        model.spaceAccess.lock(vault.id)
        XCTAssertNil(try completed("v", in: vault.id))
    }

    /// Any insertion may complete, even one letter typed over a whole address, and nothing that takes text away does.
    func testTheFieldTellsDeletionsFromInsertions() throws {
        final class Edits {
            var text = "https://example.com/page"
            var areDeletions: [Bool] = []
            var tabsAtEnd: [Bool] = []
            var emptyDeletions = 0
        }
        let edits = Edits()
        let coordinator = OrbitPaletteTextField(
            text: Binding(get: { edits.text }, set: { edits.text = $0 }), placeholder: "", inlineSuffix: "",
            focusRevision: 0, selectAllOnFocus: true, onMoveUp: {}, onMoveDown: {}, onOptionMove: { _ in false },
            onReturn: { _ in }, onPasteAndGo: nil, onEscape: {},
            onTab: {
                edits.tabsAtEnd.append($0)
                return true
            },
            onDeleteWhenEmpty: {
                edits.emptyDeletions += 1
                return true
            }, onAcceptInlineCompletion: {},
            onEdit: { edits.areDeletions.append($0) }, onFieldChange: { _ in }, onModifiersChange: { _ in },
            fontSize: 13
        ).makeCoordinator()
        let field = OrbitPaletteTextField.FocusablePaletteTextField(string: edits.text)
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        field.delegate = coordinator
        coordinator.field = field
        field.onDidFocus = { [weak coordinator] in coordinator?.handleFocusGained() }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(field)
        field.requestFocus(selectAll: true)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        func isDeletion(_ edit: () -> Void) -> [Bool] {
            edits.areDeletions = []
            edit()
            return edits.areDeletions
        }
        func type(_ text: String) { editor.insertText(text, replacementRange: editor.selectedRange()) }

        XCTAssertEqual(isDeletion { type("g") }, [false])
        XCTAssertEqual(edits.text, "g")
        XCTAssertEqual(isDeletion { type("ithub") }, [false])
        for command in [
            #selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteWordBackward(_:)),
        ] {
            XCTAssertEqual(isDeletion { editor.doCommand(by: command) }, [true])
        }
        XCTAssertEqual(edits.text, "")
        // A delete with nothing left to take away says nothing of the letter typed after it.
        XCTAssertEqual(edits.emptyDeletions, 0)
        XCTAssertEqual(isDeletion { editor.doCommand(by: #selector(NSResponder.deleteBackward(_:))) }, [])
        XCTAssertEqual(edits.emptyDeletions, 1)
        XCTAssertEqual(isDeletion { type("go") }, [false])
        XCTAssertEqual(isDeletion { editor.doCommand(by: #selector(NSResponder.deleteToBeginningOfLine(_:))) }, [true])

        // The Edit menu takes text away too, by its keys or by a click.
        type("news")
        editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        editor.setSelectedRange(NSRange(location: 2, length: 2))
        editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        XCTAssertEqual(edits.tabsAtEnd, [true, false])
        let menu = NSMenu()
        menu.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "").target = editor
        XCTAssertEqual(isDeletion { menu.performActionForItem(at: 0) }, [true])
        XCTAssertEqual(edits.text, "ne")
        XCTAssertEqual(isDeletion { type("w") }, [false])
        coordinator.stopMonitor()
    }

    func testTextPastedOnSeveralLinesGoesInOnOneAndUndoes() throws {
        let field = OrbitPaletteTextField.FocusablePaletteTextField(string: "go")
        field.usesSingleLineMode = true
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(field)
        field.requestFocus(selectAll: true)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        let undoManager = try XCTUnwrap(editor.undoManager)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        for (copied, pasted) in [
            ("https://example.com/a/long\r\n  path?q=1\n&r=2\n", "https://example.com/a/longpath?q=1&r=2"),
            ("https://example.com/docs/\nindex.html", "https://example.com/docs/index.html"),
            ("https://example.com/docs\n/index.html", "https://example.com/docs/index.html"),
            ("https://example.com/search?site=\ntwo.example", "https://example.com/search?site=two.example"),
            ("example.com/docs\n/guide", "example.com/docs/guide"),
            ("https://example.com\n", "https://example.com"),
            ("\nbest pizza\n\n  near me\n", "best pizza near me"),
            ("https://one.example\nhttps://two.example", "https://one.example https://two.example"),
            ("https://one.example\ntwo.example", "https://one.example two.example"),
            ("https://one.example/a\ntwo.example/b", "https://one.example/a two.example/b"),
            ("https://one.example/a/\ntwo.example/b", "https://one.example/a/ two.example/b"),
            ("one.example\ntwo.example", "one.example two.example"),
            ("example.com\nis down today", "example.com is down today"),
            (" two  words ", " two  words "),
        ] {
            pasteboard.clearContents()
            pasteboard.setString(copied, forType: .string)
            editor.selectAll(nil)
            undoManager.beginUndoGrouping()
            XCTAssertTrue(editor.readSelection(from: pasteboard))
            undoManager.endUndoGrouping()
            XCTAssertEqual(editor.string, pasted)
            undoManager.undo()
            XCTAssertEqual(editor.string, "go")
        }
    }

    func testTopHitExcludesOnlyItsOwnTabFromOpenTabs() throws {
        let page = TabState.Seed(title: "WebKit", url: URL(string: "https://webkit.org/"), placement: .current)
        let space = SpaceState.Seed(name: "Work", symbol: "briefcase", accent: .indigo, folders: [], tabs: [page])
        let model = makeModel([space])
        let current = try XCTUnwrap(model.browser.shownTab)
        let tab = item(.tab, .switchToTab(current.id))
        let other = item(.tab, .switchToTab(UUID()))
        let completion = OrbitPaletteCompletionHelper.AddressIndex(["https://webkit.org/"]).completion(for: "w")
        let below = OrbitCommandPaletteOverlay.itemsBelowTopHit(
            [tab, other], hit: nil, completion: completion, currentTab: current)
        XCTAssertEqual(below.map(\.id), [other.id])
        let pinned = item(.pinnedTab, .switchToTab(current.id))
        let ranked = OrbitCommandPaletteOverlay.itemsBelowTopHit(
            [pinned, tab, other], hit: pinned, completion: nil, currentTab: current)
        XCTAssertEqual(ranked.map(\.id), [other.id])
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

        let firstCommit = pick(
            PaletteOrigin(windowID: UUID(), spaceID: UUID(), tabID: nil, pageID: nil, surface: .location),
            .paletteAddressTarget(PaletteAddressTarget(address: "https://www.reddit.com/r/swift", httpFallback: nil)))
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
        XCTAssertEqual(OrbitPaletteCompletionHelper.targetURL(of: grouped[0].action), "https://www.reddit.com/")

        // The winning commitPick action for /r/swift is preserved instead of overwritten by its duplicate.
        guard case .commitPick(let chosen, _) = grouped[1].action else {
            return XCTFail("Expected winning commitPick target to be preserved")
        }
        XCTAssertEqual(chosen.origin.spaceID, firstCommit.origin.spaceID)
        XCTAssertEqual(grouped[1].faviconData, redditIcon)

        // A row keeps its ID, and so its selection, when its repeats rank in another order.
        let reordered = OrbitPaletteCompletionHelper.groupedHistoryItems(
            from: [items[4], items[3], items[2], items[1], items[5], items[6]],
            excludedKeys: ["top.example"],
            metadataByKey: meta,
            faviconByHost: ["reddit.com": redditIcon],
            limit: 4
        )
        XCTAssertEqual(Set(reordered.map(\.id)), Set(grouped.map(\.id)))
    }

    func testReturnCannotUseResultsFromAPrefixWhileTheAddressIsStillRanking() async throws {
        let space = SpaceState.Seed(
            name: "Main", symbol: "circle", accent: .indigo, folders: [], tabs: [.startPage()]
        )
        let browser = BrowserStore.hostingPages(SessionState.Seed(spaces: [space]))
        let engine = OrbitPaletteSearchEngine()
        var origin = PaletteOrigin(
            windowID: browser.windowID, spaceID: space.id, tabID: browser.shownTab?.id,
            pageID: nil, surface: .location)
        func rank(_ text: String) {
            engine.query(
                text: text, origin: origin, core: browser.core, allowsCompletion: true,
                allowsRemoteSuggestions: false)
        }

        rank("ht")
        try await waitUntil("the prefix to have a search result") { !engine.rows(for: "ht").isEmpty }
        let address = "https://example.com"
        XCTAssertTrue(engine.rows(for: address).isEmpty)
        rank(address)
        XCTAssertFalse(engine.displayRows(for: address, origin: origin).isEmpty)
        XCTAssertTrue(engine.displayRows(for: "different", origin: origin).isEmpty)
        // A row kept on screen from the prefix names nothing to run, and nor does one from another origin.
        let favicons = browser.core.state.favicons
        let kept = try XCTUnwrap(engine.displayRows(for: address, origin: origin).first).id
        XCTAssertNotNil(engine.item(kept, for: "ht", origin: origin, favicons: favicons, includeFolders: true))
        XCTAssertNil(engine.item(kept, for: address, origin: origin, favicons: favicons, includeFolders: true))
        origin.spaceID = UUID()
        XCTAssertNil(engine.item(kept, for: "ht", origin: origin, favicons: favicons, includeFolders: true))
        XCTAssertTrue(engine.displayRows(for: address, origin: origin).isEmpty)
        XCTAssertTrue(engine.rows(for: address).isEmpty)
        try await waitUntil("the full address to be ranked") { !engine.rows(for: address).isEmpty }
        XCTAssertTrue(engine.rows(for: "ht").isEmpty)
    }

    /// A key acts on the text as it is now, so a fast Tab enters the site named and a fast Return searches it.
    func testTabAndReturnSearchANamedSiteBeforeItsResultsAreRanked() throws {
        let space = SpaceState.Seed(name: "Main", symbol: "circle", accent: .indigo, folders: [], tabs: [.startPage()])
        let browser = BrowserStore.hostingPages(SessionState.Seed(spaces: [space]))
        let origin = PaletteOrigin(
            windowID: browser.windowID, spaceID: space.id, tabID: browser.shownTab?.id, pageID: nil, surface: .location)
        let controller = OrbitCommandPaletteController()
        let engine = controller.searchEngine
        func type(_ text: String) -> SearchProvider? {
            controller.query = text
            engine.query(
                text: text, origin: origin, core: browser.core, allowsCompletion: true, allowsRemoteSuggestions: false,
                now: true)
            return controller.offeredSite(completing: false)
        }

        controller.open(mode: .search)
        XCTAssertNil(type("yout"))
        controller.enterSite(try XCTUnwrap(type("youtube")))
        XCTAssertEqual(controller.query, "")
        XCTAssertTrue(engine.rows(for: "youtube").isEmpty)
        XCTAssertNil(type("lofi"))
        XCTAssertEqual(
            engine.rows(for: "lofi").first?.row.address, "https://www.youtube.com/results?search_query=lofi")

        // Tab in a site asks what was typed there, or the word that named it when nothing was.
        XCTAssertTrue(controller.toggleMode(canUseAsk: true))
        XCTAssertNil(controller.site)
        XCTAssertEqual(controller.query, "lofi")
        controller.open(mode: .search)
        controller.enterSite(try XCTUnwrap(type("youtube")))
        XCTAssertTrue(controller.toggleMode(canUseAsk: true))
        XCTAssertEqual(controller.mode, .ask)
        XCTAssertEqual(controller.query, "youtube")

        controller.open(mode: .search)
        controller.enterSite(try XCTUnwrap(type("youtube")))
        XCTAssertTrue(controller.leaveSite())
        XCTAssertEqual(controller.query, "youtube")
        XCTAssertFalse(controller.leaveSite())

        XCTAssertNil(type("youtube keeps buffering"))
        XCTAssertTrue(controller.toggleMode(canUseAsk: true))
        XCTAssertEqual(controller.query, "youtube keeps buffering")
    }

    /// A site searches the text in the field now or nothing, and never hands its query to the default search.
    func testASiteSearchFollowsTheLiveTextAndNeverReachesTheDefaultSearch() throws {
        let space = SpaceState.Seed(name: "Main", symbol: "circle", accent: .indigo, folders: [], tabs: [.startPage()])
        let model = makeModel([space])
        let core = model.browser.core
        let controller = OrbitCommandPaletteController()
        let palette = OrbitCommandPaletteOverlay(
            model: model, controller: controller, onOpenInTab: { _ in }, onOpenInDrawer: { _ in }, onToggleSidebar: {},
            onOpenSettings: { _ in })
        func rank(_ text: String) {
            controller.query = text
            controller.searchEngine.query(
                text: text,
                origin: PaletteOrigin(
                    windowID: model.browser.windowID, spaceID: space.id, tabID: model.browser.shownTab?.id, pageID: nil,
                    surface: .location), core: core, allowsCompletion: true, allowsRemoteSuggestions: false, now: true)
        }
        controller.open(mode: .search)

        // The offer for "youtube" is still on screen when more is typed.
        rank("youtube")
        controller.query = "youtube cats"
        XCTAssertFalse(palette.enterOfferedSite())
        XCTAssertEqual(controller.query, "youtube cats")

        // The word comes back without a completion, which the emptied field could not show.
        rank("youtube")
        controller.allowsInlineCompletion = true
        XCTAssertTrue(palette.enterOfferedSite())
        XCTAssertTrue(controller.leaveSite())
        XCTAssertFalse(controller.allowsInlineCompletion)

        rank("youtube")
        XCTAssertTrue(palette.enterOfferedSite())
        try core.send(SetSearchProviderEnabled(provider: .youTube, isEnabled: false))
        controller.query = "lofi"
        let tabs = model.browser.shownSpace?.tabs.models.map(\.url)
        palette.handleReturn(modifiers: [])
        XCTAssertTrue(controller.isPresented)
        XCTAssertEqual(controller.query, "lofi")
        XCTAssertEqual(model.browser.shownSpace?.tabs.models.map(\.url), tabs)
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
        let model = makeModel([space])
        let browser = model.browser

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
        let model = makeModel([space])
        let browser = model.browser
        let chrome = model.chrome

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
            ShortcutCommand.newQuickWindow,
            ShortcutCommand.newPrivateWindow,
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

    func testCommandsAreFoundByTheirSeparateWords() {
        func command(_ title: String, _ keywords: [String] = []) -> OrbitPaletteBrowserCommand {
            OrbitPaletteBrowserCommand(id: title, title: title, symbol: "circle", keywords: keywords, action: {})
        }
        let reload = command("Reload in Chromium", ["compatibility engine"])
        XCTAssertEqual(reload.match(for: "reload chromium"), .opensTitle)
        XCTAssertEqual(reload.match(for: "chromium reload"), .inTitle)
        XCTAssertEqual(reload.match(for: "reload compatibility"), .inKeywords)
        XCTAssertNil(reload.match(for: "reload firefox"))
        XCTAssertNil(reload.match(for: " > "))

        // Two letters begin a word; more may lie inside one.
        XCTAssertNil(command("Hide Sidebar").match(for: "ba"))
        XCTAssertEqual(command("Hide Sidebar").match(for: "bar"), .inTitle)

        let page = TabState.Seed(title: "Example", url: URL(string: "https://example.com"), placement: .current)
        let space = SpaceState.Seed(name: "Main", symbol: "circle", accent: .indigo, folders: [], tabs: [page])
        let settings = OrbitPaletteBrowserCommands.matched(
            query: "devices preferences", allowAllWhenEmpty: false, model: makeModel([space]), activeWebPage: nil,
            onOpenSettings: { _ in })
        XCTAssertEqual(settings.map(\.id), ["cmd-settings-devices"])
    }

    /// Return runs a command typed in full, but never one that closes or clears what a search can't bring back.
    func testOnlyAHarmlessCommandNamedInFullTakesReturn() throws {
        let page = TabState.Seed(title: "Example", url: URL(string: "https://example.com"), placement: .current)
        let space = SpaceState.Seed(name: "Main", symbol: "circle", accent: .indigo, folders: [], tabs: [page])
        let model = makeModel([space])
        model.browser.selectTab(page.id)
        func topHit(_ query: String) -> String? {
            OrbitPaletteBrowserCommands.matched(
                query: query, allowAllWhenEmpty: false, model: model, activeWebPage: nil, onOpenSettings: { _ in }
            ).first { $0.isTopHit(for: query) }?.id
        }
        XCTAssertEqual(topHit("DUPLICATE tab"), "cmd-\(ShortcutCommand.duplicateTab.name)")
        XCTAssertEqual(topHit("passwords settings"), "cmd-settings-passwords")
        for query in ["duplicate", "duplicate ta", "tab duplicate", "settings"] { XCTAssertNil(topHit(query), query) }

        let commands = OrbitPaletteBrowserCommands.matched(
            query: "", allowAllWhenEmpty: true, model: model, activeWebPage: nil)
        for command in [ShortcutCommand.closeTabOrWindow, .closeWindow, .clearOtherTabs, .clearAllTabs, .archiveTab] {
            let offered = try XCTUnwrap(commands.first { $0.id == "cmd-\(command.name)" }, command.name)
            XCTAssertFalse(offered.isTopHit(for: offered.title), offered.title)
        }
    }

    func testReturnModifiersOpenResultsBesideTheShownTabWhenTheCoreAllowsIt() throws {
        XCTAssertEqual(PaletteOpening.chosen(by: [], opensInNewTab: false), .here)
        XCTAssertEqual(PaletteOpening.chosen(by: [], opensInNewTab: true), .newTab)
        XCTAssertEqual(PaletteOpening.chosen(by: .command, opensInNewTab: false), .newTab)
        XCTAssertEqual(PaletteOpening.chosen(by: [.command, .shift], opensInNewTab: false), .newTab)
        XCTAssertEqual(PaletteOpening.chosen(by: [.shift, .capsLock], opensInNewTab: true), .splitView)
        XCTAssertEqual(PaletteOpening.chosen(by: .option, opensInNewTab: false), .quickWindow)

        let tabs = ["one", "two"].map {
            TabState.Seed(title: $0, url: URL(string: "https://\($0).example"), placement: .current)
        }
        let space = SpaceState.Seed(name: "Main", symbol: "circle", accent: .indigo, folders: [], tabs: tabs)
        let model = makeModel([space])
        let browser = model.browser
        browser.selectTab(tabs[0].id)

        // An open tab joins the one on show.
        XCTAssertTrue(OrbitPaletteNavigationAction.switchToTab(tabs[1].id).execute(in: model, opening: .splitView))
        XCTAssertEqual(browser.shownCards.map(\.id), tabs.map(\.id))

        // An address opens beside them until the split is full, and then in a tab of its own.
        let address = OrbitPaletteNavigationAction.openAddress("https://three.example")
        while browser.shownCards.count < SplitGroupState.maximumMembers {
            let count = browser.shownCards.count
            XCTAssertTrue(address.canOpenInSplit(in: model.browser, access: model.spaceAccess))
            XCTAssertTrue(address.execute(in: model, opening: .splitView))
            guard browser.shownCards.count == count + 1 else { return XCTFail("The split didn't grow") }
        }
        let full = browser.shownCards.map(\.id)
        XCTAssertFalse(address.canOpenInSplit(in: model.browser, access: model.spaceAccess))
        XCTAssertTrue(address.execute(in: model, opening: .splitView))
        XCTAssertEqual(browser.shownCards.count, 1)
        XCTAssertFalse(full.contains(try XCTUnwrap(browser.shownTab?.id)))

        // A Mini Window opens over the window and leaves its tabs alone.
        var request: BrowserQuickWindowRequest?
        model.pages.popupWindowPresenter = { request = $0 }
        let shown = browser.shownTab?.id
        XCTAssertTrue(address.execute(in: model, opening: .quickWindow))
        XCTAssertEqual(request?.url.host(), "three.example")
        XCTAssertEqual(browser.shownTab?.id, shown)
    }

    func testComposerSuggestionsKeepTheirSelectionAcrossUpdates() {
        let rows = ["tab-a", "tab-b", "tab-c"].map {
            OrbitAskSuggestion(id: $0, title: $0, symbol: "globe", action: .attachTab(UUID()))
        }
        let selectedID = OrbitAskSuggestion.moveSelection(nil, by: 1, in: rows)
        XCTAssertEqual(selectedID, "tab-b")

        // A row that arrives above the chosen one doesn't take its place.
        let late = OrbitAskSuggestion(id: "late", title: "Late", symbol: "globe", action: .attachTab(UUID()))
        XCTAssertEqual(OrbitAskSuggestion.resolvedSelectedID(selectedID, in: [late] + rows), "tab-b")

        // Up from the first wraps to the last, and a row that is gone gives way to the first.
        XCTAssertEqual(OrbitAskSuggestion.moveSelection("tab-a", by: -1, in: rows), "tab-c")
        XCTAssertEqual(OrbitAskSuggestion.resolvedSelectedID("gone", in: rows), "tab-a")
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

    func testNavigationItemFilterBlocksLockedSpaceTabsArchivesAndHistory() throws {
        let openTab = TabState.Seed(title: "Open", url: URL(string: "https://shared.example"), placement: .current)
        let lockedTab = TabState.Seed(title: "Secret", url: URL(string: "https://vault.example"), placement: .current)
        let archivedTab = TabState.Seed(
            title: "Archived Secret", url: URL(string: "https://archived.example"), placement: .current)
        let openSpace = SpaceState.Seed(
            name: "Work", symbol: "briefcase", accent: .indigo, folders: [], tabs: [openTab],
            history: [visit("https://shared.example")])
        let lockedSpace = SpaceState.Seed(
            name: "Vault", symbol: "lock", accent: .teal, folders: [], tabs: [lockedTab],
            archivedTabs: [ArchivedTabState.Seed(tab: archivedTab, archivedAt: Date(), reason: .closed)],
            history: [visit("https://vault-only.example"), visit("https://shared.example")],
            accessPolicy: .deviceOwnerAuthentication)
        let model = makeModel([openSpace, lockedSpace])
        model.browser.selectSpace(openSpace.id)
        XCTAssertTrue(model.spaceAccess.isLocked(try XCTUnwrap(model.browser.spaceModel(lockedSpace.id))))

        func origin(_ space: SpaceState.Seed, _ tab: TabState.Seed) -> PaletteOrigin {
            PaletteOrigin(
                windowID: model.browser.windowID, spaceID: space.id, tabID: tab.id, pageID: nil, surface: .location)
        }
        let here = origin(openSpace, openTab)
        XCTAssertTrue(
            paletteAllows(visited("https://shared.example", from: here), in: model)
        )
        let blocked = [
            item(.tab, .switchToTab(lockedTab.id)),
            item(
                .archivedTab,
                .commitDirect(pick(here, .paletteArchiveTarget(PaletteArchiveTarget(tabID: archivedTab.id))))),
            visited("https://vault-only.example", from: here),
            // What was ranked for a Space that locked since goes nowhere, though this one has been there too.
            visited("https://shared.example", from: origin(lockedSpace, lockedTab)),
            item(
                .space,
                .switchToSpace(
                    lockedSpace.id, pick(here, .paletteSpaceTarget(PaletteSpaceTarget(spaceID: lockedSpace.id))))),
        ]
        for item in blocked {
            XCTAssertFalse(paletteAllows(item, in: model), "\(item.kind)")
        }
    }

    func testTypedResultsOfferClosedTabsButNotDeletedOnes() async throws {
        let closed = TabState.Seed(
            title: "Walrus closed", url: URL(string: "https://closed.example"), placement: .current)
        let deleted = TabState.Seed(
            title: "Walrus deleted", url: URL(string: "https://deleted.example"), placement: .current)
        let open = TabState.Seed(title: "Open", url: URL(string: "https://open.example"), placement: .current)
        let space = SpaceState.Seed(
            name: "Main", symbol: "circle", accent: .indigo, folders: [], tabs: [open],
            archivedTabs: [
                ArchivedTabState.Seed(tab: deleted, archivedAt: .now, reason: .deleted),
                ArchivedTabState.Seed(tab: closed, archivedAt: .now.addingTimeInterval(-60), reason: .closed),
            ])
        let model = makeModel([space])
        let browser = model.browser
        let origin = PaletteOrigin(
            windowID: browser.windowID, spaceID: space.id, tabID: browser.shownTab?.id, pageID: nil, surface: .location)
        let engine = OrbitPaletteSearchEngine()
        engine.query(
            text: "walrus", origin: origin, core: browser.core, allowsCompletion: true, allowsRemoteSuggestions: false)
        try await waitUntil("the closed tabs to be ranked") {
            engine.rows(for: "walrus").contains { $0.row.kind == .archivedTab }
        }

        let offered = OrbitCommandPaletteOverlay.allowedItems(
            engine.rows(for: "walrus").compactMap {
                OrbitPaletteNavigationItem.map($0, favicons: browser.core.state.favicons, includeFolders: true)
            }, in: model)
        XCTAssertEqual(offered.filter { $0.kind == .archivedTab }.map(\.title), ["Walrus closed"])
    }

    func testSubSpaceAllowsGroupHistoryAndSharedPinsWhileBlockingLockedSpace() throws {
        let sharedPin = TabState.Seed(title: "Pin", url: URL(string: "https://pin.example"), placement: .pinned)
        let primaryTab = TabState.Seed(
            title: "Primary Only", url: URL(string: "https://primary.example"), placement: .current)
        let subSpaceTab = TabState.Seed(
            title: "Sub-Space Tab", url: URL(string: "https://subspace.example"), placement: .current)
        let lockedTab = TabState.Seed(title: "Secret", url: URL(string: "https://vault.example"), placement: .current)
        let primary = SpaceState.Seed(
            name: "Work", symbol: "briefcase", accent: .indigo, folders: [], tabs: [sharedPin, primaryTab],
            history: [visit("https://group-visit.example")])
        var subSpace = SpaceState.Seed(
            name: "Client", symbol: "folder", accent: .indigo, folders: [], tabs: [subSpaceTab])
        subSpace.membership = SpaceMembership(
            primaryID: primary.id, sharedProfileID: primary.ownProfileID,
            modifiedAt: Date(timeIntervalSince1970: 1_000))
        let locked = SpaceState.Seed(
            name: "Vault", symbol: "lock", accent: .teal, folders: [], tabs: [lockedTab],
            history: [visit("https://vault-only.example")], accessPolicy: .deviceOwnerAuthentication)

        let model = makeModel([primary, subSpace, locked])
        let browser = model.browser
        browser.selectSpace(subSpace.id)
        XCTAssertTrue(model.spaceAccess.isLocked(try XCTUnwrap(browser.spaceModel(locked.id))))
        let here = PaletteOrigin(
            windowID: browser.windowID, spaceID: subSpace.id, tabID: subSpaceTab.id, pageID: nil, surface: .location)

        // The group's history and pins stay in reach even while the Space they come from is locked itself.
        let shown = try XCTUnwrap(browser.spaceModel(subSpace.id))
        func isAllowed(_ item: OrbitPaletteNavigationItem) -> Bool {
            !OrbitPaletteSpaceAccess(spaces: browser.spaceModels, shownSpace: shown) {
                [primary.id, locked.id].contains($0.id)
            }.allowed([item]).isEmpty
        }
        for item in [
            visited("https://group-visit.example", from: here),
            item(.tab, .switchToTab(sharedPin.id)),
            item(.tab, .commitDirect(pick(here, .paletteTabTarget(PaletteTabTarget(tabID: sharedPin.id))))),
        ] {
            XCTAssertTrue(paletteAllows(item, in: model))
            XCTAssertTrue(isAllowed(item))
        }
        for item in [
            item(.tab, .switchToTab(lockedTab.id)), visited("https://vault-only.example", from: here),
        ] {
            XCTAssertFalse(paletteAllows(item, in: model))
            XCTAssertFalse(isAllowed(item))
        }
        XCTAssertFalse(isAllowed(item(.tab, .switchToTab(primaryTab.id))))
    }
}

private func visit(_ url: String) -> HistoryEntryState {
    HistoryEntryState(id: UUID(), url: url, title: "Visit", firstVisitedAt: .now, lastVisitedAt: .now, visitCount: 1)
}

private func pick(_ origin: PaletteOrigin, _ target: PalettePickTarget) -> CommitPalettePick {
    CommitPalettePick(origin: origin, text: "query", target: target, opening: .here, remember: nil)
}

private func item(_ kind: PaletteRowKind, _ action: OrbitPaletteNavigationAction) -> OrbitPaletteNavigationItem {
    OrbitPaletteNavigationItem(
        id: UUID().uuidString, title: "Item", subtitle: nil, symbol: "globe", faviconData: nil, kind: kind,
        action: action)
}

@MainActor
private func paletteAllows(_ item: OrbitPaletteNavigationItem, in model: BrowserRootModel) -> Bool {
    !OrbitCommandPaletteOverlay.allowedItems([item], in: model).isEmpty
}

/// A row of the history for `address`.
private func visited(_ address: String, from origin: PaletteOrigin) -> OrbitPaletteNavigationItem {
    let target = PalettePickTarget.paletteAddressTarget(PaletteAddressTarget(address: address, httpFallback: nil))
    return item(.history, .commitPick(pick(origin, target), fallbackInput: address))
}

@MainActor
private func makeModel(_ spaces: [SpaceState.Seed]) -> BrowserRootModel {
    let browser = BrowserStore.hostingPages(SessionState.Seed(spaces: spaces))
    let spaceAccess = BrowserSpaceAccessController(core: browser.core, authenticator: DeviceOwner())
    return BrowserRootModel(
        browser: browser,
        pages: BrowserPagePool(browser: browser),
        chrome: BrowserChromeState(),
        spaceAccess: spaceAccess,
        windowState: nil,
        startupBehavior: .lastActiveTab
    )
}
