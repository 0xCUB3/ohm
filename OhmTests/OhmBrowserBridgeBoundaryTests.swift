import AppKit
import WebKit
import XCTest

@testable import Ohm

/// What Ask's agents may reach through the browser bridge: the person's own unlocked Spaces, never a locked Space's tabs or a
/// private window's, and never Ohm's password suggestions.
@MainActor
final class OhmBrowserBridgeBoundaryTests: XCTestCase {
    // MARK: - Static Variables

    private static let signInAddress = URL(string: "https://login.ohm.test/")!
    private static let signInDocument = """
        <!doctype html>
        <style>input { display: block; width: 220px; height: 32px; margin: 12px; }</style>
        <form onsubmit="event.preventDefault()">
          <input id="email" aria-label="Email" autocomplete="username">
          <input id="password" aria-label="Password" type="password" autocomplete="current-password">
          <button>Sign In</button>
        </form>
        """

    // MARK: - Actions - Locked Spaces

    /// A Space that locks takes its tabs out of every listing and refuses
    /// every way to read or act on one, whichever ID the agent kept.
    func testTheBridgeRefusesEveryToolOnALockedSpacesTab() async throws {
        let app = try BrowserMacApplication()
        let bridge = OhmOhmBrowserBridge(application: app)
        let space = try XCTUnwrap(app.browser.shownSpace)
        let tabID = try Self.openTab("https://locked.ohm.test/", in: space, of: app.browser)
        let listed = await bridge.listTabs(includePrivate: true)
        XCTAssertTrue(listed.contains { $0.id == tabID })

        app.browser.updateSpaceAccessPolicy(.deviceOwnerAuthentication, in: space.id)

        await assertOutOfReach(tabID, of: bridge)
        let spaces = await bridge.listSpaces()
        XCTAssertFalse(spaces.contains { $0.id == space.id })
        let before = space.tabs.models.map(\.id)
        await assertRefused("openTab") {
            _ = try await bridge.openTab(url: try Self.url("https://opened.ohm.test/"), background: false)
        }
        await assertRefused("vaultList") { _ = try await bridge.vaultList(origin: nil) }
        XCTAssertEqual(space.tabs.models.map(\.id), before)
    }

    // MARK: - Actions - Private windows

    /// A private window's tab is never listed, even to an agent that asks for
    /// private ones, and refuses every way to read or act on it.
    func testTheBridgeRefusesEveryToolOnAPrivateWindowsTab() async throws {
        let app = try BrowserMacApplication()
        let windows = BrowserMacWindows(application: app, engineHost: WebKitShellHost())
        let bridge = OhmOhmBrowserBridge(application: app)
        windows.openPrivateWindow()
        defer { app.closePrivateBrowsingWindow() }
        let privateSpace = try XCTUnwrap(app.privateBrowser.shownSpace)
        let tabID = try Self.openTab("https://private.ohm.test/", in: privateSpace, of: app.privateBrowser)

        await assertOutOfReach(tabID, of: bridge)
        let spaces = await bridge.listSpaces()
        XCTAssertFalse(spaces.contains { $0.id == privateSpace.id })
        let before = privateSpace.tabs.models.map(\.id)
        _ = try? await bridge.openTab(url: try Self.url("https://opened.ohm.test/"), background: false)
        XCTAssertEqual(
            privateSpace.tabs.models.map(\.id), before, "An agent's tab must never open in a private window.")
    }

    // MARK: - Actions - Password suggestions

    /// Only the person's own input opens Ohm's password suggestions or answers
    /// them. Ask's click and typing close the suggestions the person opened and
    /// open none of their own; the person's next focus opens them again.
    func testAsksInputNeverOpensPasswordSuggestionsButThePersonsStillDoes() async throws {
        let app = try BrowserMacApplication()
        let bridge = OhmOhmBrowserBridge(application: app)
        let space = try XCTUnwrap(app.browser.shownSpace)
        let (tabID, page) = try await signInPage(in: space, of: app)
        let outline = try await bridge.snapshot(tabID: tabID, interactiveOnly: true, showHidden: false, selector: nil)
            .tree
        let password = try XCTUnwrap(Self.ref(of: "Password", in: outline), outline)
        let email = try XCTUnwrap(Self.ref(of: "Email", in: outline), outline)

        // Each is checked on its own: an agent's input closes the suggestions
        // on show, so a later one would hide an earlier one's.
        for (ref, action, text) in [
            (password, "click", nil), (email, "type", "agent@example.com"), (password, "type", "x"),
        ] {
            try await waitUntil("the person's suggestions before \(action)") {
                try await focus("#email", in: page)
                return page.credentialFillRequest != nil
            }
            let acted = try await bridge.act(tabID: tabID, ref: ref, action: action, text: text)
            XCTAssertTrue(acted.ok, acted.detail)
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertNil(page.credentialFillRequest, "Ask's \(action) must not open Ohm's suggestions.")
        }
        let typed = try await page.webView.evaluateJavaScript("document.getElementById('email').value")
        XCTAssertEqual(typed as? String, "agent@example.com")
        try await waitUntil("the person's suggestions after Ask's input") {
            try await focus("#password", in: page)
            return page.credentialFillRequest != nil
        }
    }

