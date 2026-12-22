import AppKit
import XCTest

@testable import Ohm

@MainActor
final class BrowserToolbarArrangementTests: XCTestCase {
    private let space = NSToolbarItem.Identifier.space.rawValue
    private let flexible = NSToolbarItem.Identifier.flexibleSpace.rawValue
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

    /// Ask's part of the toolbar never becomes part of the person's order, whatever they do while it is open.
    func testAskLeavesTheOrderAlone() {
        let order = ["history", flexible, "location", flexible, "ask", space, "share", "newTab"]
        let open = BrowserToolbarArrangement.dividing(order, room: true)
        XCTAssertEqual(
            open,
            [
                "history", flexible, "location", flexible, space, "share", "newTab", divider, "ask.history", "ask.new",
                "ask.more", flexible, "ask",
            ])
        XCTAssertEqual(BrowserToolbarArrangement.items(in: open, keeping: order), order)
        XCTAssertEqual(
            BrowserToolbarArrangement.items(in: open.filter { $0 != "history" }, keeping: order),
            order.filter { $0 != "history" })
        var moved = open.filter { $0 != "share" }
        moved.insert("share", at: 0)
        XCTAssertEqual(
            BrowserToolbarArrangement.items(in: moved, keeping: order),
            ["share", "history", flexible, "location", flexible, "ask", space, "newTab"])
        XCTAssertEqual(
            BrowserToolbarArrangement.items(in: open.dropLast(), keeping: order), order.filter { $0 != "ask" })
        XCTAssertEqual(
            BrowserToolbarArrangement.dividing(["location", "share"], room: false), ["location", "share", divider])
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
        @MainActor var names: [String]? { window.toolbar?.itemIdentifiers.map(\.rawValue) }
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
