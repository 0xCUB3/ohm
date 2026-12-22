import AppKit
import XCTest

@testable import Ohm

@MainActor
final class BrowserToolbarArrangementTests: XCTestCase {
    private let space = NSToolbarItem.Identifier.space.rawValue
    private let flexible = NSToolbarItem.Identifier.flexibleSpace.rawValue
    private let sidebarDivider = NSToolbarItem.Identifier.sidebarTrackingSeparator.rawValue
    private let divider = NSToolbarItem.Identifier.inspectorTrackingSeparator.rawValue

    private func arrangement(order: [String]?, hidden: [String]? = []) throws -> (
        BrowserToolbarArrangement, UserDefaults
    ) {
        let name = "toolbar.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        defaults.set(order, forKey: "ohm.toolbar.order")
        defaults.set(hidden, forKey: "ohm.toolbar.hiddenItems")
        return (BrowserToolbarArrangement(defaults: defaults), defaults)
    }

    /// What an earlier Ohm kept still holds: its order and spaces, what the person took out, and nothing of Ask's.
    func testAnArrangementKeptByAnEarlierVersionHolds() throws {
        let (kept, _) = try arrangement(
            order: [
                "blocking", flexible, "history", "location", space, "newTab", "share", divider, "ask.history", "ask",
                "share", "unknown",
            ], hidden: ["sidebar", "spaces", "share", "downloads", "activity"])
        XCTAssertEqual(
            kept.items(showing: []), ["blocking", flexible, "history", "location", space, "askTab", "newTab", "ask"])
        let (untouched, _) = try arrangement(order: nil, hidden: ["share"])
        XCTAssertEqual(untouched.items(showing: []), BrowserToolbarArrangement.initial.filter { $0 != "share" })
    }

    /// Each window shows its own Space's icons, and arranging one leaves the places of the others'.
    func testExtensionIconsKeepTheirPlaces() throws {
        let (shared, defaults) = try arrangement(
            order: ["extension.a", "location", "extension.b", "share", "newTab"],
            hidden: ["sidebar", "spaces", "history", "blocking", "downloads", "activity", "askTab", "ask"])
        XCTAssertEqual(
            shared.items(showing: ["extension.b", "extension.new"]),
            ["location", "extension.b", "extension.new", "share", "newTab"])
        shared.keep(["newTab", "location", "extension.new", "extension.b"])
        XCTAssertEqual(shared.items(showing: []), ["newTab", "location"])
        XCTAssertEqual(
            shared.items(showing: ["extension.a", "extension.b", "extension.new"]),
            ["extension.a", "newTab", "location", "extension.new", "extension.b"])
        XCTAssertEqual(
            BrowserToolbarArrangement(defaults: defaults).items(showing: ["extension.a"]),
            ["extension.a", "newTab", "location"])
    }

    /// Ohm's arrangement put the button that opens Ask before New Tab. Who never changed it gets the new one;
    /// anyone else's stays, and so does the old one where the person has made it since.
    func testOnlyOhmsOwnFormerArrangementMoves() throws {
        let former = [
            "sidebar", "spaces", space, "history", space, "blocking", flexible, "location", flexible, "extension.a",
            "downloads", "share", "activity", "askTab", "ask", "newTab",
        ]
        let hidden = ["share"]
        let (moved, defaults) = try arrangement(order: former.filter { $0 != "share" }, hidden: hidden)
        XCTAssertEqual(
            moved.items(showing: []), BrowserToolbarArrangement.initial.filter { $0 != "share" })
        XCTAssertEqual(moved.items(showing: ["extension.a"]).suffix(2), [space, "ask"])

        moved.keep(former.filter { $0 != "share" })
        XCTAssertEqual(
            BrowserToolbarArrangement(defaults: defaults).items(showing: ["extension.a"]),
            former.filter { $0 != "share" })

        var own = former
        own.swapAt(0, 1)
        let (kept, _) = try arrangement(order: own)
        XCTAssertEqual(kept.items(showing: ["extension.a"]), own)
    }

