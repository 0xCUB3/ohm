import XCTest

@testable import Ohm

@MainActor
final class BrowserDurableTabCloseTests: XCTestCase {
    func testDeferredCloseOnlyArchivesAfterApproval() throws {
        let context = try makeContext(placement: .current)
        let gate = DeferredDismissal()
        context.browser.family.pageDismissalAuthorizer = gate
        let original = context.browser.sessionSeed
        var results: [Bool] = []
        func requestClose() -> Bool {
            context.browser.closeTab(context.tab.id, in: context.assignment.spaceID) { results.append($0) }
        }
        XCTAssertFalse(requestClose())
        XCTAssertTrue(results.isEmpty)
        XCTAssertEqual(context.browser.sessionSeed, original)
        XCTAssertFalse(gate.resolve(false))
        XCTAssertEqual(results, [false])
        XCTAssertEqual(context.browser.sessionSeed, original)
        XCTAssertFalse(requestClose())
        XCTAssertTrue(gate.resolve(true))
        XCTAssertEqual(results, [false, true])
        XCTAssertFalse(context.browser.shownSpace!.tabs.contains(context.tab.id))
        XCTAssertTrue(context.browser.shownSpace!.archive.contains(tabID: context.tab.id))
    }

    /// Close Tab pressed with the palette open puts only the palette away, as
    /// Escape does; picked in the palette, it closes the shown tab.
    func testCloseTabWithPaletteOpenClosesOnlyThePalette() throws {
        let address = try XCTUnwrap(URL(string: "https://example.com"))
        let shown = TabState.Seed(title: "Shown", url: address, placement: .current)
        let other = TabState.Seed(title: "Other", url: address, placement: .current)
        let space = SpaceState.Seed(
            name: "Shown", symbol: "circle", accent: .indigo, folders: [], tabs: [shown, other])
        let browser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: [space]), showing: space.id, tabs: [space.id: shown.id])
        let spaceAccess = BrowserSpaceAccessController(core: browser.core)
        let chrome = BrowserChromeState()
        let actions = BrowserCommandActions(
            browser: browser, pages: BrowserPagePool(browser: browser), chrome: chrome, windows: nil,
            spaceAccess: spaceAccess)
        chrome.presentCommandPalette()

        actions.perform(.closeTabOrWindow)

        XCTAssertFalse(chrome.isCommandPalettePresented)
        XCTAssertTrue(try XCTUnwrap(browser.spaceModel(space.id)).tabs.contains(shown.id))

        actions.perform(.closeTabOrWindow)

        let closed = try XCTUnwrap(browser.spaceModel(space.id))
        XCTAssertFalse(closed.tabs.contains(shown.id))
        XCTAssertTrue(closed.archive.contains(tabID: shown.id))
    }

    /// A window goes with the last tab its bar lists: saved and pinned tabs and a Start Page behind them don't keep it.
    func testOnlyTheLastListedTabClosesItsWindow() throws {
        let address = try XCTUnwrap(URL(string: "https://example.com"))
        let page = TabState.Seed(title: "Page", url: address, placement: .current)
        let last = TabState.Seed(title: "Last", url: address, placement: .current)
        let pinned = TabState.Seed(title: "Pinned", url: address, placement: .pinned)
        let saved = TabState.Seed(title: "Saved", url: address, placement: .saved)
        let space = SpaceState.Seed(
            name: "Shown", symbol: "circle", accent: .indigo, folders: [],
            tabs: [page, last, pinned, saved, .startPage()])
        let browser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: [space]), showing: space.id, tabs: [space.id: page.id])
        var closedWindows = 0
        browser.closesWithLastTab = { closedWindows += 1 }

        XCTAssertTrue(browser.closeTab(page.id))
        XCTAssertEqual(closedWindows, 0)
        XCTAssertTrue(browser.closeTab(last.id))
        XCTAssertEqual(closedWindows, 1)
    }

    /// Closing a tab never loads another, so a window can show none while its bar still lists unloaded ones. Close Tab
    /// archives those too and only the last takes the window, or they would be back once it reopens.
    func testCloseTabWithNoneShownClosesTheUnloadedTabsBeforeTheWindow() throws {
        let address = try XCTUnwrap(URL(string: "https://example.com"))
        let first = TabState.Seed(title: "First", url: address, placement: .current)
        let second = TabState.Seed(title: "Second", url: address, placement: .current)
        let pinned = TabState.Seed(title: "Pinned", url: address, placement: .pinned)
        let start = TabState.Seed.startPage()
        let space = SpaceState.Seed(
            name: "Shown", symbol: "circle", accent: .indigo, folders: [], tabs: [pinned, first, second, start])
        let browser = BrowserStore(
            seed: SessionState.Seed(spaces: [space]), showing: space.id, tabs: [space.id: start.id])
        var closedWindows = 0
        browser.closesWithLastTab = { closedWindows += 1 }
        let actions = BrowserCommandActions(
            browser: browser, pages: BrowserPagePool(browser: browser), chrome: BrowserChromeState(), windows: nil,
            spaceAccess: BrowserSpaceAccessController(core: browser.core))

        actions.perform(.closeTabOrWindow)
        XCTAssertNil(browser.shownTab)

        for (tab, closes) in [(first, 0), (second, 1)] {
            actions.perform(.closeTabOrWindow)
            let shown = try XCTUnwrap(browser.spaceModel(space.id))
            XCTAssertFalse(shown.tabs.contains(tab.id))
            XCTAssertTrue(shown.archive.contains(tabID: tab.id))
            XCTAssertEqual(closedWindows, closes)
        }
        XCTAssertEqual(browser.shownSpace?.tabs.models.map(\.id), [pinned.id])
    }

    /// With no window left, New Window reopens the Space that just lost its
    /// last tab. The app's own selection may still show that URL elsewhere.
    func testNewWindowAfterClosingLastTabReopensTheEmptiedSpace() throws {
        let key = "OHM_ISOLATED_PERSISTENCE_ID"
        let previous = ProcessInfo.processInfo.environment[key]
        let profile = UUID().uuidString.lowercased()
        setenv(key, profile, 1)
        defer {
            if let previous { setenv(key, previous, 1) } else { unsetenv(key) }
            UserDefaults.standard.removePersistentDomain(
                forName: BrowserLaunchEnvironment.isolatedDefaultsSuiteName(isolationID: profile))
        }
        let environment = BrowserLaunchEnvironment.current
        guard environment.requiresIsolation, environment.persistentIsolationID == profile else {
            return XCTFail("Expected a fresh isolated session")
        }
        let directory = try XCTUnwrap(BrowserStore.sessionDirectory(for: environment))
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = try BrowserMacApplication()
        let host = WebKitShellHost()
        let windows = BrowserMacWindows(application: app, engineHost: host)
        defer {
            withExtendedLifetime(host) { windows.activeBrowserWindow?.close() }
        }
        let address = try XCTUnwrap(URL(string: "https://example.org/"))
        let other = try XCTUnwrap(app.browser.openNewTab(url: address))
        let coordinator = app.windowCoordinator
        let request = BrowserMacWindowRequest.normal(sourceWindowID: nil)
        let browser = try XCTUnwrap(coordinator.model(for: request)?.browser)
        try browser.addSpace()
        let space = browser.selectedSpaceID
        XCTAssertTrue(browser.openAddress(address, in: space))
        let last = try XCTUnwrap(browser.shownTab?.id)
        browser.closesWithLastTab = { [weak coordinator] in coordinator?.closeWindow(request.id) }

        XCTAssertTrue(browser.closeTab(last))
        XCTAssertNil(coordinator.existingModel(for: request.id))
        try XCTUnwrap(BrowserMacCommand.newWindow.withoutWindow).run(windows)

        let reopened = try XCTUnwrap(coordinator.existingModel(for: request.id)?.browser)
        XCTAssertEqual(reopened.selectedSpaceID, space)
        XCTAssertNil(reopened.shownTab?.url)
        XCTAssertTrue(try XCTUnwrap(reopened.shownSpace).archive.contains(tabID: last))
        XCTAssertEqual(app.browser.shownTab?.id, other)
    }

    /// Clear Other Tabs archives the shown Space's open tabs however recently
    /// they were used, but the shown one, keeps its pinned and saved tabs, and
    /// leaves other Spaces alone, even a tab there past its cleanup lifetime.
    /// Clear All Tabs then archives the shown tab too.
    func testClearCommandsArchiveOnlyTheShownSpacesOpenTabs() throws {
        let address = try XCTUnwrap(URL(string: "https://example.com"))
        let shown = TabState.Seed(title: "Shown", url: address, placement: .current)
        let recent = TabState.Seed(title: "Recent", url: address, placement: .current)
        let pinned = TabState.Seed(title: "Pinned", url: address, placement: .pinned)
        let saved = TabState.Seed(title: "Saved", url: address, placement: .saved)
        let elsewhere = TabState.Seed(
            title: "Elsewhere", url: address, placement: .current, lastActivatedAt: .now.addingTimeInterval(-86_400))
        let space = SpaceState.Seed(
            name: "Shown", symbol: "circle", accent: .indigo, folders: [], tabs: [shown, recent, pinned, saved])
        let other = SpaceState.Seed(
            name: "Other", symbol: "circle", accent: .indigo, folders: [], tabs: [elsewhere])
        let browser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: [space, other]), showing: space.id, tabs: [space.id: shown.id])
        let spaceAccess = BrowserSpaceAccessController(core: browser.core)
        let actions = BrowserCommandActions(
            browser: browser, pages: BrowserPagePool(browser: browser), chrome: BrowserChromeState(), windows: nil,
            spaceAccess: spaceAccess)

        actions.perform(.clearOtherTabs)

        let cleared = try XCTUnwrap(browser.spaceModel(space.id))
        XCTAssertEqual(Set(cleared.tabs.models.map(\.id)), [shown.id, pinned.id, saved.id])
        XCTAssertEqual(browser.selectedTabID(in: space.id), shown.id)
        XCTAssertTrue(cleared.archive.contains(tabID: recent.id))

        actions.perform(.clearAllTabs)

        let clearedAll = try XCTUnwrap(browser.spaceModel(space.id))
        XCTAssertEqual(Set(clearedAll.tabs.models.map(\.id)), [pinned.id, saved.id])
        XCTAssertTrue(clearedAll.archive.contains(tabID: shown.id))
        XCTAssertTrue(try XCTUnwrap(browser.spaceModel(other.id)).tabs.contains(elsewhere.id))
    }

    private final class DeferredDismissal: BrowserPageDismissalAuthorizing {
        // MARK: - Variables

        var pending: (@MainActor () -> Bool)?
        var completion: (@MainActor (Bool) -> Void)?

        // MARK: - Actions - Dismissal

        func performDismissal(
            of assignments: [BrowserTabRuntimeAssignment], in browser: BrowserStore,
            completion: @escaping @MainActor (Bool) -> Void,
            operation: @escaping @MainActor () -> Bool
        ) -> Bool {
            pending = operation
            self.completion = completion
            return false
        }
        func resolve(_ allowed: Bool) -> Bool {
            let operation = pending
            pending = nil
            let completed = completion
            completion = nil
            let closed = allowed && operation?() == true
            completed?(closed)
            return closed
        }
    }

    private func makeContext(placement: TabPlacement) throws -> Context {
        let root = try XCTUnwrap(URL(string: "https://example.com/root"))
        let child = try XCTUnwrap(URL(string: "https://example.com/child"))
        let tab = TabState.Seed(title: "Durable", url: child, savedURL: root, placement: placement)
        let copy = TabState.Seed(title: "Independent copy", url: child, placement: .current)
        let archived = [
            ArchivedTabState.Seed(
                tab: TabState.Seed(title: "Archive", url: child, placement: .current), archivedAt: .now,
                reason: .closed)
        ]
        let space = SpaceState.Seed(
            name: "Test", symbol: "circle", accent: .indigo,
            folders: [], tabs: [tab, copy], archivedTabs: archived
        )
        let browser = BrowserStore(
            seed: SessionState.Seed(spaces: [space]),
            showing: space.id, tabs: [space.id: tab.id]
        )
        return Context(
            browser: browser, tab: tab, copy: copy, archived: archived,
            assignment: BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        )
    }

    private struct Context {
        let browser: BrowserStore
        let tab: TabState.Seed
        let copy: TabState.Seed
        let archived: [ArchivedTabState.Seed]
        let assignment: BrowserTabRuntimeAssignment
    }
}
