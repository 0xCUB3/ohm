import AppKit
import Observation
import WebKit
import XCTest

@testable import Ohm

@MainActor
final class BrowserWindowTitleTests: XCTestCase {

    func testSelectionActionsStandAtTheLiveEndAndRefuseSecureText() async throws {
        let model = makeModel()
        model.pages.select()
        let page = try XCTUnwrap(model.pages.activePage)
        let web = try XCTUnwrap(page.webView)
        web.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        web.loadHTMLString(
            """
            <p id=text>One two three four</p><p id=next>Next</p><input id=password type=password value=secret>
            <span id=masked style="-webkit-text-security:disc">hidden words</span>
            """, baseURL: URL(string: "https://alpha.ohm.test"))
        for _ in 0..<100 where web.isLoading { try await Task.sleep(for: .milliseconds(30)) }
        func read(after script: String) async throws -> OrbitPageSelection? {
            _ = try await web.evaluateJavaScript(script + "; 0")
            return try await OrbitPageSelection.read(in: page)
        }

        let select = "const t = document.getElementById('text').firstChild; getSelection().setBaseAndExtent"
        let forward = try await read(after: "{ \(select)(t, 4, t, 13) }")
        let backward = try await read(after: "{ \(select)(t, 13, t, 4) }")
        XCTAssertEqual(forward?.text, "two three")
        XCTAssertEqual(backward?.text, "two three")
        XCTAssertEqual(forward?.isBackward, false)
        XCTAssertEqual(backward?.isBackward, true)
        let line = try XCTUnwrap(forward?.lines.first)
        XCTAssertEqual(try XCTUnwrap(forward?.end.minX), line.maxX, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(backward?.end.minX), line.minX, accuracy: 1)

        // A triple click ends at the start of the next paragraph.
        let paragraph = try await read(after: "{ \(select)(t, 0, document.getElementById('next'), 0) }")
        XCTAssertEqual(try XCTUnwrap(paragraph?.end.midY), line.midY, accuracy: 1)

        let masked = try await read(after: "getSelection().selectAllChildren(document.getElementById('masked'))")
        XCTAssertNil(masked)
        let password = try await read(after: "document.getElementById('password').select()")
        XCTAssertNil(password)
    }

    /// WebKit counts matches only through private API, and numbers them by its own steps, so a number has to be checked
    /// against the match it selected.
    func testWebKitFindNumbersTheMatchItSelectsAndOnlyCountsWhereItCannot() async throws {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        XCTAssertNotNil(WebKitCountingFind.of(web), "WebKit no longer has its counting find.")
        web.loadHTMLString(
            "<p>cat</p><p>Cat</p><p>dog</p><p>cat</p>" + String(repeating: "<i>many </i>", count: 1_200), baseURL: nil)
        try await waitUntil("the page to load") { !web.isLoading }
        func find(_ query: String, backwards: Bool = false) async -> BrowserFindResult {
            await withCheckedContinuation { continuation in
                web.performFind(query, configuration: BrowserFindConfiguration(backwards: backwards)) {
                    continuation.resume(returning: $0)
                }
            }
        }
        func selected() async throws -> Int? {
            try await web.evaluateJavaScript(
                "[...document.querySelectorAll('p')].filter(p => /cat/i.test(p.textContent))"
                    + ".indexOf(getSelection().anchorNode?.parentElement) + 1") as? Int
        }
        func check(_ query: String, backwards: Bool = false, is active: Int, line: UInt = #line) async throws {
            let result = await find(query, backwards: backwards)
            XCTAssertEqual(result.matches, BrowserFindMatches(active: active, total: 3), line: line)
            let shown = try await selected()
            if active > 0 { XCTAssertEqual(shown, active, line: line) }
        }

        // Typing goes on from the first match rather than stepping past it.
        try await check("c", is: 1)
        try await check("ca", is: 1)
        try await check("cat", is: 1)
        try await check("cat", is: 2)
        try await check("cat", is: 3)
        try await check("cat", is: 1)
        try await check("cat", backwards: true, is: 3)
        try await check("ca", is: 1)

        // Going on from the person's own selection has no number, whether or not the query is new.
        let select = "getSelection().selectAllChildren(document.querySelectorAll('p')[1]); 0"
        _ = try await web.evaluateJavaScript(select)
        try await check("ca", is: 0)
        _ = try await web.evaluateJavaScript(select)
        try await check("Cat", is: 0)
        let next = try await selected()
        XCTAssertEqual(next, 3)

        let none = await find("zebra")
        XCTAssertEqual(none, .notFound)
        let many = await find("many")
        XCTAssertEqual(many.matches, BrowserFindMatches(active: 0, total: WebKitCountingFind.maximumMatches + 1))
        try await check("cat", is: 1)
        _ = await find("")
        try await check("cat", is: 1)

        // Dismissing while a find request is still in flight cancels it and leaves no selection.
        var cancelledResult: BrowserFindResult?
        web.performFind("cat", configuration: BrowserFindConfiguration(backwards: false)) { cancelledResult = $0 }
        _ = await find("")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(cancelledResult, .notFound)
        let selectionAfterClear = try await web.evaluateJavaScript("getSelection().toString()") as? String
        XCTAssertEqual(selectionAfterClear, "")
    }