    /// The panes' parts of the toolbar never become part of the person's order, whatever they do while one is open.
    func testPanesLeaveTheOrderAlone() {
        let ask = ["ask.history", "ask.new", "ask.more"]
        for order in [
            ["sidebar", "history", flexible, "location", flexible, "share", "newTab", space, "ask"],
            ["history", "sidebar", "location", "newTab", "share", flexible, "ask"],
            ["history", flexible, "location", flexible, "ask", space, "share", "newTab"],
            ["sidebar", "location", "share"],
        ] {
            for shown in [
                BrowserToolbarArrangement.dividing(order, besideAsk: false, showingAskItems: false),
                BrowserToolbarArrangement.dividing(order, besideAsk: true, showingAskItems: false),
                BrowserToolbarArrangement.dividing(order, besideAsk: true, showingAskItems: true),
            ] {
                XCTAssertEqual(BrowserToolbarArrangement.items(in: shown, keeping: order), order)
                let without = shown.filter { $0 != "share" }
                XCTAssertEqual(
                    BrowserToolbarArrangement.items(in: without, keeping: order), order.filter { $0 != "share" })
            }
        }
        // The button that opens Ask keeps its place: at the far end where it is last, else among the others.
        XCTAssertEqual(
            BrowserToolbarArrangement.dividing(
                ["sidebar", "location", "newTab", space, "ask"], besideAsk: true, showingAskItems: true),
            [flexible, "sidebar", sidebarDivider, "location", "newTab", divider] + ask + [flexible, "ask"])
        XCTAssertEqual(
            BrowserToolbarArrangement.dividing(["location", "ask", "newTab"], besideAsk: true, showingAskItems: true),
            [sidebarDivider, "location", "ask", "newTab", divider] + ask)
    }

    /// Measured in Safari, whose field is 41% of the window and stops shrinking at 256 points.
    func testTheAddressFieldIsAsWideAsSafaris() {
        let safari: KeyValuePairs<CGFloat, CGFloat> = [1440: 591, 1200: 492, 1000: 410, 900: 369, 800: 328, 600: 256]
        for (window, field) in safari {
            XCTAssertEqual(BrowserToolbarState.fieldWidth(besidePageOf: window), field)
        }
        // Beside a pane it shrinks only once nothing but the sidebar's button and the overflow menu are left.
        XCTAssertEqual(BrowserToolbarState.fieldWidth(besidePageOf: 420), 228)
        XCTAssertEqual(BrowserToolbarState.fieldWidth(besidePageOf: 244, besideSidebar: true), 172)
        // With Ask open the page never gets that narrow.
        for besideSidebar in [false, true] {
            let page = BrowserToolbarState.minimumPageWidth(besideSidebar: besideSidebar)
            XCTAssertEqual(BrowserToolbarState.fieldWidth(besidePageOf: page, besideSidebar: besideSidebar), 256)
        }
    }

    /// Tabs stay around the page's middle while they are comfortable, then use the room on one side, and never
    /// leave what the buttons left them. A small change of the room or of the tabs is a small change of the strip.
    func testACompactStripLeavesTheMiddleOnlyForRoom() {
        func span(_ room: ClosedRange<CGFloat>, _ center: CGFloat, _ comfortable: CGFloat) -> ClosedRange<CGFloat> {
            BrowserToolbarState.stripSpan(in: room, around: center, comfortable: comfortable, most: 2000)
        }
        XCTAssertEqual(span(345...1270, 720, 500), 345...1095)
        XCTAssertEqual(span(345...936, 530, 368), 345...715)
        XCTAssertEqual(span(345...936, 530, 500), 345...845)
        XCTAssertEqual(span(345...936, 530, 1500), 345...936)
        XCTAssertEqual(span(100...700, 500, 500), 200...700)
        XCTAssertEqual(
            BrowserToolbarState.stripSpan(in: 345...1270, around: 720, comfortable: 260, most: 624), 408...1032)
        // A room whose middle lies outside it, as beside a wide group of buttons.
        XCTAssertEqual(span(600...800, 500, 300), 600...800)

        var last = span(345...1270, 720, 700)
        for step in 1...540 {
            let next = span(345...(1270 - CGFloat(step)), 720 - CGFloat(step) / 2, 700)
            XCTAssertLessThanOrEqual(abs(next.lowerBound - last.lowerBound), 1)
            XCTAssertLessThanOrEqual(abs(next.upperBound - last.upperBound), 1)
            last = next
        }
    }

