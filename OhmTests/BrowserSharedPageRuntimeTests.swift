import AppKit
import Observation
import WebKit
import XCTest

@testable import Ohm

@MainActor
final class BrowserSharedPageRuntimeTests: XCTestCase {
    // MARK: - Actions - Residency

    func testPressureAcrossWindowsReachesTheCoreOnceAndEscalatesImmediately() async throws {
        let tabs = (0..<6).map { _ in TabState.Seed.startPage() }
        let space = makeSpace(tabs: tabs)
        let browser = hosting(space)
        let store = BrowserPageRuntimeStore()
        let first = BrowserPagePool(browser: browser, runtimeStore: store)
        let second = BrowserPagePool(browser: browser.makeWindowStore(), runtimeStore: store)
        let monitor = BrowserMemoryPressureMonitor(core: browser.core) { [first, second] }
        defer { first.reconcile(validTabIDs: []) }

        for (index, tab) in tabs.enumerated() {
            let pool = index == 0 ? first : second
            pool.present(tab: tab.id, in: space.id)
            let page = try XCTUnwrap(pool.activePage)
            let url = try XCTUnwrap(URL(string: "https://pressure.ohm.test/\(index)"))
            page.webView.loadSimulatedRequest(URLRequest(url: url), responseHTML: "<title>Ready</title>")
            try await waitUntil { page.corePage.live.url == url.absoluteString && !page.webView.isLoading }
        }

        let time = Date()
        monitor.handle(.warning, at: time)
        XCTAssertEqual(first.retainedTabIDs.count, 4)
        monitor.handle(.warning, at: time)
        XCTAssertEqual(first.retainedTabIDs.count, 4)
        monitor.handle(.critical, at: time)
        XCTAssertEqual(first.retainedTabIDs, [tabs[0].id, tabs[5].id])
    }

    func testOnlyTheMovingTabsObserversFollowItsPageBetweenHosts() async throws {
        let tab = TabState.Seed.startPage()
        let other = TabState.Seed.startPage()
        let space = makeSpace(tabs: [tab, other])
        let browser = hosting(space)
        let source = BrowserPagePool(browser: browser)
        let destination = BrowserPagePool(browser: hosting(space, on: browser.core))
        let assignment = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        func observe(_ pool: BrowserPagePool, resident: Bool) -> XCTestExpectation {
            let changed = expectation(description: "Tab residency changes")
            let current = withObservationTracking {
                pool.containsResidentPage(for: tab.id)
            } onChange: {
                changed.fulfill()
            }
            XCTAssertEqual(current, resident)
            return changed
        }

        for pool in [source, destination] {
            withObservationTracking {
                _ = pool.containsResidentPage(for: other.id)
            } onChange: {
                XCTFail("An unrelated tab changed residency")
            }
        }
        let inserted = observe(source, resident: false)
        source.present(tab: tab.id, in: space.id)
        let page = try XCTUnwrap(source.activePage)
        let binding = try XCTUnwrap(browser.core.engines.webKit)
        let enginePage = try XCTUnwrap(binding.page(showing: page.webView))
        XCTAssertEqual(source.residencyRevision, 1)

        let departed = observe(source, resident: true)
        let arrived = observe(destination, resident: false)
        XCTAssertTrue(try transfer(assignment, from: source, to: destination))
        XCTAssertEqual(source.residencyRevision, 2)
        XCTAssertEqual(destination.residencyRevision, 1)
        XCTAssertTrue(source.retainedTabIDs.isEmpty)
        XCTAssertTrue(destination.residentPage(ofTab: tab.id) === page)
        XCTAssertTrue(binding.page(showing: page.webView) === enginePage)

        let removed = observe(destination, resident: true)
        destination.unloadPage(for: tab.id)
        XCTAssertTrue(destination.retainedTabIDs.isEmpty)
        XCTAssertEqual(destination.residencyRevision, 2)
        XCTAssertNil(binding.page(showing: enginePage.webView))
        XCTAssertNil(binding.page(enginePage.id))
        await fulfillment(of: [inserted, departed, arrived, removed], timeout: 1)
    }

