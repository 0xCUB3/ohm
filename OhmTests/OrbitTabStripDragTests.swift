import AppKit
import XCTest

@testable import Ohm

/// Dragging a tab along a strip: which place it takes, that it stays there while the strip makes room, and that the core
/// puts it just where the strip showed it.
@MainActor
final class OrbitTabStripDragTests: XCTestCase {
    // MARK: - Types

    /// A strip of even tabs after its pins, laid out anew for each place the dragged one takes, as the view does.
    private struct Strip {
        var width: CGFloat = 1_000
        var pinLength: CGFloat = 37
        let pins: Int
        let tabs: Int

        func geometry(with place: OrbitTabStripPlace, canPin: Bool = true) -> OrbitTabStripGeometry {
            let pinCount = pins + (place.isPinned ? 1 : 0)
            let tabCount = tabs + (place.isPinned ? 0 : 1)
            let start = CGFloat(pinCount) * pinLength
            let share = (width - start - CGFloat(max(0, tabCount - 1))) / CGFloat(max(1, tabCount))
            return OrbitTabStripGeometry(
                width: width,
                pins: OrbitTabStripRow(
                    start: 0, lengths: Array(repeating: pinLength, count: pinCount), spacing: 0,
                    lifted: place.isPinned ? place.index : nil, places: canPin ? 0...pins : nil),
                tabs: OrbitTabStripRow(
                    start: start, lengths: Array(repeating: share, count: tabCount), spacing: 1,
                    lifted: place.isPinned ? nil : place.index, places: 0...tabs),
                menuLength: 0, viewport: start...width, pinLength: pinLength, tabLength: share)
        }

        /// Where the tab ends up with the pointer held still, once the strip has made room for it.
        func settled(
            at pointer: CGFloat, holding fraction: CGFloat, from place: OrbitTabStripPlace, canPin: Bool = true
        ) -> OrbitTabStripPlace? {
            var place = place
            for _ in 0..<4 {
                let next = geometry(with: place, canPin: canPin)
                    .place(at: pointer, holding: fraction, from: place, scroll: 0)
                guard let next else { return nil }
                if next == place { return place }
                place = next
            }
            return nil
        }
    }

    private final class PointedWindow: NSWindow {
        var pointer = NSPoint.zero
        override var mouseLocationOutsideOfEventStream: NSPoint { pointer }
    }

    // MARK: - Tests - Places

    /// The others part as the nearer edge crosses their middle, even beside one as long as the address field.
    func testATabChangesPlacesAtItsNeighborsMiddleWhicheverWayItComes() {
        func row(_ lengths: [CGFloat], lifted: Int) -> OrbitTabStripRow {
            OrbitTabStripRow(start: 10, lengths: lengths, spacing: 0, lifted: lifted, places: 0...2)
        }
        let before = row([100, 300, 60], lifted: 0)
        XCTAssertEqual(before.index(at: 10 + 149), 0)
        XCTAssertEqual(before.index(at: 10 + 151), 1)
        let after = row([300, 100, 60], lifted: 1)
        XCTAssertEqual(after.index(at: 10 + 151), 1, "Having just changed places it doesn't change back")
        XCTAssertEqual(after.index(at: 10 + 149), 0)
        XCTAssertEqual(after.index(at: 10 + 300 + 31), 2)
        XCTAssertEqual(after.index(at: -400), 0)
        XCTAssertEqual(after.index(at: 4_000), 2)
    }

    func testATabPickedUpAnywhereStaysInItsPlace() {
        for pins in [0, 1, 4] {
            for fraction in stride(from: CGFloat(0), through: 1, by: 0.05) {
                for isPinned in [true, false] {
                    let strip = Strip(pins: isPinned ? max(0, pins - 1) : pins, tabs: 3)
                    for index in 0...(isPinned ? strip.pins : strip.tabs) {
                        let place = OrbitTabStripPlace(isPinned: isPinned, index: index)
                        let geometry = strip.geometry(with: place)
                        let row = isPinned ? geometry.pins : geometry.tabs
                        let pointer = row.start(of: index) + fraction * row.lengths[index]
                        XCTAssertEqual(
                            strip.settled(at: pointer, holding: fraction, from: place), place,
                            "\(pins) pins, \(place) at \(fraction)")
                    }
                }
            }
        }
    }

