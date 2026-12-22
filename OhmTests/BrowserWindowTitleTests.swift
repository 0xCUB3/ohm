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

    func testLockingASpaceHidesItsPagesFromAsk() async throws {
        let model = makeModel()
        model.pages.select()
        let web = try XCTUnwrap(model.pages.activePage?.webView)
        let id = try XCTUnwrap(model.browser.shownTab?.id)
        web.loadHTMLString("<main>Fare</main>", baseURL: URL(string: "https://alpha.ohm.test"))
        for _ in 0..<100 where web.isLoading { try await Task.sleep(for: .milliseconds(30)) }
        XCTAssertNotNil(model.askSource(id))
        XCTAssertEqual(model.askPageContext(id)?.tabID, id)
        func listsTab() -> Bool {
            model.askTabs(matching: "").contains { if case .switchToTab(id) = $0.action { true } else { false } }
        }
        XCTAssertTrue(listsTab(), "The tab on screen can be attached too.")
        model.browser.updateSpaceAccessPolicy(.deviceOwnerAuthentication, in: model.browser.selectedSpaceID)
        XCTAssertNil(model.askSource(id))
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
        model.browser.updateSpaceAccessPolicy(.deviceOwnerAuthentication, in: model.browser.selectedSpaceID)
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
        let spaceAccess = BrowserSpaceAccessController(authenticator: TitleAuthenticator())
        browser.attachSpaceAccess(spaceAccess)
        return BrowserRootModel(
            browser: browser,
            pages: BrowserPagePool(browser: browser),
            chrome: BrowserChromeState(),
            spaceAccess: spaceAccess,
            windowState: nil, startupBehavior: .lastActiveTab,
            persistedSidebarWidth: BrowserChromeLayout.sidebarIdealWidth
        )
    }

    private final class TitleAuthenticator: BrowserDeviceAuthenticating {
        func authenticate(reason: String) async throws -> Bool { true }
    }
}