    // MARK: - Actions - Window ownership

    func testNormalWindowsShareLivePagesButKeepIndependentSelections() throws {
        let tabs = [TabState.Seed.startPage(), TabState.Seed.startPage()]
        let space = makeSpace(tabs: tabs)
        let runtimeStore = BrowserPageRuntimeStore()
        let browser = hosting(space)
        let first = BrowserPagePool(browser: browser, runtimeStore: runtimeStore)
        let second = BrowserPagePool(browser: browser.makeWindowStore(), runtimeStore: runtimeStore)
        first.present(tab: tabs[0].id, in: space.id)
        let original = try XCTUnwrap(first.activePage)
        second.present(tab: tabs[1].id, in: space.id)
        XCTAssertEqual(first.activeTabID, tabs[0].id)
        XCTAssertEqual(second.activeTabID, tabs[1].id)
        second.present(tab: tabs[0].id, in: space.id)
        XCTAssertTrue(second.activePage === original)
        XCTAssertTrue(first.activePage === original)

        second.setWindowFocused(true)
        XCTAssertNil(first.presentedPage(for: tabs[0].id))
        XCTAssertTrue(first.isMirroringPage(for: tabs[0].id))
        XCTAssertTrue(second.presentedPage(for: tabs[0].id) === original)
        first.setWindowFocused(true)
        XCTAssertTrue(first.presentedPage(for: tabs[0].id) === original)
        XCTAssertTrue(second.isMirroringPage(for: tabs[0].id))
    }

    func testClosingAWindowReleasesOnlyItsClaimAndTransfersRouting() async throws {
        let tab = TabState.Seed.startPage()
        let space = makeSpace(tabs: [tab])
        let runtimeStore = BrowserPageRuntimeStore()
        let browser = hosting(space)
        let first = BrowserPagePool(browser: browser, runtimeStore: runtimeStore)
        let second = BrowserPagePool(browser: browser.makeWindowStore(), runtimeStore: runtimeStore)
        first.present(tab: tab.id, in: space.id)
        second.present(tab: tab.id, in: space.id)
        second.setWindowFocused(true)
        let page = try XCTUnwrap(second.activePage)
        page.translation.offer(from: "es", to: "en", in: try XCTUnwrap(page.translationDocument))
        await page.translation.start()
        second.releaseWindowPresentation()
        XCTAssertTrue(first.presentedPage(for: tab.id) === page)
        XCTAssertTrue(page.host === first)
        XCTAssertTrue(first.containsResidentPage(for: tab.id))
        XCTAssertTrue(
            page.translation.isWorking, "Closing a presenter must preserve work still visible in another window.")
        page.translation.suspend()
    }