    /// Making room moves the pins' edge and the tabs' lengths, which must never send the tab back again.
    func testADraggedTabNeverGoesBackAndForth() {
        for pins in [0, 1, 5] {
            for fraction in [CGFloat(0), 0.1, 0.5, 0.9, 1] {
                let strip = Strip(pins: pins, tabs: 4)
                var place = OrbitTabStripPlace(isPinned: false, index: 4)
                var changes = 0
                let sweep = Array(stride(from: CGFloat(1_000), through: -60, by: -1))
                for pointer in sweep + sweep.reversed() {
                    guard let next = strip.settled(at: pointer, holding: fraction, from: place) else {
                        return XCTFail("It changes places without an end at \(pointer), \(pins) pins")
                    }
                    if next.isPinned != place.isPinned { changes += 1 }
                    place = next
                }
                XCTAssertEqual(changes, 2, "It is pinned once and unpinned once, \(pins) pins at \(fraction)")
                XCTAssertFalse(place.isPinned)
            }
        }
    }

    func testATabCanBePinnedAnywhereAmongThePins() {
        let strip = Strip(pins: 3, tabs: 2)
        var seen: Set<Int> = []
        var place = OrbitTabStripPlace(isPinned: false, index: 0)
        for pointer in stride(from: CGFloat(300), through: 0, by: -1) {
            place = strip.settled(at: pointer, holding: 0.5, from: place) ?? place
            if place.isPinned { seen.insert(place.index) }
        }
        XCTAssertEqual(seen, [0, 1, 2, 3])
        let refused = strip.settled(at: 5, holding: 0.5, from: .init(isPinned: false, index: 1), canPin: false)
        XCTAssertEqual(refused, OrbitTabStripPlace(isPinned: false, index: 0), "What can't be pinned stays a tab")
    }

    func testBothWritingDirectionsTakeTheSamePlaces() {
        let strip = Strip(pins: 2, tabs: 3)
        let place = OrbitTabStripPlace(isPinned: false, index: 1)
        let geometry = strip.geometry(with: place)
        for x in stride(from: CGFloat(0), through: strip.width, by: 7) {
            let left = geometry.leading(of: x, in: .leftToRight)
            let right = geometry.leading(of: strip.width - x, in: .rightToLeft)
            XCTAssertEqual(
                geometry.place(at: left, holding: 0.5, from: place, scroll: 0),
                geometry.place(at: right, holding: 0.5, from: place, scroll: 0))
        }
    }

    /// Pins in the compact strip are of two lengths, as the open one has the address.
    func testAnOpenPinInTheCompactStripChangesPlacesAndLeavesThePins() {
        let plan = OrbitCompactStripPlan(
            room: 900, center: 450, tabWidth: 280, pinCount: 3, isPinOpen: true, tabCount: 2, agentsWidth: 0,
            isAgentOpen: false)
        guard let pins = plan.pins, let tabs = plan.tabs else { return XCTFail("Both are on show") }
        XCTAssertLessThan(pins.upperBound, tabs.lowerBound)
        let tile = OrbitCompactTabLayout.height
        let geometry = OrbitTabStripGeometry(
            width: 900,
            pins: OrbitTabStripRow(
                start: pins.lowerBound, lengths: [tile, plan.openWidth, tile], spacing: OrbitTabStripLayout.spacing,
                lifted: 1, places: 0...2),
            tabs: OrbitTabStripRow(
                start: tabs.lowerBound, lengths: [200, 200], spacing: OrbitTabStripLayout.spacing, lifted: nil,
                places: 0...2),
            menuLength: 0, viewport: tabs, pinLength: plan.openWidth, tabLength: plan.openWidth)
        let place = OrbitTabStripPlace(isPinned: true, index: 1)
        let center = geometry.pins.start(of: 1) + plan.openWidth / 2
        func moved(by distance: CGFloat) -> OrbitTabStripPlace? {
            geometry.place(at: center + distance, holding: 0.5, from: place, scroll: 0)
        }
        XCTAssertEqual(moved(by: 0), place)
        XCTAssertEqual(moved(by: tile * 0.6), OrbitTabStripPlace(isPinned: true, index: 2))
        XCTAssertEqual(moved(by: -tile * 0.6), OrbitTabStripPlace(isPinned: true, index: 0))
        XCTAssertEqual(moved(by: 400)?.isPinned, false)
    }

    // MARK: - Tests - Core

