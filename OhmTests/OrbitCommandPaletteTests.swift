import XCTest

@testable import Ohm

@MainActor
final class OrbitCommandPaletteTests: XCTestCase {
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

    func testTwoWayTabModeTogglePreservesTypedQuery() {
        let controller = OrbitCommandPaletteController()
        controller.open(mode: .search, canUseAsk: true, initialQuery: "https://example.com")
        XCTAssertEqual(controller.mode, .search)
        XCTAssertTrue(controller.selectAllOnFocus)

        controller.query = "compare flight prices"
        XCTAssertTrue(controller.toggleMode(canUseAsk: true))
        XCTAssertEqual(controller.mode, .ask)
        XCTAssertEqual(controller.query, "compare flight prices")
        XCTAssertFalse(controller.selectAllOnFocus)

        XCTAssertTrue(controller.toggleMode(canUseAsk: true))
        XCTAssertEqual(controller.mode, .search)
        XCTAssertEqual(controller.query, "compare flight prices")
    }

    func testTabDoesNotToggleOnCommandsOrWhenAskUnavailable() {
        let controller = OrbitCommandPaletteController()
        controller.open(mode: .search, canUseAsk: true, initialQuery: "")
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

    func testAskDispatchForegroundVsBackgroundWorkingShelf() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = OhmLocalArchive<[BrowserAskThread]>(url: dir.appending(path: "threads.json"))
        let backend = HoldingAskBackend()
        let store = AskSessionStore(
            local: backend,
            remote: backend,
            deviceLink: DeviceLinkSessionStore(bridge: OhmDeviceLinkBridge(), hosting: nil),
            archive: archive
        )

        var openedInSidebar: [UUID] = []

        func dispatch(prompt: String, background: Bool) -> BrowserAskThread {
            let thread = store.startTask(prompt: prompt, select: false)
            if !background {
                openedInSidebar.append(thread.id)
            }
            return thread
        }

        // Foreground Return dispatches and opens in the right-hand Ask sidebar.
        let foreground = dispatch(prompt: "Summarize this page", background: false)
        XCTAssertEqual(openedInSidebar, [foreground.id])
        XCTAssertEqual(store.thread(foreground.id)?.lifecycleState, .working)

        // Background ⌘Return launches straight into the Working shelf without opening the sidebar.
        let background = dispatch(prompt: "Audit build times", background: true)
        XCTAssertEqual(openedInSidebar, [foreground.id])
        let noLockedSpaces: (UUID) -> Bool = { _ in false }
        let buckets = store.triageBuckets(workingShelfEnabled: true, isSpaceLocked: noLockedSpaces)
        XCTAssertTrue(buckets.working.contains { $0.id == background.id })
        XCTAssertTrue(store.shellStatusThreads(isSpaceLocked: noLockedSpaces).contains { $0.id == background.id })

        store.stop(foreground.id)
        store.stop(background.id)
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

    func testHybridNewTabOmniboxRouting() {
        // Direct URLs, domains, and localhost navigate by default.
        XCTAssertTrue(OrbitNewTabOmniboxRouter.looksLikeAddress("github.com"))
        XCTAssertTrue(OrbitNewTabOmniboxRouter.looksLikeAddress("localhost:3000"))
        XCTAssertTrue(OrbitNewTabOmniboxRouter.looksLikeAddress("https://news.ycombinator.com"))
        XCTAssertFalse(OrbitNewTabOmniboxRouter.looksLikeAddress("weather boston"))

        XCTAssertFalse(
            OrbitNewTabOmniboxRouter.prefersAskByDefault(
                prompt: "github.com", hasAskContext: false, override: nil
            )
        )
        // Calculations, open tabs, and single-token history hits prefer navigation/action.
        XCTAssertFalse(
            OrbitNewTabOmniboxRouter.prefersAskByDefault(
                prompt: "2+2", hasAskContext: false, override: nil
            )
        )
        XCTAssertFalse(
            OrbitNewTabOmniboxRouter.prefersAskByDefault(
                prompt: "reddit", hasAskContext: false, override: nil
            )
        )
        XCTAssertFalse(
            OrbitNewTabOmniboxRouter.prefersAskByDefault(
                prompt: "weather boston", hasAskContext: false, override: nil
            )
        )
        // Natural-language questions, imperatives, multiline prompts, and long prompts prefer Ask.
        XCTAssertTrue(
            OrbitNewTabOmniboxRouter.prefersAskByDefault(
                prompt: "what is rust ownership?", hasAskContext: false, override: nil
            )
        )
        XCTAssertTrue(
            OrbitNewTabOmniboxRouter.prefersAskByDefault(
                prompt: "what's on the front page of reddit rn", hasAskContext: false, override: nil
            )
        )
        XCTAssertTrue(
            OrbitNewTabOmniboxRouter.prefersAskByDefault(
                prompt: "explain swift actors", hasAskContext: false, override: nil
            )
        )
        XCTAssertTrue(
            OrbitNewTabOmniboxRouter.prefersAskByDefault(
                prompt: "fix this\nbug", hasAskContext: false, override: nil
            )
        )
        XCTAssertTrue(
            OrbitNewTabOmniboxRouter.prefersAskByDefault(
                prompt: String(repeating: "a", count: 81), hasAskContext: false, override: nil
            )
        )
        // Attached context always prefers Ask; Tab override flips either way.
        XCTAssertTrue(
            OrbitNewTabOmniboxRouter.prefersAskByDefault(
                prompt: "github.com", hasAskContext: true, override: nil
            )
        )
        XCTAssertTrue(
            OrbitNewTabOmniboxRouter.prefersAskByDefault(
                prompt: "weather boston", hasAskContext: false, override: true
            )
        )
        XCTAssertFalse(
            OrbitNewTabOmniboxRouter.prefersAskByDefault(
                prompt: "explain swift actors", hasAskContext: false, override: false
            )
        )
    }

    func testHybridOmniboxRemoteSuggestionPrivacy() {
        // Ambiguous default-mode prefixes never leave the device.
        for draft in ["my", "my boss", "my boss is", "weather boston"] {
            XCTAssertFalse(
                OrbitNewTabOmniboxRouter.shouldFetchRemoteSuggestions(
                    prompt: draft, hasAskContext: false, override: nil, isPrivateSpace: false
                ),
                "Expected default-mode draft '\(draft)' to suppress remote suggestions"
            )
        }

        // Explicit Search mode allows remote suggestions only when safe.
        XCTAssertTrue(
            OrbitNewTabOmniboxRouter.shouldFetchRemoteSuggestions(
                prompt: "weather boston", hasAskContext: false, override: false, isPrivateSpace: false
            )
        )
        // Suppressed in private Spaces, with attachments/context, multiline, explicit Ask, or core opt-out.
        XCTAssertFalse(
            OrbitNewTabOmniboxRouter.shouldFetchRemoteSuggestions(
                prompt: "weather boston", hasAskContext: false, override: false, isPrivateSpace: true
            )
        )
        XCTAssertFalse(
            OrbitNewTabOmniboxRouter.shouldFetchRemoteSuggestions(
                prompt: "weather boston", hasAskContext: true, override: false, isPrivateSpace: false
            )
        )
        XCTAssertFalse(
            OrbitNewTabOmniboxRouter.shouldFetchRemoteSuggestions(
                prompt: "fix this\nbug", hasAskContext: false, override: false, isPrivateSpace: false
            )
        )
        XCTAssertFalse(
            OrbitNewTabOmniboxRouter.shouldFetchRemoteSuggestions(
                prompt: "weather boston", hasAskContext: false, override: true, isPrivateSpace: false
            )
        )
        XCTAssertFalse(
            OrbitNewTabOmniboxRouter.shouldFetchRemoteSuggestions(
                prompt: "weather boston", hasAskContext: false, override: false, isPrivateSpace: false,
                coreAllowsSuggestions: false
            )
        )
        XCTAssertFalse(
            OrbitNewTabOmniboxRouter.shouldFetchRemoteSuggestions(
                prompt: "github.com", hasAskContext: false, override: false, isPrivateSpace: false
            )
        )
    }

    func testCommandQueriesNeverSwitchToAskOrFetchRemoteSuggestions() {
        XCTAssertTrue(OrbitNewTabOmniboxRouter.isCommandQuery(">"))
        XCTAssertTrue(OrbitNewTabOmniboxRouter.isCommandQuery("  > open settings"))
        XCTAssertFalse(OrbitNewTabOmniboxRouter.isCommandQuery("settings"))
        XCTAssertFalse(OrbitNewTabOmniboxRouter.isCommandQuery(""))

        // Multi-word `>` commands never fall into Ask mode, even with context or override.
        XCTAssertFalse(
            OrbitNewTabOmniboxRouter.prefersAskByDefault(
                prompt: "> open settings with four words", hasAskContext: false, override: nil
            )
        )
        XCTAssertFalse(
            OrbitNewTabOmniboxRouter.prefersAskByDefault(
                prompt: "> what is this?", hasAskContext: true, override: true
            )
        )

        // `>` commands never leak to remote search providers, even in explicit Search mode.
        XCTAssertFalse(
            OrbitNewTabOmniboxRouter.shouldFetchRemoteSuggestions(
                prompt: "> open settings", hasAskContext: false, override: false, isPrivateSpace: false
            )
        )
        XCTAssertFalse(
            OrbitNewTabOmniboxRouter.shouldFetchRemoteSuggestions(
                prompt: "  > sidebar", hasAskContext: false, override: false, isPrivateSpace: false
            )
        )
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
        XCTAssertFalse(initialIDs.contains("cmd-new-split"))
        XCTAssertFalse(initialIDs.contains("cmd-reopen-closed-tab"))

        // Closing a tab archives it; Reopen Closed Tab becomes available.
        XCTAssertTrue(browser.closeTab(extra.id, in: spaceID))
        let afterCloseIDs = Set(
            OrbitPaletteBrowserCommands.matched(
                query: "", allowAllWhenEmpty: true, model: model, activeWebPage: nil
            ).map(\.id)
        )
        XCTAssertTrue(afterCloseIDs.contains("cmd-reopen-closed-tab"))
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

    func testSiteEngineSwitchingPersistsRuleAndRespectsDefaultAndPrivateSpaces() async throws {
        let workTab = TabState.Seed(
            title: "Docs", url: URL(string: "https://docs.example.com/guide"), placement: .current)
        let workSpace = SpaceState.Seed(
            name: "Work", symbol: "briefcase", accent: .indigo, folders: [], tabs: [workTab])
        let harness = try await BrowserStoredSessionHarness.staged(seed: SessionState.Seed(spaces: [workSpace]))
        let browser = harness.store
        browser.core.engines.register(WebKitEngineBinding(), isDefault: true)
        browser.core.engines.register(StubChromiumEngineBinding(), isDefault: false)
        let pages = BrowserPagePool(browser: browser)
        defer {
            for tabID in pages.retainedTabIDs { pages.unloadPage(for: tabID) }
        }
        pages.select()
        let activePage = try XCTUnwrap(pages.activePage)
        let page = activePage.corePage

        XCTAssertEqual(page.currentEngine, .webKit)
        XCTAssertEqual(page.otherEngines, [.chromium])
        XCTAssertNil(page.nonDefaultEngine)
        XCTAssertEqual(page.currentSiteOrigin?.shortDisplayName, "docs.example.com")
        XCTAssertNil(page.savedSiteEngineRule)

        // Command Palette exposes both tab-level and site-level Chromium switch commands.
        let spaceAccess = BrowserSpaceAccessController(authenticator: PaletteTestAuthenticator())
        browser.attachSpaceAccess(spaceAccess)
        let model = BrowserRootModel(
            browser: browser,
            pages: pages,
            chrome: BrowserChromeState(),
            spaceAccess: spaceAccess,
            windowState: nil,
            startupBehavior: .lastActiveTab,
            persistedSidebarWidth: BrowserChromeLayout.sidebarIdealWidth
        )
        let initialCommands = OrbitPaletteBrowserCommands.matched(
            query: "chromium", allowAllWhenEmpty: true, model: model, activeWebPage: activePage)
        XCTAssertTrue(initialCommands.contains { $0.title == "Open Tab in Chromium" })
        XCTAssertTrue(initialCommands.contains { $0.title == "Always Open docs.example.com in Chromium" })
        XCTAssertFalse(initialCommands.contains { $0.title.hasPrefix("Use Default Engine") })

        // Persist site rule and request moving the page to Chromium via CorePage.openCurrentSite(on:).
        XCTAssertTrue(page.openCurrentSite(on: .chromium))
        for _ in 0..<40 where page.savedSiteEngineRule == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(page.savedSiteEngineRule?.engine, .chromium)
        XCTAssertEqual(page.savedSiteEngineRule?.origin.shortDisplayName, "docs.example.com")

        // Edit and forget the persistent site rule via Settings intents.
        let origin = try XCTUnwrap(page.currentSiteOrigin)
        try browser.core.send(EditEngineRule(previousOrigin: origin, origin: origin, engine: .webKit))
        XCTAssertEqual(page.savedSiteEngineRule?.engine, .webKit)
        XCTAssertTrue(page.forgetSavedSiteEngineRule())
        XCTAssertNil(page.savedSiteEngineRule)

        // Choosing Chromium as default makes a WebKit-hosted page report nonDefaultEngine == .webKit.
        try browser.core.send(SelectDefaultEngine(engine: .chromium))
        if page.currentEngine == .webKit {
            XCTAssertEqual(page.nonDefaultEngine, .webKit)
        }
        try browser.core.send(SelectDefaultEngine(engine: nil))

        // Private Space choices stay in memory and never persist to enginePreferences.rules.
        let privateTab = TabState.Seed(
            title: "Secret", url: URL(string: "https://secret.example.com/"), placement: .current)
        let privateSpace = SpaceState.Seed(
            name: "Private", symbol: "eyeglasses", accent: .indigo, folders: [], tabs: [privateTab])
        let privateBrowser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: [privateSpace]), workspaceKind: .private)
        privateBrowser.core.engines.register(StubChromiumEngineBinding(), isDefault: false)
        let privatePages = BrowserPagePool(browser: privateBrowser, workspaceKind: .private)
        defer {
            for tabID in privatePages.retainedTabIDs { privatePages.unloadPage(for: tabID) }
        }
        privatePages.select()
        let privateActive = try XCTUnwrap(privatePages.activePage)
        let privatePage = privateActive.corePage

        XCTAssertTrue(privatePage.isInPrivateWorkspace)
        let privateSpaceAccess = BrowserSpaceAccessController(authenticator: PaletteTestAuthenticator())
        privateBrowser.attachSpaceAccess(privateSpaceAccess)
        let privateModel = BrowserRootModel(
            browser: privateBrowser,
            pages: privatePages,
            chrome: BrowserChromeState(),
            spaceAccess: privateSpaceAccess,
            windowState: nil,
            startupBehavior: .lastActiveTab,
            persistedSidebarWidth: BrowserChromeLayout.sidebarIdealWidth
        )
        let privateCommands = OrbitPaletteBrowserCommands.matched(
            query: "chromium", allowAllWhenEmpty: true, model: privateModel, activeWebPage: privateActive)
        XCTAssertTrue(
            privateCommands.contains { $0.title == "Use Chromium for secret.example.com This Session" })

        XCTAssertTrue(privatePage.openCurrentSite(on: .chromium))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(privatePage.savedSiteEngineRule)
        XCTAssertTrue(privateBrowser.core.state.enginePreferences.rules.isEmpty)
        XCTAssertFalse(privatePage.forgetSavedSiteEngineRule())
    }
}

@MainActor
private final class StubChromiumEngineBinding: EngineBinding {
    let integration = BrowserEngineRegistration.chromium
    func attach(to _: Engines) {}
    func run(_: EngineCommand) {}
}

@MainActor
private final class PaletteTestAuthenticator: BrowserDeviceAuthenticating {
    func authenticate(reason: String) async throws -> Bool { true }
}

@MainActor
private final class HoldingAskBackend: BrowserAskBackend {
    func providers() async -> [BrowserAskProvider] { [] }
    func run(_ _: BrowserAskTurnRequest) -> AsyncStream<BrowserAskEvent> {
        AsyncStream { _ in }
    }
    func stop(threadID _: UUID, turnID _: UUID, remoteSessionID _: UUID?, hostDeviceID _: UUID?) async {}
    func answer(approvalID _: UUID, allowed _: Bool, hostDeviceID _: UUID?) async -> Bool { true }
    func shutdown() async {}
}