    func testWindowHandoffAndWorkspaceTransferPreserveTheLiveDocumentAndHistory() async throws {
        let tab = TabState.Seed.startPage()
        let space = makeSpace(tabs: [tab])
        let owner = BrowserPageRuntimeStore()
        let browser = hosting(space)
        let first = BrowserPagePool(browser: browser, runtimeStore: owner)
        let second = BrowserPagePool(browser: browser.makeWindowStore(), runtimeStore: owner)
        let blank = BrowserPagePool(browser: hosting(space, on: browser.core))
        defer {
            first.reconcile(validTabIDs: [])
            blank.closeWindowWorkspace()
        }
        first.present(tab: tab.id, in: space.id)
        let page = try XCTUnwrap(first.activePage)
        let firstHost = BrowserWebHostView()
        let secondHost = BrowserWebHostView()
        let blankHost = BrowserWebHostView()
        let windows = [firstHost, secondHost, blankHost].map { host in
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            return window
        }
        defer { for window in windows { window.close() } }
        firstHost.attach(page.webView, allowsAttachment: true)
        let url = try XCTUnwrap(URL(string: "https://handoff.ohm.test/form"))
        page.webView.loadSimulatedRequest(
            URLRequest(url: url),
            responseHTML: "<html><body><textarea id='draft'></textarea></body></html>")
        try await waitUntil { page.webView.url == url && !page.webView.isLoading }
        _ = try await page.webView.evaluateJavaScript(
            "document.getElementById('draft').value = 'unsaved draft'; history.pushState({draft: 7}, '', '#edited');")
        let currentURL = page.webView.url
        let history = page.webView.backForwardList.backList.map(\.url)

        second.present(tab: tab.id, in: space.id)
        second.setWindowFocused(true)
        secondHost.attach(page.webView, allowsAttachment: second.presentedPage(for: tab.id) === page)
        firstHost.attach(page.webView, allowsAttachment: first.presentedPage(for: tab.id) === page)
        XCTAssertTrue(page.webView.window === windows[1])
        XCTAssertTrue(page.webView.superview === secondHost)

        first.setWindowFocused(true)
        firstHost.attach(page.webView, allowsAttachment: first.presentedPage(for: tab.id) === page)
        secondHost.attach(page.webView, allowsAttachment: second.presentedPage(for: tab.id) === page)
        XCTAssertTrue(page.webView.window === windows[0])
        XCTAssertTrue(page.webView.superview === firstHost)

        let assignment = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        XCTAssertTrue(try transfer(assignment, from: first, to: blank))
        blank.present(tab: tab.id, in: space.id)
        blankHost.attach(page.webView, allowsAttachment: blank.presentedPage(for: tab.id) === page)
        let staleHost = BrowserWebHostView()
        staleHost.attach(page.webView, allowsAttachment: first.presentedPage(for: tab.id) === page)
        XCTAssertTrue(page.webView.window === windows[2])
        XCTAssertTrue(page.webView.superview === blankHost)
        XCTAssertFalse(first.containsResidentPage(for: tab.id))
        XCTAssertFalse(second.containsResidentPage(for: tab.id))
        XCTAssertTrue(blank.activePage === page)
        XCTAssertEqual(page.webView.url, currentURL)
        XCTAssertEqual(page.webView.backForwardList.backList.map(\.url), history)
        let draft = try await page.webView.evaluateJavaScript("document.getElementById('draft').value") as? String
        let historyState = try await page.webView.evaluateJavaScript("history.state.draft") as? Int
        XCTAssertEqual(draft, "unsaved draft")
        XCTAssertEqual(historyState, 7)
    }

    // MARK: - Actions - Fixtures

    /// A window over a session holding `space`, on `core` when another
    /// workspace of the test already hosts pages there.
    private func hosting(_ space: SpaceState.Seed, on core: OhmKernel = .hostingPages()) -> BrowserStore {
        .hostingPages(SessionState.Seed(spaces: [space]), core: core)
    }

    /// The tab `assignment` names as `pool`'s window holds it, for its page.
    private func pageTab(_ assignment: BrowserTabRuntimeAssignment, in pool: BrowserPagePool) throws -> BrowserPageTab {
        let tab = try XCTUnwrap(pool.browser.spaceModel(assignment.spaceID)?.tabs.model(assignment.tabID))
        return BrowserPageTab(tab, images: pool.browser.core.state.favicons)
    }

    /// Moves the page of the tab `assignment` names from `source`'s window to
    /// `destination`'s, as dragging a tab between windows does.
    private func transfer(
        _ assignment: BrowserTabRuntimeAssignment, from source: BrowserPagePool, to destination: BrowserPagePool
    ) throws -> Bool {
        let space = try XCTUnwrap(destination.browser.spaceModel(assignment.spaceID))
        return destination.transferTabRuntime(
            from: source, matching: assignment, as: try pageTab(assignment, in: source), in: space)
    }

    private func makeSpace(tabs: [TabState.Seed]) -> SpaceState.Seed {
        SpaceState.Seed(
            name: "Shared", symbol: "globe", accent: .indigo,
            folders: [], tabs: tabs)
    }
}