    func testTheCorePutsATabWhereTheStripShowedIt() throws {
        let folder = FolderState.Seed(title: "Work", location: .current)
        let model = makeModel(
            [
                tab("p1", .pinned), tab("p2", .pinned), tab("a"), tab("b", folder: folder.id),
                tab("c", folder: folder.id),
            ]
                + [tab("d")], folders: [folder])
        let count = try strip(of: model).entries.count
        for name in ["a", "b", "d", "p1"] {
            for isPinned in [false, true] {
                for index in 0..<(isPinned ? 2 : count) {
                    let strip = try strip(of: model)
                    let id = try XCTUnwrap(id(name, in: strip.space))
                    var lift = try XCTUnwrap(strip.lifting(id, canPin: true))
                    lift.place = OrbitTabStripPlace(isPinned: isPinned, index: index)
                    let shown = strip.holding(lift)
                    let gap = try XCTUnwrap(shown.gap(for: lift))
                    _ = model.browser.placeTabs([id], at: gap, matching: .init(space: strip.space))
                    let after = try self.strip(of: model)
                    XCTAssertEqual(names(after), names(shown), "\(name) to \(index), pinned: \(isPinned)")
                }
            }
        }
    }

    func testASplitMovesWholeAndAStartPageStaysLast() throws {
        let group = UUID()
        let model = makeModel([
            tab("a"), tab("left", split: group), tab("right", split: group), tab("b"),
        ])
        let strip = try strip(of: model)
        let left = try XCTUnwrap(id("left", in: strip.space))
        var lift = try XCTUnwrap(strip.lifting(left, canPin: true))
        XCTAssertFalse(lift.canPin)
        XCTAssertEqual(strip.places(for: lift), 0...2)
        lift.place = OrbitTabStripPlace(isPinned: false, index: 2)
        let gap = try XCTUnwrap(strip.holding(lift).gap(for: lift))
        XCTAssertTrue(
            model.browser.placeTabs(lift.entry.tabs.map(\.id), at: gap, matching: .init(space: strip.space)))
        XCTAssertEqual(names(try self.strip(of: model)).tabs, [["a"], ["b"], ["left", "right"]])

        model.browser.openNewTab()
        let opened = try self.strip(of: model)
        let start = try XCTUnwrap(opened.entries.last)
        XCTAssertTrue(start.tabs[0].isStartPage)
        XCTAssertEqual(
            opened.places(for: try XCTUnwrap(opened.lifting(start.id, canPin: true))), 3...3)
        let first = try XCTUnwrap(opened.lifting(opened.entries[0].id, canPin: true))
        XCTAssertEqual(opened.places(for: first), 0...2)
    }

    // MARK: - Tests - Input

    func testAPressIsAClickUntilThePointerMovesAndEscapePutsTheTabBack() throws {
        let model = makeModel([tab("a"), tab("b"), tab("c")])
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 32), styleMask: .borderless, backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let view = try XCTUnwrap(window.contentView)
        let drag = OrbitTabStripDrag()
        drag.attach(to: view)
        defer { drag.finish() }
        func show() throws {
            let content = try strip(of: model)
            let place = drag.lift?.place ?? .init(isPinned: false, index: 2)
            drag.show(
                .init(
                    model: model, windows: nil, closeHold: OrbitTabCloseHold(), direction: .leftToRight,
                    content: content, pinIDs: [], geometry: Strip(width: 600, pins: 0, tabs: 2).geometry(with: place),
                    scrollTabs: { _ in }))
        }
        func send(_ type: NSEvent.EventType, x: CGFloat) throws {
            drag.handle(try mouse(type, x: x, in: window))
            try show()
            drag.takePlace()
        }
        let space = try strip(of: model).space
        let first = try XCTUnwrap(space.shownTab(try XCTUnwrap(id("a", in: space))))
        var clicks = 0
        func press() throws {
            try show()
            drag.press(first, with: try mouse(.leftMouseDown, x: 100, in: window)) { clicks += 1 }
        }

        try press()
        try send(.leftMouseDragged, x: 102)
        try send(.leftMouseUp, x: 102)
        XCTAssertEqual(clicks, 1)
        XCTAssertNil(drag.lift)

        try press()
        try send(.leftMouseDragged, x: 320)
        XCTAssertEqual(drag.pointer, 320, "The tab is just where the pointer holds it")
        XCTAssertEqual(drag.lift?.place, OrbitTabStripPlace(isPinned: false, index: 1))
        XCTAssertEqual(
            names(try strip(of: model)).tabs, [["a"], ["b"], ["c"]], "The core hears of it once it is let go")
        XCTAssertTrue(drag.handle(try key(53, in: window)))
        try send(.leftMouseUp, x: 320)
        XCTAssertEqual(names(try strip(of: model)).tabs, [["a"], ["b"], ["c"]])

