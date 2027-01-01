import AppKit
import XCTest

@testable import Ohm

@MainActor
final class BrowserToolbarArrangementTests: XCTestCase {
    private let space = NSToolbarItem.Identifier.space.rawValue
    private let flexible = NSToolbarItem.Identifier.flexibleSpace.rawValue
    private let divider = BrowserToolbarArrangement.askDivider

    private func arrangement(order: [String]?, hidden: [String]? = [], version: Int = 0) throws -> (
        BrowserToolbarArrangement, UserDefaults
    ) {
        let name = "toolbar.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        defaults.set(order, forKey: "ohm.toolbar.order")
        defaults.set(hidden, forKey: "ohm.toolbar.hiddenItems")
        defaults.set(version, forKey: "ohm.toolbar.version")
        return (BrowserToolbarArrangement(defaults: defaults), defaults)
    }

    /// What an earlier Ohm kept still holds: its order and spaces, what the person took out, and nothing of Ask's or of
    /// what Ohm no longer has.
    func testAnArrangementKeptByAnEarlierVersionHolds() throws {
        let (kept, _) = try arrangement(
            order: [
                "sidebar", "blocking", flexible, "history", "location", space, "newTab", "share", divider,
                "ask.history", "ask", "share", "unknown",
            ], hidden: ["spaces", "share", "downloads", "activity"])
        XCTAssertEqual(
            kept.items(showing: []), ["blocking", flexible, "history", "location", space, "newTab", "ask"])
        let (untouched, _) = try arrangement(order: nil, hidden: ["share"])
        XCTAssertEqual(untouched.items(showing: []), BrowserToolbarArrangement.initial.filter { $0 != "share" })
    }

    /// Each window shows its own Space's icons, and arranging one leaves the places of the others'.
    func testExtensionIconsKeepTheirPlaces() throws {
        let (shared, defaults) = try arrangement(
            order: ["extension.a", "location", "extension.b", "share", "newTab"],
            hidden: ["spaces", "history", "blocking", "downloads", "activity", "askTab", "ask"])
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

    /// Ohm's arrangements had two buttons for Ask, first before New Tab. Who never changed them gets the new one, with
    /// one button; anyone else's stays, and so does an old one where the person has made it since.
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
            former.filter { !["sidebar", "share"].contains($0) })

        let second = Array(former.dropLast(2)) + ["newTab", space, "ask"]
        let (cleaned, _) = try arrangement(order: second, version: 2)
        XCTAssertEqual(cleaned.items(showing: []), BrowserToolbarArrangement.initial)
        XCTAssertEqual(cleaned.items(showing: []).filter { $0.hasPrefix("ask") }, ["ask"])

        // The button that opens Ask in a tab stays with whoever took the other one out, or adds it back.
        let (tabOnly, _) = try arrangement(order: second.dropLast(2), hidden: ["ask"], version: 2)
        XCTAssertEqual(tabOnly.items(showing: ["extension.a"]), Array(second.dropFirst().dropLast(2)))
        let (added, _) = try arrangement(order: second, version: 3)
        XCTAssertEqual(added.items(showing: ["extension.a"]), Array(second.dropFirst()))

