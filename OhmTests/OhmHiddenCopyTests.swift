import Network
import OhmAgentRuntime
import OhmPageProbe
import WebKit
import XCTest

@testable import Ohm

/// What an agent explores in a hidden copy stays out of everything the person sees, and out of reach where any page
/// of theirs would be.
@MainActor
final class OhmHiddenCopyTests: XCTestCase {
    // MARK: - Types

    /// The app without a window, in the Space it opens in.
    @MainActor
    struct Fixture {
        let application: BrowserMacApplication
        let space: SpaceModel

        init() throws {
            application = try BrowserMacApplication()
            space = try XCTUnwrap(application.browser.shownSpace)
        }
    }

    /// Serves one page to this process, since a copy loads its address afresh.
    final class Server: @unchecked Sendable {
        let listener: NWListener

        init(html: String) async throws {
            listener = try NWListener(using: .tcp, on: .any)
            let body = Data(html.utf8)
            listener.newConnectionHandler = { connection in
                connection.start(queue: .global())
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
                    let head =
                        "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                    connection.send(
                        content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
                }
            }
            listener.start(queue: .global())
            while listener.port == nil || listener.port == .any { try await Task.sleep(for: .milliseconds(5)) }
        }

        var url: URL { URL(string: "http://127.0.0.1:\(listener.port?.rawValue ?? 0)/page")! }
    }

    // MARK: - Tests

    func testACopyIsInNoTabListOrHistoryStaysReachableByItsIDAndClosesWithTheWork() async throws {
        let fixture = try Fixture()
        let browser = fixture.application.browser
        let bridge = OhmOhmBrowserBridge(application: fixture.application)
        let server = try await Server(
            html:
                "<title>Explored</title><main><p>Only the copy went here.</p><button onclick=\"document.title='Opened'\">More</button></main>"
        )
        defer { server.listener.cancel() }
        let tabs = fixture.space.tabs.models.map(\.id)
        let shown = browser.shownTab?.id
        let history = fixture.space.history.entries.count

        let copy = try await bridge.openHiddenCopy(of: server.url, like: nil)
        XCTAssertTrue(copy.isHiddenCopy)
        let read = try await bridge.readPage(tabID: copy.id)
        XCTAssertEqual(read.paragraphs, ["Only the copy went here."])
        let outline = try await bridge.snapshot(tabID: copy.id, interactiveOnly: true, showHidden: false, selector: nil)
        let button = try XCTUnwrap(outline.refs.first { $0.name == "More" })
        let clicked = try await bridge.act(tabID: copy.id, ref: button.raw, action: "click", text: nil)
        XCTAssertTrue(clicked.ok)
        let title = try await bridge.evaluateReadOnly(tabID: copy.id, expression: "title")
        XCTAssertEqual(title, "Opened")

        XCTAssertEqual(fixture.space.tabs.models.map(\.id), tabs)
        XCTAssertEqual(browser.shownTab?.id, shown)
        XCTAssertEqual(fixture.space.history.entries.count, history)

        bridge.release()
        let left = await bridge.listTabs(includePrivate: false).filter(\.isHiddenCopy)
        XCTAssertTrue(left.isEmpty)
    }

    /// A page an agent holds goes for good when it closes: its view leaves the stage's window, and both are freed.
    func testAPageAnAgentHoldsIsFreedWhenItCloses() async throws {
        let fixture = try Fixture()
        let bridge = OhmOhmBrowserBridge(application: fixture.application)
        let server = try await Server(html: "<main><p>Here for a moment.</p></main>")
        defer { server.listener.cancel() }
        for opensCopy in [false, true] {
            weak var view: NSView?
            weak var stage: NSWindow?
            weak var scripts: WKUserContentController?
            let known = Set(fixture.application.pages.livePages.map { ObjectIdentifier($0) })
            let tab =
                opensCopy
                ? try await bridge.openHiddenCopy(of: server.url, like: nil)
                : try await bridge.openTab(url: server.url, background: true)
            _ = try await bridge.snapshot(tabID: tab.id, interactiveOnly: true, showHidden: false, selector: nil)
            autoreleasepool {
                view = fixture.application.pages.livePages.first { !known.contains(ObjectIdentifier($0)) }?.nativeView
                stage = view?.window
                scripts = (view as? WKWebView)?.configuration.userContentController
            }
            XCTAssertNotNil(scripts)
            XCTAssertNotNil(stage, "The agent's page lives on a stage")
            let closed = await bridge.closeTab(id: tab.id)
            XCTAssertTrue(closed)
            XCTAssertNil(view?.window)
            // The test's own autorelease pool may hold the closed window until the test ends.
            try await waitUntil("the closed page's view and window to go") { view == nil && stage?.isVisible != true }
            try await waitUntil("the closed page's scripts to go") { scripts == nil }
        }
    }

    func testAPressWithoutKeysClicksNothingAndNoStepReachesAPageAfterItsTurn() async throws {
        let fixture = try Fixture()
        let bridge = OhmOhmBrowserBridge(application: fixture.application)
        let server = try await Server(
            html: "<title>Unpaid</title><button onclick=\"document.title='Paid'\">Place order</button>")
        defer { server.listener.cancel() }
        let tab = try await bridge.openTab(url: server.url, background: true)
        let outline = try await bridge.snapshot(tabID: tab.id, interactiveOnly: true, showHidden: false, selector: nil)
        let button = try XCTUnwrap(outline.refs.first { $0.name == "Place order" })
        for keys in [nil, "", "  "] as [String?] {
            _ = try? await bridge.act(tabID: tab.id, ref: button.raw, action: "press", text: keys)
        }
        let title = try await bridge.evaluateReadOnly(tabID: tab.id, expression: "title")
        XCTAssertEqual(title, "Unpaid")

        bridge.release()
        for action in ["click", "hover"] {
            do {
                _ = try await bridge.act(tabID: tab.id, ref: button.raw, action: action, text: nil)
                XCTFail("A step that outlives its turn reached the page")
            } catch {}
        }
        bridge.begin()
        let after = try await bridge.evaluateReadOnly(tabID: tab.id, expression: "title")
        XCTAssertEqual(after, "Unpaid")
        _ = await bridge.closeTab(id: tab.id)
    }

    func testNothingOpensForAConnectionThatIsOver() async throws {
        let fixture = try Fixture()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(AgentTabLifetime.immediately.rawValue, forKey: AgentTabLifetime.storageKey)
        fixture.application.agentTabCleanup = AgentTabCleanup(application: fixture.application, defaults: defaults)
        let bridge = OhmOhmBrowserBridge(application: fixture.application)
        let server = try await Server(html: "<main><p>Too late.</p></main>")
        defer { server.listener.cancel() }
        let before = fixture.space.tabs.models.map(\.id)
        // One is still loading as the connection ends, and one is asked for after.
        async let loading = bridge.openTab(url: server.url, background: true)
        await Task.yield()
        bridge.endConnection()
        _ = try? await loading
        _ = try? await bridge.openTab(url: server.url, background: true)
        _ = try? await bridge.openHiddenCopy(of: server.url, like: nil)
        XCTAssertEqual(fixture.space.tabs.models.map(\.id), before)
        let copies = await bridge.listTabs(includePrivate: false).filter(\.isHiddenCopy)
        XCTAssertTrue(copies.isEmpty)
    }

    func testALockedSpaceTakesNoCopyAndClosesTheReachOfOneItHad() async throws {
        let fixture = try Fixture()
        let bridge = OhmOhmBrowserBridge(application: fixture.application)
        let server = try await Server(html: "<main><p>Private to this Space.</p></main>")
        defer { server.listener.cancel() }
        let copy = try await bridge.openHiddenCopy(of: server.url, like: nil)
        fixture.application.browser.setSpaceLock(true, in: fixture.space.id)
        do {
            _ = try await bridge.readPage(tabID: copy.id)
            XCTFail("A copy in a locked Space should not be read.")
        } catch {}
        let listed = await bridge.listTabs(includePrivate: false)
        XCTAssertFalse(listed.contains { $0.id == copy.id })
        do {
            _ = try await bridge.openHiddenCopy(of: server.url, like: nil)
            XCTFail("A locked Space should take no copy.")
        } catch {}
        bridge.release()
    }

    /// A saved reply's places still lead to its own page, and only there.
    func testAReplysPlacesSurviveSavingAndNeverResolveToAnotherPage() throws {
        var turn = BrowserAskTurn(
            id: UUID(), prompt: "When?", reply: "At 25:01, or [here](#:~:text=the%20deck). Not 45:00.")
        turn.readPage = BrowserAskReadPage(
            address: "https://video.test/watch?v=abc", tabID: UUID(), spaceID: UUID(), mediaSeconds: 1860)
        let saved = try JSONDecoder().decode(BrowserAskTurn.self, from: JSONEncoder().encode(turn))
        XCTAssertEqual(
            saved.linkingPlaces(in: saved.reply),
            "At [25:01](https://video.test/watch?v=abc#t=1501), or [here](https://video.test/watch?v=abc#:~:text=the%20deck). Not 45:00."
        )

        let fixture = try Fixture()
        let bridge = OhmOhmBrowserBridge(application: fixture.application)
        let tabs = fixture.space.tabs.models.count
        let elsewhere = try XCTUnwrap(PageReference(link: XCTUnwrap(URL(string: "https://other.test/#t=5")), in: nil))
        XCTAssertFalse(
            bridge.open(
                elsewhere, from: BrowserAskReadPage(address: "https://video.test/watch?v=abc", tabID: nil, spaceID: nil)
            ))
        XCTAssertEqual(fixture.space.tabs.models.count, tabs)
    }

    /// A link in a reply opens here, next to the tab shown and in its Space, and behind it when asked; what isn't a web
    /// page is left to the system.
    func testARepliesLinkOpensInOhmBesideTheTabShown() throws {
        let fixture = try Fixture()
        let browser = fixture.application.browser
        let bridge = OhmOhmBrowserBridge(application: fixture.application)
        let first = try XCTUnwrap(browser.openNewTab(url: XCTUnwrap(URL(string: "https://first.test/"))))
        _ = browser.openNewTab(url: try XCTUnwrap(URL(string: "https://last.test/")))
        browser.selectTab(first)
        let order = { fixture.space.tabs.models.map(\.id) }
        let before = order()

        XCTAssertTrue(
            bridge.openLink(try XCTUnwrap(URL(string: "https://behind.test/")), from: nil, inBackground: true))
        XCTAssertEqual(browser.shownTab?.id, first)
        let behind = try XCTUnwrap(order().first { !before.contains($0) })
        XCTAssertEqual(fixture.space.tabs.model(behind)?.url, "https://behind.test/")

        XCTAssertTrue(
            bridge.openLink(try XCTUnwrap(URL(string: "https://front.test/")), from: nil, inBackground: false))
        let front = try XCTUnwrap(browser.shownTab)
        XCTAssertEqual(front.url, "https://front.test/")
        XCTAssertEqual(order().firstIndex(of: front.id), order().firstIndex(of: first).map { $0 + 1 })

        let count = order().count
        for other in ["mailto:someone@mail.test", "javascript:alert(1)", "file:///etc/hosts"] {
            XCTAssertFalse(bridge.openLink(try XCTUnwrap(URL(string: other)), from: nil, inBackground: false))
        }
        XCTAssertEqual(order().count, count)
        bridge.release()
    }

    /// Activity observation starts when an agent opens or touches a page, so
    /// errors thrown during initial load are present on the first console read.
    func testAgentPageCapturesLoadTimeConsoleErrorBeforeFirstRead() async throws {
        let fixture = try Fixture()
        let bridge = OhmOhmBrowserBridge(application: fixture.application)
        let server = try await Server(
            html: "<title>Broken</title><script>throw new Error('boot-boom');</script><main><p>Loaded</p></main>")
        defer { server.listener.cancel() }
        let tab = try await bridge.openTab(url: server.url, background: true)
        defer { bridge.release() }
        var captured = false
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            let entries = try await bridge.consoleEntries(tabID: tab.id, level: nil, limit: 20, clear: false)
            if entries.contains(where: { $0.message.contains("boot-boom") }) {
                captured = true
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(captured, "Expected initial load error to be recorded before the first browser_console read.")
        _ = await bridge.closeTab(id: tab.id)
    }

    func testLoadGateBoundsConcurrencyAndGlobalHiddenCopiesCapAcrossBridges() async throws {
        let gate = OhmHiddenCopies.LoadGate(limit: 2)
        var current = 0
        var peak = 0
        var completed = 0
        let tasks = (0..<8).map { _ in
            Task { @MainActor in
                try await gate.withSlot {
                    current += 1
                    peak = max(peak, current)
                    try await Task.sleep(for: .milliseconds(25))
                    current -= 1
                    completed += 1
                }
            }
        }
        for task in tasks { try await task.value }
        XCTAssertEqual(completed, 8)
        XCTAssertEqual(current, 0)
        XCTAssertLessThanOrEqual(peak, 2)

        // Cancelling a queued waiter must never starve later callers.
        let holder = Task { @MainActor in
            try await gate.withSlot { try await Task.sleep(for: .milliseconds(120)) }
        }
        let holder2 = Task { @MainActor in
            try await gate.withSlot { try await Task.sleep(for: .milliseconds(120)) }
        }
        try await Task.sleep(for: .milliseconds(15))
        let cancelled = Task { @MainActor in
            try await gate.withSlot { 1 }
        }
        try await Task.sleep(for: .milliseconds(15))
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            XCTFail("Expected cancelled waiter to throw CancellationError")
        } catch is CancellationError {}
        try await holder.value
        try await holder2.value
        let after = try await gate.withSlot { 42 }
        XCTAssertEqual(after, 42)

        // Multiple bridges share the global hidden-copy cap of 12 rather than multiplying per subagent.
        let fixture = try Fixture()
        let server = try await Server(html: "<main><p>Bounded</p></main>")
        defer { server.listener.cancel() }
        let bridges = (0..<6).map { _ in OhmOhmBrowserBridge(application: fixture.application) }
        defer { for bridge in bridges { bridge.release() } }
        for bridge in bridges {
            _ = try await bridge.openHiddenCopy(of: server.url, like: nil)
            _ = try await bridge.openHiddenCopy(of: server.url, like: nil)
            _ = try await bridge.openHiddenCopy(of: server.url, like: nil)
        }
        let totalLive = bridges.reduce(0) { $0 + $1.hiddenCopies.ids.count }
        XCTAssertLessThanOrEqual(totalLive, 12)
        XCTAssertGreaterThan(totalLive, 0)
    }
}