        try press()
        try send(.leftMouseDragged, x: 320)
        try send(.leftMouseUp, x: 320)
        XCTAssertEqual(names(try strip(of: model)).tabs, [["b"], ["a"], ["c"]])
        XCTAssertEqual(clicks, 1, "A drag selects nothing")
    }

    /// What another window or Space drags in lands where the strip made room for it, and nowhere if it goes on.
    func testATabFromAnotherSpaceArrivesWhereTheStripMadeRoom() throws {
        let model = makeModel([tab("a"), tab("b"), tab("c")], beside: [tab("x")])
        let window = PointedWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 32), styleMask: .borderless, backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let drag = OrbitTabStripDrag()
        drag.attach(to: try XCTUnwrap(window.contentView))
        defer { drag.finish() }
        let other = try XCTUnwrap(model.browser.spaceModels.last)
        let item = BrowserTabDragItem(
            tabID: try XCTUnwrap(id("x", in: other)), spaceID: other.id, profileID: other.profileID)
        drag.show(
            .init(
                model: model, windows: nil, closeHold: OrbitTabCloseHold(), direction: .leftToRight,
                content: try strip(of: model), pinIDs: [],
                geometry: Strip(width: 600, pins: 0, tabs: 3).geometry(with: .init(isPinned: false, index: 0)),
                scrollTabs: { _ in }))

        window.pointer = NSPoint(x: 300, y: 16)
        XCTAssertTrue(drag.hover(item))
        let place = try XCTUnwrap(drag.lift?.place)
        drag.unhover()
        XCTAssertNil(drag.lift)
        XCTAssertEqual(names(try strip(of: model)).tabs, [["a"], ["b"], ["c"]])

        XCTAssertTrue(drag.drop(item))
        var expected = [["a"], ["b"], ["c"]]
        expected.insert(["x"], at: place.index)
        XCTAssertEqual(names(try strip(of: model)).tabs, expected)
        XCTAssertNil(id("x", in: other))
        XCTAssertNil(drag.lift)
    }

    // MARK: - Actions - Fixtures

    private func tab(
        _ name: String, _ placement: Ohm.TabPlacement = .current, folder: UUID? = nil, split: UUID? = nil
    ) -> TabState.Seed {
        var tab = TabState.Seed(title: name, url: URL(string: "https://\(name).test")!, placement: placement)
        tab.folderID = folder
        tab.splitGroupID = split
        return tab
    }

    private func makeModel(
        _ tabs: [TabState.Seed], folders: [FolderState.Seed] = [], beside others: [TabState.Seed] = []
    ) -> BrowserRootModel {
        let space = SpaceState.Seed(name: "Work", symbol: "circle", accent: .indigo, folders: folders, tabs: tabs)
        let other = SpaceState.Seed(name: "Home", symbol: "circle", accent: .indigo, folders: [], tabs: others)
        let browser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: others.isEmpty ? [space] : [space, other]))
        browser.selectSpace(space.id)
        browser.selectTab(tabs.first { $0.placement == .current }?.id ?? tabs[0].id)
        return BrowserRootModel(
            browser: browser, pages: BrowserPagePool(browser: browser), chrome: BrowserChromeState(),
            spaceAccess: BrowserSpaceAccessController(core: browser.core, authenticator: DeviceOwner()),
            windowState: nil, startupBehavior: .lastActiveTab)
    }

    private func strip(of model: BrowserRootModel) throws -> OrbitTabStripModel {
        try XCTUnwrap(OrbitTabStripModel.make(in: model, ask: nil, cache: OrbitTabStripCache()))
    }

    private func names(_ strip: OrbitTabStripModel) -> Names {
        Names(pins: strip.pins.map(\.title), tabs: strip.entries.map { $0.tabs.map(\.title) })
    }

    private struct Names: Equatable {
        let pins: [String]
        let tabs: [[String]]
    }

    private func id(_ name: String, in space: SpaceModel) -> UUID? {
        space.tabs.models.first { $0.title == name }?.id
    }

    private func mouse(_ type: NSEvent.EventType, x: CGFloat, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.mouseEvent(
                with: type, location: NSPoint(x: x, y: 16), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0))
    }

    private func key(_ code: UInt16, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
    }
}
