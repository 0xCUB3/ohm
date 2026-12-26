import OhmPageProbe
import WebKit
import XCTest

@testable import Ohm

@MainActor
final class BrowserHandoffTests: XCTestCase {
    private let link = URL(string: "https://example.test/read?id=42&utm_source=mail#old")!

    func testOnlyTheActiveUnlockedWebTabCanOfferItsPlace() throws {
        let browser = BrowserStore(seed: .preview)
        let access = BrowserSpaceAccessController(core: browser.core)
        let handoff = BrowserHandoff(browser: browser, access: access, isActive: true)
        XCTAssertNotNil(browser.openNewTab(url: link))
        XCTAssertNotNil(handoff.page(nil, isolated: false))
        XCTAssertNil(handoff.page(nil, isolated: true))
        XCTAssertNil(BrowserHandoff(browser: browser, access: access, isActive: false).page(nil, isolated: false))
        let space = try XCTUnwrap(browser.shownSpace)
        XCTAssertNil(browser.setSpaceLock(true, in: space.id))
        XCTAssertTrue(access.isLocked(space))
        XCTAssertNil(handoff.page(nil, isolated: false))

        let privateWindow = BrowserStore.privateBrowsing(core: browser.core)
        XCTAssertNotNil(privateWindow.openNewTab(url: link))
        XCTAssertNil(BrowserHandoff(browser: privateWindow, access: access, isActive: true).page(nil, isolated: false))
    }

    func testPlacesRoundTripOnTheSuperCopyAddressOnly() throws {
        let browser = BrowserStore(seed: .preview)
        let handoff = BrowserHandoff(
            browser: browser, access: BrowserSpaceAccessController(core: browser.core), isActive: true)
        XCTAssertNotNil(browser.openNewTab(url: link))
        let page = try XCTUnwrap(handoff.page(nil, isolated: false))
        let clean = "https://example.test/read?id=42"
        XCTAssertEqual(page.address(at: nil)?.absoluteString, clean + "#old")
        for (place, fragment) in [
            (PagePlace.moment(seconds: 123.5), "#t=123.5"),
            (.passage(start: "Tea, milk & toast", end: nil), "#:~:text=Tea%2C%20milk%20%26%20toast"),
        ] {
            let outgoing = try XCTUnwrap(page.address(at: place))
            XCTAssertEqual(outgoing.absoluteString, clean + fragment)
            let incoming = try XCTUnwrap(PageReference(handoff: outgoing))
            XCTAssertEqual(incoming.page.absoluteString, clean)
            XCTAssertEqual(incoming.place, place)
        }
        for suffix in ["", "#old", "#t=-2", "#:~:text=", "&t=5"] {
            XCTAssertNil(PageReference(handoff: try XCTUnwrap(URL(string: clean + suffix))))
        }
    }

    func testIncomingPassageWaitsForTheReceivingTabToLoad() async throws {
        let server = try await OhmHiddenCopyTests.Server(
            html: "<div style='height:3000px'></div><p>A passage below the fold</p>")
        defer { server.listener.cancel() }
        let browser = BrowserStore.hostingPages()
        let pages = BrowserPagePool(browser: browser)
        defer { pages.reconcile(validTabIDs: []) }
        let access = BrowserSpaceAccessController(core: browser.core)
        let reference = PageReference(page: server.url, place: .passage(start: "A passage below the fold", end: nil))
        XCTAssertNotNil(browser.openNewTab(url: reference.page))
        BrowserHandoff.resume(reference, in: pages, access: access)
        pages.select()
        let page = try XCTUnwrap(pages.activePage)
        page.webView.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        try await waitUntil("the handed-off passage") {
            guard !page.live.isLoading, page.live.documentURL == server.url else { return false }
            return try await page.webView.evaluateJavaScript("scrollY") as? Double ?? 0 > 0
        }
        let handoff = BrowserHandoff(browser: browser, access: access, isActive: true)
        XCTAssertTrue(handoff.page(page, isolated: false)?.source === page)
    }
}