    func testFindKeepsItsQueryAndSharesItOnlyOutsidePrivateBrowsing() throws {
        final class Page: BrowserFindExecuting {
            func performFind(
                _ query: String, configuration: BrowserFindConfiguration,
                completion: @escaping @MainActor (BrowserFindResult) -> Void
            ) { completion(BrowserFindResult(matchCount: 2, activeMatch: 1)) }
        }
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("app.ohm.tests.find.\(UUID())"))
        defer { pasteboard.releaseGlobally() }
        func shared() -> String? { pasteboard.string(forType: .string) }
        func opened(_ session: BrowserFindSession) -> String {
            session.present(hasLoadedPage: true)
            return session.query
        }
        let page = Page()
        let shown = BrowserFindSession(shared: BrowserFindPasteboard(pasteboard))
        shown.sharesQuery = true
        let hidden = BrowserFindSession(shared: BrowserFindPasteboard(pasteboard))

        shown.present(hasLoadedPage: true)
        shown.find("open", using: page)
        shown.dismiss(using: page)
        XCTAssertEqual(shared(), "open")
        XCTAssertEqual(opened(shown), "open")
        shown.dismiss(using: page)

        XCTAssertEqual(opened(hidden), "open")
        let change = pasteboard.changeCount
        hidden.find("secret", using: page)
        hidden.findAgain(.forward, hasLoadedPage: true, using: page)
        hidden.dismiss(using: page)
        hidden.adopt("selected secret", using: page)
        XCTAssertEqual(opened(hidden), "selected secret")
        XCTAssertEqual(pasteboard.changeCount, change)
        XCTAssertEqual(opened(shown), "open")
        shown.dismiss(using: page)