    /// AppKit fills a new toolbar with the default items first, which must not replace what the person kept.
    /// Neither a launch nor a new window writes anything; only the person does.
    func testOnlyThePersonWritesTheArrangement() async throws {
        let order = [
            "blocking", flexible, "history", "spaces", "location", space, "newTab", "share", flexible, "ask",
        ]
        let hidden = ["activity", "askTab", "downloads", "sidebar", "spaces"]
        let (kept, defaults) = try arrangement(order: order, hidden: hidden)
        let first = try openWindow(following: kept)
        try await settle()
        let second = try openWindow(following: kept)
        try await settle()

        let shown = order.filter { $0 != "spaces" }
        for window in [first, second] { XCTAssertEqual(window.names, shown) }
        XCTAssertEqual(defaults.stringArray(forKey: "ohm.toolbar.order"), order)
        XCTAssertEqual(defaults.stringArray(forKey: "ohm.toolbar.hiddenItems"), hidden)

        first.window.toolbar?.removeItem(identifier: .init("share"))
        try await settle()
        let changed = shown.filter { $0 != "share" }
        for window in [first, second] { XCTAssertEqual(window.names, changed) }
        XCTAssertEqual(defaults.stringArray(forKey: "ohm.toolbar.order"), changed)
        XCTAssertEqual(defaults.stringArray(forKey: "ohm.toolbar.hiddenItems"), (hidden + ["share"]).sorted())
    }

    func testANewInstallWritesNothing() async throws {
        let (kept, defaults) = try arrangement(order: nil, hidden: nil)
        let window = try openWindow(following: kept)
        try await settle()
        XCTAssertEqual(window.names, BrowserToolbarArrangement.initial)
        XCTAssertNil(defaults.object(forKey: "ohm.toolbar.order"))
        XCTAssertNil(defaults.object(forKey: "ohm.toolbar.hiddenItems"))
    }

    private struct OpenWindow {
        let window: NSWindow
        let toolbar: BrowserWindowToolbar
        /// The person's items in the toolbar.
        @MainActor var names: [String]? {
            window.toolbar.map {
                BrowserToolbarArrangement.items(in: $0.itemIdentifiers.map(\.rawValue), keeping: [])
            }
        }
    }

    private func openWindow(following arrangement: BrowserToolbarArrangement) throws -> OpenWindow {
        let tab = TabState.Seed(title: "Tab", url: URL(string: "https://toolbar.ohm.test"), placement: .current)
        let space = SpaceState.Seed(name: "Test", symbol: "circle", accent: .indigo, folders: [], tabs: [tab])
        let browser = BrowserStore.hostingPages(SessionState.Seed(spaces: [space]))
        let access = BrowserSpaceAccessController(authenticator: Authenticator())
        browser.attachSpaceAccess(access)
        let model = BrowserRootModel(
            browser: browser, pages: BrowserPagePool(browser: browser), chrome: BrowserChromeState(),
            spaceAccess: access, windowState: nil, startupBehavior: .lastActiveTab,
            persistedSidebarWidth: BrowserChromeLayout.sidebarIdealWidth)
        let state = BrowserToolbarState(
            model: model, agentBeads: OrbitAgentBeadsController(), askHeader: OrbitAskHeader())
        state.style = .items
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 600),
            styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let toolbar = BrowserWindowToolbar(state: state, arrangement: arrangement)
        toolbar.attach(to: window)
        return OpenWindow(window: window, toolbar: toolbar)
    }

    /// The toolbar keeps a change, and follows one, on the turns after it.
    private func settle() async throws { try await Task.sleep(for: .milliseconds(200)) }

    private final class Authenticator: BrowserDeviceAuthenticating {
        func authenticate(reason: String) async throws -> Bool { true }
    }
}