    // MARK: - Mutators

    /// A tab of `space` showing the sign-in page, and its page.
    private func signInPage(in space: SpaceModel, of app: BrowserMacApplication) async throws -> (UUID, BrowserPage) {
        let tabID = try Self.openTab(Self.signInAddress.absoluteString, in: space, of: app.browser)
        let tab = try XCTUnwrap(space.tabs.model(tabID))
        let page = try XCTUnwrap(app.pages.agentPage(for: tab, in: space))
        page.webView.loadSimulatedRequest(URLRequest(url: Self.signInAddress), responseHTML: Self.signInDocument)
        try await waitUntil("the sign-in page") {
            let shown = try? await page.webView.evaluateJavaScript("document.getElementById('email') !== null")
            return shown as? Bool == true && !page.live.isLoading
        }
        return (tabID, page)
    }

    /// Fails the test unless `bridge` neither lists tab `tabID` nor lets any
    /// tool read or act on it.
    private func assertOutOfReach(
        _ tabID: UUID, of bridge: OhmOhmBrowserBridge, file: StaticString = #filePath, line: UInt = #line
    ) async {
        let listed = await bridge.listTabs(includePrivate: true)
        XCTAssertFalse(listed.contains { $0.id == tabID }, file: file, line: line)
        let active = await bridge.activeTabID()
        XCTAssertNotEqual(active, tabID, file: file, line: line)
        let closed = await bridge.closeTab(id: tabID)
        XCTAssertFalse(closed, file: file, line: line)
        let focused = await bridge.focusTab(id: tabID)
        XCTAssertFalse(focused, file: file, line: line)
        let switched = await bridge.switchEngine(tabID: tabID, compatibility: true)
        XCTAssertFalse(switched, file: file, line: line)
        let tools: [(String, () async throws -> Void)] = [
            (
                "snapshot",
                {
                    _ = try await bridge.snapshot(tabID: tabID, interactiveOnly: true, showHidden: false, selector: nil)
                }
            ),
            ("readPage", { _ = try await bridge.readPage(tabID: tabID) }),
            ("act", { _ = try await bridge.act(tabID: tabID, ref: "e1", action: "click", text: nil) }),
            ("navigate", { _ = try await bridge.navigate(tabID: tabID, action: "reload", url: nil) }),
            ("screenshot", { _ = try await bridge.screenshot(tabID: tabID, annotated: false) }),
            ("evaluateReadOnly", { _ = try await bridge.evaluateReadOnly(tabID: tabID, expression: "title") }),
            ("evaluateScript", { _ = try await bridge.evaluateScript(tabID: tabID, expression: "1") }),
            ("console", { _ = try await bridge.consoleEntries(tabID: tabID, level: nil, limit: 10, clear: false) }),
            (
                "network",
                {
                    _ = try await bridge.networkEntries(
                        tabID: tabID, statusMin: nil, urlContains: nil, limit: 10, clear: false)
                }
            ),
            ("vaultFill", { _ = try await bridge.vaultFill(tabID: tabID, credentialID: UUID()) }),
        ]
        for (name, run) in tools { await assertRefused(name, file: file, line: line, run) }
    }

    /// Fails the test unless `run` throws.
    private func assertRefused(
        _ name: String, file: StaticString = #filePath, line: UInt = #line, _ run: () async throws -> Void
    ) async {
        do {
            try await run()
            XCTFail("\(name) should be refused.", file: file, line: line)
        } catch {}
    }

    /// Focuses the field `selector` names as the person's own click would,
    /// which the page counts as theirs.
    private func focus(_ selector: String, in page: BrowserPage) async throws {
        _ = try await page.webView.callAsyncJavaScript(
            "const input = document.querySelector(selector); input.blur(); input.focus();",
            arguments: ["selector": selector], in: nil, contentWorld: .page)
    }

    private static func openTab(_ address: String, in space: SpaceModel, of browser: BrowserStore) throws -> UUID {
        try XCTUnwrap(browser.openNewTab(url: try url(address), in: space.id, selecting: true))
    }

    private static func url(_ address: String) throws -> URL { try XCTUnwrap(URL(string: address)) }

    /// The ref the outline gives the field named `name`, as in
    /// `[e2] textbox "Name"`.
    private static func ref(of name: String, in outline: String) -> String? {
        guard let line = outline.split(separator: "\n").first(where: { $0.contains("\"\(name)\"") }),
            let start = line.firstIndex(of: "["), let end = line[start...].firstIndex(of: "]")
        else { return nil }
        return String(line[line.index(after: start)..<end])
    }
}