        var own = former
        own.swapAt(1, 3)
        let (kept, _) = try arrangement(order: own)
        XCTAssertEqual(kept.items(showing: ["extension.a"]), Array(own.dropFirst()))
    }

    /// The panes' parts of the toolbar never become part of the person's order, whatever they do while one is open.
    func testPanesLeaveTheOrderAlone() {
        let ask = ["ask.history", "ask.new", "ask.expand", "ask.more"]
        for order in [
            ["history", flexible, "location", flexible, "share", "newTab", space, "ask"],
            ["history", "location", "newTab", "share", flexible, "ask"],
            ["history", flexible, "location", flexible, "ask", space, "share", "newTab"],
            ["location", "share"],
        ] {
            for shown in [
                BrowserToolbarArrangement.dividing(order, besideAsk: false),
                BrowserToolbarArrangement.dividing(order, besideAsk: true),
            ] {
                XCTAssertEqual(BrowserToolbarArrangement.items(in: shown, keeping: order), order)
                let without = shown.filter { $0 != "share" }
                XCTAssertEqual(
                    BrowserToolbarArrangement.items(in: without, keeping: order), order.filter { $0 != "share" })
            }
        }
        // The pill that opens Ask keeps its place: at the far end where it is last, else among the others. It opens Ask
        // in a tab too, so that button only shows without it there.
        XCTAssertEqual(
            BrowserToolbarArrangement.dividing(["location", "newTab", space, "ask"], besideAsk: true),
            ["location", "newTab", divider]
                + ask.filter { $0 != "ask.expand" } + [flexible, "ask"])
        XCTAssertEqual(
            BrowserToolbarArrangement.dividing(["location", "ask", "newTab"], besideAsk: true),
            ["location", "ask", "newTab", divider] + ask)
    }

    /// AppKit fills a new toolbar with the default items first, which must not replace what the person kept.
    /// Neither a launch nor a new window writes anything; only the person does.
    func testOnlyThePersonWritesTheArrangement() async throws {
        let order = [
            "blocking", flexible, "history", "spaces", "location", space, "newTab", "share", flexible, "ask",
        ]
        let hidden = ["activity", "askTab", "downloads", "spaces"]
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

    /// The toolbar takes its place for Ask as the sidebar starts to slide. None of that is the person's doing, and it
    /// goes back where the sidebar never gets there.
    func testASlideOfAskLeavesTheArrangementAlone() async throws {
        let order = ["history", flexible, "location", flexible, "share", space, "ask"]
        let hidden = ["activity", "askTab", "blocking", "downloads", "newTab", "spaces"]
        let (kept, defaults) = try arrangement(order: order, hidden: hidden)
        let window = try openWindow(following: kept)
        try await settle()
        let toolbar = try XCTUnwrap(window.window.toolbar)

        window.toolbar.askSlides(to: 380)
        XCTAssertEqual(
            toolbar.itemIdentifiers.map(\.rawValue), BrowserToolbarArrangement.dividing(order, besideAsk: true))
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(toolbar.itemIdentifiers.map(\.rawValue), order)
        XCTAssertEqual(defaults.stringArray(forKey: "ohm.toolbar.order"), order)
        XCTAssertEqual(defaults.stringArray(forKey: "ohm.toolbar.hiddenItems"), hidden)
    }

    func testANewInstallWritesNothing() async throws {
        let (kept, defaults) = try arrangement(order: nil, hidden: nil)
        let window = try openWindow(following: kept)
        try await settle()
        XCTAssertEqual(window.names, BrowserToolbarArrangement.initial)
        // Customize Toolbar still offers what no toolbar starts with.
        let toolbar = try XCTUnwrap(window.window.toolbar)
        XCTAssertTrue(window.toolbar.toolbarAllowedItemIdentifiers(toolbar).contains(.init("askTab")))
        XCTAssertNil(defaults.object(forKey: "ohm.toolbar.order"))
        XCTAssertNil(defaults.object(forKey: "ohm.toolbar.hiddenItems"))
    }

    /// Vertical tabs have a toolbar of their own over the page: arranging it leaves the other layouts' alone, and the
    /// button that opens the sidebar stays in front of it, whatever the person takes out.
    func testVerticalTabsKeepAnArrangementOfTheirOwn() async throws {
        let (top, defaults) = try arrangement(order: nil, hidden: nil)
        let sidebar = BrowserToolbarArrangement(
            defaults: defaults, key: "ohm.toolbar.sidebar", initial: BrowserToolbarArrangement.sidebarInitial)
        let window = try openWindow(following: top, sidebar: sidebar, layout: .vertical)
        try await settle()
        XCTAssertEqual(window.names, BrowserToolbarArrangement.sidebarInitial)
        let toolbar = try XCTUnwrap(window.window.toolbar)
        let allowed = window.toolbar.toolbarAllowedItemIdentifiers(toolbar)
        for name in ["spaces", "blocking", "downloads", "activity", "askTab", "newTab"] {
            XCTAssertTrue(allowed.contains(.init(name)), name)
        }

        toolbar.removeItem(identifier: .init("share"))
        toolbar.removeItem(identifier: .init(BrowserToolbarArrangement.sidebarToggle))
        try await settle()
        let changed = BrowserToolbarArrangement.sidebarInitial.filter { $0 != "share" }
        XCTAssertEqual(window.names, changed)
        XCTAssertEqual(
            toolbar.itemIdentifiers.prefix(BrowserToolbarArrangement.sidebarItems.count).map(\.rawValue),
            BrowserToolbarArrangement.sidebarItems)
        XCTAssertEqual(defaults.stringArray(forKey: "ohm.toolbar.sidebar.order"), changed)
        XCTAssertNil(defaults.object(forKey: "ohm.toolbar.order"))

        window.toolbar.state.layout = .standard
        try await settle()
        XCTAssertEqual(toolbar.itemIdentifiers.map(\.rawValue), BrowserToolbarArrangement.initial)
        XCTAssertNil(defaults.object(forKey: "ohm.toolbar.order"))
        window.toolbar.state.layout = .vertical
        try await settle()
        XCTAssertEqual(window.names, changed)
    }

    /// A change belongs to the layout it was made in, even where the person picks another before it is kept: right after
    /// it, or with Customize Toolbar still open.
    func testAChangeStaysWithItsLayoutAcrossASwitch() async throws {
        for (from, to, customizes) in [
            (BrowserTabLayout.vertical, BrowserTabLayout.standard, false), (.standard, .vertical, false),
            (.vertical, .standard, true),
        ] {
            let (top, defaults) = try arrangement(order: nil, hidden: nil)
            let sidebar = BrowserToolbarArrangement(
                defaults: defaults, key: "ohm.toolbar.sidebar", initial: BrowserToolbarArrangement.sidebarInitial)
            let window = try openWindow(following: top, sidebar: sidebar, layout: from)
            try await settle()
            let toolbar = try XCTUnwrap(window.window.toolbar)
            if customizes {
                // A window that isn't up never gets its sheet.
                window.window.alphaValue = 0
                window.window.orderBack(nil)
                toolbar.runCustomizationPalette(nil)
                try await settle()
                XCTAssertTrue(toolbar.customizationPaletteIsRunning)
            }
            toolbar.removeItem(identifier: .init("share"))
            window.toolbar.state.layout = to
            if customizes {
                try await settle()
                let sheet = try XCTUnwrap(window.window.attachedSheet)
                window.window.endSheet(sheet)
            }
            try await settle()

            let (edited, other) = from.showsSidebar ? (sidebar, top) : (top, sidebar)
            XCTAssertEqual(edited.order, edited.initial.filter { $0 != "share" })
            XCTAssertEqual(other.order, other.initial)
            XCTAssertNil(defaults.object(forKey: to.showsSidebar ? "ohm.toolbar.sidebar.order" : "ohm.toolbar.order"))
            XCTAssertEqual(window.names, other.initial)
            window.window.close()
        }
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

    private func openWindow(
        following arrangement: BrowserToolbarArrangement, sidebar: BrowserToolbarArrangement = .sidebar,
        layout: BrowserTabLayout = .standard
    ) throws -> OpenWindow {
        let tab = TabState.Seed(title: "Tab", url: URL(string: "https://toolbar.ohm.test"), placement: .current)
        let space = SpaceState.Seed(name: "Test", symbol: "circle", accent: .indigo, folders: [], tabs: [tab])
        let browser = BrowserStore.hostingPages(SessionState.Seed(spaces: [space]))
        let access = BrowserSpaceAccessController(core: browser.core, authenticator: DeviceOwner())
        let model = BrowserRootModel(
            browser: browser, pages: BrowserPagePool(browser: browser), chrome: BrowserChromeState(),
            spaceAccess: access, windowState: nil, startupBehavior: .lastActiveTab)
        let state = BrowserToolbarState(
            model: model, agentBeads: OrbitAgentBeadsController(), askHeader: OrbitAskHeader())
        state.isShown = true
        state.layout = layout
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 600),
            styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let toolbar = BrowserWindowToolbar(state: state, arrangement: arrangement, sidebarArrangement: sidebar)
        toolbar.attach(to: window)
        return OpenWindow(window: window, toolbar: toolbar)
    }

    /// The toolbar keeps a change, and follows one, on the turns after it.
    private func settle() async throws { try await Task.sleep(for: .milliseconds(200)) }
}