        shown.adopt("selected", using: page)
        XCTAssertEqual(shared(), "selected")
        XCTAssertEqual(opened(shown), "selected")
    }

    /// A page shares its queries once the window it belongs to says it isn't private.
    func testAPrivatePagesSelectionStaysOffTheFindPasteboard() async throws {
        let model = makeModel()
        model.pages.select()
        let page = try XCTUnwrap(model.pages.activePage)
        page.setPrivateBrowsing(true)
        page.webView.loadHTMLString("<p id=text>private words</p>", baseURL: URL(string: "https://alpha.ohm.test"))
        try await waitUntil("the page to load") { !page.webView.isLoading }
        let without = await page.useSelectionForFind()
        XCTAssertFalse(without)
        _ = try await page.webView.evaluateJavaScript("getSelection().selectAllChildren(document.body); 0")
        let used = await page.useSelectionForFind()
        XCTAssertTrue(used)
        page.presentFind()
        XCTAssertEqual(page.findQuery, "private words")
        page.find("private")
        XCTAssertFalse(
            ["private", "private words"].contains(NSPasteboard(name: .find).string(forType: .string)))
    }

    func testLockingASpaceHidesItsPagesFromAsk() async throws {
        let model = makeModel()
        model.pages.select()
        let web = try XCTUnwrap(model.pages.activePage?.webView)
        let id = try XCTUnwrap(model.browser.shownTab?.id)
        web.loadHTMLString("<main>Fare</main>", baseURL: URL(string: "https://alpha.ohm.test"))
        for _ in 0..<100 where web.isLoading { try await Task.sleep(for: .milliseconds(30)) }
        XCTAssertEqual(model.askPageContext(id)?.tabID, id)
        func listsTab() -> Bool {
            model.askTabs(matching: "").contains { if case .switchToTab(id) = $0.action { true } else { false } }
        }
        XCTAssertTrue(listsTab(), "The tab on screen can be attached too.")
        model.browser.setSpaceLock(true, in: model.browser.selectedSpaceID)
        XCTAssertNil(model.askPageContext(id))
        XCTAssertFalse(listsTab())
    }

    func testBlankTitlesUseSafeHostWithoutCredentialsPathOrQuery() {
        let model = makeModel { tabs in
            tabs[0].title = " \n\t "
            tabs[0].url = "https://user:secret@www.example.com:8443/private?token=secret"
        }
        XCTAssertEqual(model.windowTitle, "example.com:8443")
        let local = makeModel { tabs in
            tabs[0].title = " \n\t "
            tabs[0].url = "file:///private/secret.html"
        }
        XCTAssertEqual(local.windowTitle, ProductIdentity.name)
    }

    func testLockedSpaceRedactsTitleAndURLBeforePageReconciliation() async {
        let model = makeModel()
        model.browser.setSpaceLock(true, in: model.browser.selectedSpaceID)
        let space = model.browser.shownSpace!
        XCTAssertEqual(model.windowTitle, ProductIdentity.name)
        let unlocked = await model.spaceAccess.unlock(space)
        XCTAssertTrue(unlocked)
        XCTAssertEqual(model.windowTitle, "Alpha")
        let changed = expectation(description: "Window title observes relock")
        withObservationTracking {
            _ = model.windowTitle
        } onChange: {
            changed.fulfill()
        }
        model.spaceAccess.lock(space.id)
        await fulfillment(of: [changed], timeout: 1)
        XCTAssertEqual(model.windowTitle, ProductIdentity.name)
    }

    func testTheTitleNamesTheSpaceAmongSeveralAndNeverALockedOrPrivateOne() async throws {
        XCTAssertEqual(makeModel().windowTitle, "Alpha")

        let model = makeModel(adding: [
            SpaceState.Seed(name: "Work", symbol: "circle", accent: .indigo, folders: [], tabs: [])
        ])
        XCTAssertEqual(model.windowTitle, "Test · Alpha")
        model.browser.setSpaceLock(true, in: model.browser.selectedSpaceID)
        XCTAssertEqual(model.windowTitle, ProductIdentity.name)

        let hidden = BrowserStore.privateBrowsing(core: .hostingPages())
        hidden.openNewTab(url: try XCTUnwrap(URL(string: "https://secret.ohm.test")))
        XCTAssertEqual(makeModel(browser: hidden).windowTitle, String(localized: "Private"))
    }

    /// A window over a Space showing Alpha, then Beta, with `adding` after it
    /// and its tabs as `configure` leaves them; or over `browser`'s session.
    private func makeModel(
        browser: BrowserStore? = nil, adding extra: [SpaceState.Seed] = [],
        configure: (inout [TabState.Seed]) -> Void = { _ in }
    ) -> BrowserRootModel {
        let alpha = TabState.Seed(title: "Alpha", url: URL(string: "https://alpha.ohm.test"), placement: .current)
        let beta = TabState.Seed(title: "Beta", url: URL(string: "https://beta.ohm.test"), placement: .current)
        var tabs = [alpha, beta]
        configure(&tabs)
        let space = SpaceState.Seed(
            name: "Test", symbol: "circle", accent: .indigo,
            folders: [], tabs: tabs
        )
        let browser =
            browser
            ?? BrowserStore.hostingPages(SessionState.Seed(spaces: [space] + extra))
        let spaceAccess = BrowserSpaceAccessController(core: browser.core, authenticator: DeviceOwner())
        return BrowserRootModel(
            browser: browser,
            pages: BrowserPagePool(browser: browser),
            chrome: BrowserChromeState(),
            spaceAccess: spaceAccess,
            windowState: nil, startupBehavior: .lastActiveTab
        )
    }
}
