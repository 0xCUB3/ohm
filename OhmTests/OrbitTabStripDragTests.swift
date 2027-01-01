import AppKit
import SwiftUI
import UniformTypeIdentifiers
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
                refusesPins: !canPin, menuLength: 0, viewport: start...width, pinLength: pinLength, tabLength: share)
        }

        /// Where the tab ends up with the pointer held still, once the strip has made room for it.
        func settled(
            at pointer: CGFloat, holding fraction: CGFloat, from start: OrbitTabStripPlace, canPin: Bool = true
        ) -> OrbitTabStripPlace? {
            var place = start
            for _ in 0..<4 {
                let next = geometry(with: place, canPin: canPin)
                    .place(at: pointer, holding: fraction, from: place, home: start, scroll: 0)
                guard let next else { return nil }
                if next == place { return place }
                place = next
            }
            return nil
        }
    }

    /// A pointer on a strip of `model`'s, which is drawn only when `show` is called.
    @MainActor
    private final class Hand {
        let drag = OrbitTabStripDrag()
        let window: PointedWindow
        private(set) var clicks = 0
        /// The open tabs as the strip was last drawn.
        private(set) var order: [UUID] = []
        private let compact: Bool
        private let width: CGFloat
        private let coordinator: BrowserMacWindowCoordinator?
        private var content: OrbitTabStripModel?

        init(
            on model: BrowserRootModel, compact: Bool = false, width: CGFloat = 600,
            coordinator: BrowserMacWindowCoordinator? = nil
        ) throws {
            self.compact = compact
            self.width = width
            self.coordinator = coordinator
            window = PointedWindow(
                contentRect: NSRect(x: 0, y: 0, width: width, height: 32), styleMask: .borderless,
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            drag.attach(to: try XCTUnwrap(window.contentView))
            drag.isButtonDown = { true }
            try show(model)
        }

        func show(_ model: BrowserRootModel) throws {
            let cache = OrbitTabStripCache()
            let content = try XCTUnwrap(OrbitTabStripModel.make(in: model, ask: nil, cache: cache))
            let inline = OrbitTopbarView.usesCompactToolbar(in: model, layout: compact ? .compact : .standard)
            self.content = content
            order = content.listing.ids
            drag.show(
                .init(
                    model: model, windows: nil, coordinator: coordinator, closeHold: OrbitTabCloseHold(),
                    direction: .leftToRight, content: content, isCompactFallback: compact && !inline,
                    metrics: OrbitTabStripMetrics(
                        isCompact: inline, width: width, center: width / 2, tabWidth: 280, heldCount: nil,
                        cache: cache),
                    scrollTabs: { _ in }))
        }

        func press(_ name: String, at x: CGFloat) throws {
            let tabs = try XCTUnwrap(content).entries.flatMap(\.tabs)
            let tab = try XCTUnwrap(tabs.first { $0.title == name })
            drag.press(tab, with: try mouse(.leftMouseDown, x: x)) { [weak self] in self?.clicks += 1 }
        }

        func send(_ type: NSEvent.EventType, x: CGFloat) throws { drag.handle(try mouse(type, x: x)) }

        func mouse(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat = 16, flags: NSEvent.ModifierFlags = []) throws
            -> NSEvent
        {
            try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x, y: y), modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0))
        }

        func host(_ row: some View) {
            let host = DragHost(rootView: row.frame(width: width, height: 32))
            window.contentView = host
            drag.attach(to: host)
            window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
            window.orderBack(nil)
            window.contentView?.layoutSubtreeIfNeeded()
        }

        func hostSidebarTab(_ tab: TabStateModel, in space: SpaceModel, model: BrowserRootModel) {
            if tab.placement == .pinned {
                host(OrbitFavoriteTile(height: 32, tab: tab, space: space, model: model, isActive: false))
            } else if let group = tab.splitGroupID {
                host(
                    OrbitInlineSplitTabRowView(
                        members: space.tabs.models.filter { $0.splitGroupID == group }, space: space,
                        model: model, layoutMode: .sidebar, selectedTabID: model.browser.shownTab?.id))
            } else {
                host(OrbitTabRowView(tab: tab, space: space, model: model, layoutMode: .sidebar, isActive: false))
            }
        }

        func dragAndRelease(at x: CGFloat, y: CGFloat = 16, flags: NSEvent.ModifierFlags = []) throws
            -> BrowserTabDragItem
        {
            window.dragged = nil
            try deliver(.leftMouseDragged, at: x, y: y, flags: flags)
            try deliver(.leftMouseUp, at: x, y: y, flags: flags)
            let writer = try XCTUnwrap(window.dragged?.item as? any NSPasteboardWriting)
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            XCTAssertTrue(board.writeObjects([writer]))
            let data = try XCTUnwrap(board.data(forType: NSPasteboard.PasteboardType(UTType.json.identifier)))
            return try JSONDecoder().decode(BrowserTabDragItem.self, from: data)
        }

        func deliver(_ type: NSEvent.EventType, at x: CGFloat, y: CGFloat = 16, flags: NSEvent.ModifierFlags = [])
            throws
        {
            NSApp.postEvent(try mouse(type, x: x, y: y, flags: flags), atStart: true)
            let event = try XCTUnwrap(
                NSApp.nextEvent(
                    matching: NSEvent.EventTypeMask(rawValue: 1 << type.rawValue),
                    until: .now + 1, inMode: .default, dequeue: true))
            NSApp.sendEvent(event)
        }

        func key(_ code: UInt16) throws -> NSEvent {
            try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: "",
                    charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
        }
    }

    /// Capture the real pasteboard writer before AppKit starts waiting for a physical mouse-up.
    private final class DragHost<Content: View>: NSHostingView<Content> {
        @available(macOS 27, *)
        override func beginDraggingSession(
            items: [NSDraggingItem], gesture: NSGestureRecognizer, source: any NSDraggingSource
        ) -> NSDraggingSession? {
            (window as? PointedWindow)?.dragged = items.first
            return nil
        }

        override func beginDraggingSession(
            with items: [NSDraggingItem], event: NSEvent, source: any NSDraggingSource
        ) -> NSDraggingSession {
            guard let window = window as? PointedWindow else { preconditionFailure("Missing test window") }
            return window.beginDraggingSession(items: items, event: event, source: source)
        }
    }

    /// The event-based AppKit API requires a session even when no drag manager is running.
    private final class DragSession: NSDraggingSession {
        @MainActor static let stub = DragSession()

        override var animatesToStartingPositionsOnCancelOrFail: Bool {
            get { false }
            set {}
        }
    }

    private final class PointedWindow: NSWindow {
        var pointer = NSPoint.zero
        var dragged: NSDraggingItem?
        override var mouseLocationOutsideOfEventStream: NSPoint { pointer }

        override func beginDraggingSession(
            items: [NSDraggingItem], event: NSEvent, source: any NSDraggingSource
        ) -> NSDraggingSession {
            dragged = items.first
            let session = DragSession.stub
            source.draggingSession?(session, endedAt: .zero, operation: .move)
            return session
        }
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
        let last = OrbitTabStripPlace(isPinned: false, index: 2)
        XCTAssertEqual(
            strip.settled(at: 5, holding: 0.5, from: last, canPin: false), last,
            "Held over full pins it goes back to its own place, not to the first one")
    }

    func testBothWritingDirectionsTakeTheSamePlaces() {
        let strip = Strip(pins: 2, tabs: 3)
        let place = OrbitTabStripPlace(isPinned: false, index: 1)
        let geometry = strip.geometry(with: place)
        let metrics = metrics(strip.width)
        for x in stride(from: CGFloat(0), through: strip.width, by: 7) {
            let left = metrics.leading(of: x, in: .leftToRight)
            let right = metrics.leading(of: strip.width - x, in: .rightToLeft)
            XCTAssertEqual(
                geometry.place(at: left, holding: 0.5, from: place, home: place, scroll: 0),
                geometry.place(at: right, holding: 0.5, from: place, home: place, scroll: 0))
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
            refusesPins: false, menuLength: 0, viewport: tabs, pinLength: plan.openWidth, tabLength: plan.openWidth)
        let place = OrbitTabStripPlace(isPinned: true, index: 1)
        let center = geometry.pins.start(of: 1) + plan.openWidth / 2
        func moved(by distance: CGFloat) -> OrbitTabStripPlace? {
            geometry.place(at: center + distance, holding: 0.5, from: place, home: place, scroll: 0)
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

    func testPressSelectsBeforeTheStripRedrawsAndEscapeKeepsThatSelection() throws {
        for compact in [false, true] {
            let model = makeModel([tab("p", .pinned), tab("a"), tab("b")])
            let hand = try Hand(on: model, compact: compact)
            defer { hand.drag.finish() }
            let content = try strip(of: model)
            let pin = try XCTUnwrap(content.pins.first)
            let tab = try XCTUnwrap(content.entries.last?.tabs.first)
            var clicks = 0
            hand.drag.press(tab, with: try hand.mouse(.leftMouseDown, x: 480)) {
                clicks += 1
                OrbitTabActions.select(tab: tab, model: model)
            }
            XCTAssertEqual(model.browser.shownTab?.id, tab.id)
            XCTAssertEqual(model.pages.activeTabID, tab.id)
            try hand.show(model)
            try hand.send(.leftMouseDragged, x: 484)
            XCTAssertTrue(hand.drag.isLifted(tab.id))
            XCTAssertTrue(hand.drag.handle(try hand.key(53)))
            try hand.send(.leftMouseUp, x: 484)
            XCTAssertEqual(try tabs(of: model), ["a", "b"])
            XCTAssertEqual(model.browser.shownTab?.id, tab.id)
            XCTAssertEqual(clicks, 1)

            hand.drag.press(pin, with: try hand.mouse(.leftMouseDown, x: 16)) {
                clicks += 1
                OrbitTabActions.select(tab: pin, model: model)
            }
            XCTAssertEqual(model.browser.shownTab?.id, pin.id)
            try hand.show(model)
            try hand.send(.leftMouseUp, x: 16)
            XCTAssertEqual(clicks, 2)
            guard compact else { continue }

            hand.drag.press(pin, with: try hand.mouse(.leftMouseDown, x: 16)) { model.chrome.openLocation() }
            XCTAssertFalse(model.chrome.isCommandPalettePresented)
            try hand.send(.leftMouseDragged, x: 20)
            try hand.send(.leftMouseUp, x: 20)
            XCTAssertFalse(model.chrome.isCommandPalettePresented)
            hand.drag.press(pin, with: try hand.mouse(.leftMouseDown, x: 16)) { model.chrome.openLocation() }
            XCTAssertFalse(model.chrome.isCommandPalettePresented)
            try hand.send(.leftMouseUp, x: 16)
            XCTAssertTrue(model.chrome.isCommandPalettePresented)
        }
    }

    func testCompactKeepsTheStripForADragIntoOrOutOfASplit() throws {
        let group = UUID()
        let model = makeModel([tab("single"), tab("left", split: group), tab("right", split: group)])
        let hand = try Hand(on: model, compact: true)
        defer { hand.drag.finish() }
        let space = try XCTUnwrap(model.browser.shownSpace)
        for (name, x) in [("left", CGFloat(400)), ("single", CGFloat(100))] {
            let before = try XCTUnwrap(model.browser.shownTab)
            let target = try XCTUnwrap(space.tabs.models.first { $0.title == name })
            func press() throws {
                hand.drag.press(target, with: try hand.mouse(.leftMouseDown, x: x)) {
                    OrbitTabActions.select(tab: target, model: model)
                }
                XCTAssertEqual(model.browser.shownTab?.id, before.id)
            }
            try press()
            try hand.send(.leftMouseDragged, x: x + 4)
            let lifted = try XCTUnwrap(hand.drag.lift)
            XCTAssertTrue(lifted.entry.tabs.contains { $0.id == target.id })
            XCTAssertTrue(hand.drag.handle(try hand.key(53)))
            try hand.send(.leftMouseUp, x: x + 4)
            XCTAssertEqual(model.browser.shownTab?.id, before.id)
            try press()
            try hand.send(.leftMouseUp, x: x)
            XCTAssertEqual(model.browser.shownTab?.id, target.id)
            try hand.show(model)
        }
    }

    func testTearingOffATabRestoresThePageItCanJoin() throws {
        for compact in [false, true] {
            let model = makeModel([tab("a"), tab("b")])
            let hand = try Hand(on: model, compact: compact)
            hand.host(Color.clear)
            defer { hand.window.close() }
            let space = try XCTUnwrap(model.browser.shownSpace)
            let original = try XCTUnwrap(model.browser.shownTab)
            let dragged = try XCTUnwrap(space.tabs.models.last)
            hand.drag.press(dragged, with: try hand.mouse(.leftMouseDown, x: 470)) {
                OrbitTabActions.select(tab: dragged, model: model)
            }
            XCTAssertEqual(model.browser.shownTab?.id, dragged.id)
            try hand.show(model)
            let item = try hand.dragAndRelease(at: 470, y: -40)
            XCTAssertEqual(item.tabID, dragged.id)
            let target = try XCTUnwrap(model.browser.shownTab)
            XCTAssertEqual(target.id, original.id)
            XCTAssertEqual(model.pages.activeTabID, original.id)
            XCTAssertTrue(model.browser.canJoinSplit(item, joining: target.id))
        }
    }

    func testSidebarPressSelectsAndSwiftUIStillStartsTheDrag() throws {
        let group = UUID()
        for name in ["row", "favorite", "left"] {
            let model = makeModel([
                tab("a"), tab("favorite", .pinned), tab("row"), tab("left", split: group), tab("right", split: group),
            ])
            let space = try XCTUnwrap(model.browser.shownSpace)
            let original = try XCTUnwrap(model.browser.shownTab)
            let dragged = try XCTUnwrap(space.tabs.models.first { $0.title == name })
            let hand = try Hand(on: model, width: 240)
            defer { hand.window.close() }
            hand.hostSidebarTab(dragged, in: space, model: model)
            try hand.deliver(.leftMouseDown, at: 60)
            XCTAssertEqual(model.browser.shownTab?.id, dragged.id, name)
            hand.window.contentView?.layoutSubtreeIfNeeded()
            let item = try hand.dragAndRelease(at: 95)
            XCTAssertEqual(item.tabID, dragged.id, name)
            let target = try XCTUnwrap(model.browser.shownTab)
            XCTAssertEqual(target.id, original.id, name)
            XCTAssertEqual(model.pages.activeTabID, original.id, name)
            if dragged.placement == .current, dragged.splitGroupID == nil {
                XCTAssertTrue(model.browser.canJoinSplit(item, joining: target.id))
            }
        }
    }

    func testModifiedSidebarClicksSelectRowsAndFavoritesOnRelease() throws {
        for placement: Ohm.TabPlacement in [.current, .pinned] {
            let model = makeModel([tab("a"), tab("b", placement)])
            let space = try XCTUnwrap(model.browser.shownSpace)
            let original = try XCTUnwrap(model.browser.shownTab)
            let target = try XCTUnwrap(space.tabs.models.first { $0.title == "b" })
            let hand = try Hand(on: model, width: 240)
            defer { hand.window.close() }
            hand.hostSidebarTab(target, in: space, model: model)
            for flags: NSEvent.ModifierFlags in [.command, .shift, .option] {
                OrbitTabActions.select(tab: original, model: model)
                try hand.deliver(.leftMouseDown, at: 60, flags: flags)
                XCTAssertEqual(model.browser.shownTab?.id, original.id)
                try hand.deliver(.leftMouseUp, at: 60, flags: flags)
                XCTAssertEqual(model.browser.shownTab?.id, target.id, "\(placement), \(flags)")
                XCTAssertEqual(model.pages.activeTabID, target.id)
            }
        }
    }

    func testModifiedDragDoesNotRestoreThePageFromAnEarlierClick() throws {
        let model = makeModel([tab("a"), tab("b")])
        let space = try XCTUnwrap(model.browser.shownSpace)
        let tab = try XCTUnwrap(space.tabs.models.last)
        let hand = try Hand(on: model, width: 240)
        defer { hand.window.close() }
        hand.hostSidebarTab(tab, in: space, model: model)
        try hand.deliver(.leftMouseDown, at: 60)
        try hand.deliver(.leftMouseUp, at: 60)
        XCTAssertEqual(model.browser.shownTab?.id, tab.id)
        try hand.deliver(.leftMouseDown, at: 60, flags: .option)
        let item = try hand.dragAndRelease(at: 95, flags: .option)
        XCTAssertEqual(item.tabID, tab.id)
        XCTAssertEqual(model.browser.shownTab?.id, tab.id)
    }

    func testModifiedClicksAndMenuPressesDoNotSelectOnPress() throws {
        let model = makeModel([tab("a"), tab("b")])
        let hand = try Hand(on: model)
        defer { hand.drag.finish() }
        let tab = try XCTUnwrap(strip(of: model).entries.last?.tabs.first)
        for flags: NSEvent.ModifierFlags in [.command, .shift, .option] {
            var clicked = false
            hand.drag.press(tab, with: try hand.mouse(.leftMouseDown, x: 480, flags: flags)) { clicked = true }
            XCTAssertFalse(clicked)
            try hand.send(.leftMouseUp, x: 480)
            XCTAssertTrue(clicked)
        }
        XCTAssertFalse(OrbitTabPress.selectsOnPress(try hand.mouse(.leftMouseDown, x: 480, flags: .control)))
        XCTAssertFalse(OrbitTabPress.selectsOnPress(try hand.mouse(.rightMouseDown, x: 480)))
        XCTAssertFalse(OrbitTabPress.selectsOnPress(try hand.mouse(.otherMouseDown, x: 480)))
    }

    func testSidebarSelectsOnPressButLeavesTheAccessoryButtonsAlone() throws {
        final class Player: BrowserMediaSessionCommandEndpoint {
            var isMuted = false

            func setMediaSessionMuted(_ muted: Bool, documentIdentifier: String) { isMuted = muted }
        }

        let sessions = BrowserMediaSessionStore()
        let model = makeModel([tab("a"), tab("b")], mediaSessions: sessions)
        let space = try XCTUnwrap(model.browser.shownSpace)
        let tab = try XCTUnwrap(space.tabs.models.last)
        let hand = try Hand(on: model)
        let window = hand.window
        defer { window.close() }
        let player = Player()
        let owner = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        sessions.receive(
            BrowserMediaSessionPageEvent(
                documentIdentifier: "music", sequence: 1, location: "https://b.test", isInvalidated: false,
                hasActiveSession: true, title: nil, artist: nil, album: nil, artworkData: nil,
                playbackState: .playing, isAudible: true, isMuted: false, availableActions: [.pause]),
            owner: owner, fallbackTitle: nil, endpoint: player)

        _ = try XCTUnwrap(OrbitTabAudioButton(pages: model.pages, matching: owner))
        // Both accessories lie over the button that selects the tab.
        let row = Button {
            OrbitTabActions.select(tab: tab, model: model)
        } label: {
            Color.clear.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(
            OrbitTabBehavior(tab: tab, space: space, model: model, isSelected: false, isInStrip: false) { audio in
                HStack {
                    audio?.frame(width: 32)
                    Spacer()
                    BrowserTabCloseButton(tab: tab, space: space, model: model, height: 32)
                }
            })
        hand.host(row)
        try hand.deliver(.leftMouseDown, at: 16)
        try hand.deliver(.leftMouseUp, at: 16)
        XCTAssertTrue(player.isMuted)
        XCTAssertNotEqual(model.browser.shownTab?.id, tab.id)
        try hand.deliver(.leftMouseDown, at: 300)
        XCTAssertEqual(model.browser.shownTab?.id, tab.id)
        try hand.deliver(.leftMouseUp, at: 300)
        model.browser.selectTab(try XCTUnwrap(space.tabs.models.first?.id))
        try hand.deliver(.leftMouseDown, at: 584)
        XCTAssertNotEqual(model.browser.shownTab?.id, tab.id)
        try hand.deliver(.leftMouseUp, at: 584)
        XCTAssertNil(space.shownTab(tab.id))
    }

    func testAPressIsAClickUntilThePointerMovesAndEscapePutsTheTabBack() throws {
        let model = makeModel([tab("a"), tab("b"), tab("c")])
        let hand = try Hand(on: model)
        defer { hand.drag.finish() }

        try hand.press("a", at: 100)
        try hand.send(.leftMouseDragged, x: 102)
        try hand.send(.leftMouseUp, x: 102)
        XCTAssertEqual(hand.clicks, 1)
        XCTAssertNil(hand.drag.lift)

        try hand.press("a", at: 100)
        try hand.send(.leftMouseDragged, x: 320)
        XCTAssertEqual(hand.drag.pointer, 320, "The tab is just where the pointer holds it")
        XCTAssertEqual(hand.drag.lift?.place, OrbitTabStripPlace(isPinned: false, index: 1))
        XCTAssertEqual(try tabs(of: model), ["a", "b", "c"], "The core hears of it once it is let go")
        XCTAssertTrue(hand.drag.handle(try hand.key(53)))
        try hand.send(.leftMouseUp, x: 320)
        XCTAssertEqual(try tabs(of: model), ["a", "b", "c"])

        try hand.press("a", at: 100)
        try hand.send(.leftMouseDragged, x: 320)
        try hand.send(.leftMouseUp, x: 320)
        XCTAssertEqual(try tabs(of: model), ["b", "a", "c"])
        XCTAssertEqual(hand.clicks, 1, "Dragging the selected tab never clicks it")
    }

    /// The strip isn't drawn between any of these, as it isn't for a quick hand.
    func testAQuickDragLandsWhereItWasLetGo() throws {
        let model = makeModel([tab("p", .pinned), tab("a"), tab("b"), tab("c")])
        let hand = try Hand(on: model)
        defer { hand.drag.finish() }
        try hand.press("a", at: 100)
        try hand.send(.leftMouseDragged, x: 110)
        try hand.send(.leftMouseUp, x: 590)
        XCTAssertEqual(try tabs(of: model), ["b", "c", "a"])

        try hand.show(model)
        try hand.press("a", at: 500)
        try hand.send(.leftMouseUp, x: 4)
        XCTAssertEqual(names(try strip(of: model)), Names(pins: ["a", "p"], tabs: [["b"], ["c"]]))
    }

    func testFullPinsSendATabBackToItsOwnPlace() throws {
        let pins = (1...Ohm.TabPlacement.pinnedCapacity).map { tab("p\($0)", .pinned) }
        let model = makeModel(pins + [tab("a"), tab("b"), tab("c")])
        let hand = try Hand(on: model, width: 1_200)
        defer { hand.drag.finish() }
        try hand.press("c", at: 1_100)
        for x in stride(from: CGFloat(1_060), through: 60, by: -40) { try hand.send(.leftMouseDragged, x: x) }
        XCTAssertEqual(hand.drag.lift?.place, OrbitTabStripPlace(isPinned: false, index: 2))
        try hand.send(.leftMouseUp, x: 60)
        XCTAssertEqual(try tabs(of: model), ["a", "b", "c"])
        XCTAssertEqual(try strip(of: model).pins.count, pins.count)
    }

    /// A strip so narrow that every pin is in the menu still has them.
    func testFullPinsInTheirMenuSendATabBackToo() throws {
        let pins = (1...Ohm.TabPlacement.pinnedCapacity).map { tab("p\($0)", .pinned) }
        let model = makeModel(pins + [tab("a"), tab("b")])
        let hand = try Hand(on: model, width: 180)
        defer { hand.drag.finish() }
        try hand.press("b", at: 160)
        try hand.send(.leftMouseDragged, x: 20)
        XCTAssertEqual(hand.drag.lift?.place, OrbitTabStripPlace(isPinned: false, index: 1))
        try hand.send(.leftMouseUp, x: 20)
        XCTAssertEqual(try tabs(of: model), ["a", "b"])
    }

    /// Nothing says the mouse went up, so the frames that scroll the tabs have to notice.
    func testADragWhoseReleaseWasMissedEndsByItself() throws {
        let model = makeModel([tab("a"), tab("b"), tab("c")])
        let hand = try Hand(on: model)
        defer { hand.drag.finish() }
        try hand.press("a", at: 100)
        try hand.send(.leftMouseDragged, x: 320)
        for _ in 0..<10 { hand.drag.followFrame() }
        XCTAssertEqual(hand.drag.lift?.place?.index, 1, "It lasts as long as the button is down")

        hand.drag.isButtonDown = { false }
        hand.drag.followFrame()
        XCTAssertTrue(hand.drag.isTracking, "The release may be on its way to the app")
        for _ in 0..<5 { hand.drag.followFrame() }
        XCTAssertFalse(hand.drag.isTracking)
        try hand.send(.leftMouseUp, x: 320)
        XCTAssertEqual(try tabs(of: model), ["a", "b", "c"])
    }

    func testADragNobodyFinishesMovesNothing() async throws {
        let model = makeModel([tab("a"), tab("b"), tab("c")], locks: true)
        let space = try XCTUnwrap(model.browser.shownSpace)
        let unlocked = await model.spaceAccess.unlock(space)
        XCTAssertTrue(unlocked)
        let hand = try Hand(on: model)
        let elsewhere = try Hand(on: model)
        defer { hand.drag.finish() }
        let interruptions: [(String, () throws -> Void)] = [
            (
                "Its window is no longer key",
                { NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: hand.window) }
            ),
            (
                "Another app is in front",
                { NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp) }
            ),
            (
                "The mouse went up in another window",
                { hand.drag.handle(try elsewhere.mouse(.leftMouseUp, x: 320)) }
            ),
            ("Its Space locked", { model.spaceAccess.lock(space.id) }),
        ]
        for (reason, interrupt) in interruptions {
            try hand.press("a", at: 100)
            try hand.send(.leftMouseDragged, x: 320)
            XCTAssertEqual(hand.drag.lift?.place?.index, 1, reason)
            XCTAssertTrue(hand.drag.isTracking, reason)
            try interrupt()
            try hand.send(.leftMouseUp, x: 320)
            XCTAssertFalse(hand.drag.isTracking, reason)
            XCTAssertEqual(space.sidebar.section(.current).rows.map(\.id), hand.order, reason)
        }

        try hand.press("b", at: 300)
        XCTAssertFalse(hand.drag.isTracking)
        XCTAssertEqual(hand.clicks, 0, "A locked Space cannot select a tab on press")
        let again = await model.spaceAccess.unlock(space)
        XCTAssertTrue(again)
        try hand.press("a", at: 100)
        try hand.send(.leftMouseDragged, x: 320)
        model.browser.closeTab(try XCTUnwrap(id("a", in: space)))
        hand.drag.endIfGone()
        XCTAssertNil(hand.drag.lift)
        XCTAssertFalse(hand.drag.isTracking)
        try hand.send(.leftMouseUp, x: 320)
        XCTAssertEqual(try tabs(of: model), ["b", "c"])
    }

    // MARK: - Tests - Arriving

    /// What another Space drags in has its room at once, lands there, and nowhere if it goes on. A folder after it stays
    /// after it.
    func testATabFromAnotherSpaceArrivesWhereTheStripMadeRoom() throws {
        let folder = FolderState.Seed(title: "Work", location: .current)
        let model = makeModel(
            [tab("a"), tab("b", folder: folder.id), tab("c", folder: folder.id), tab("d")], folders: [folder],
            beside: [tab("x"), tab("y")])
        let hand = try Hand(on: model, width: 800)
        defer { hand.drag.finish() }
        let other = try XCTUnwrap(model.browser.spaceModels.last)
        func item(_ name: String) throws -> BrowserTabDragItem {
            BrowserTabDragItem(tabID: try XCTUnwrap(id(name, in: other)), spaceID: other.id, profileID: other.profileID)
        }

        hand.window.pointer = NSPoint(x: 240, y: 16)
        XCTAssertTrue(hand.drag.hover(try item("x")), "It has a place the first time it is over the strip")
        XCTAssertEqual(hand.drag.lift?.place, OrbitTabStripPlace(isPinned: false, index: 1))
        hand.drag.unhover()
        XCTAssertNil(hand.drag.lift)
        XCTAssertEqual(try tabs(of: model), ["a", "b", "c", "d"])

        XCTAssertTrue(hand.drag.drop(try item("x")))
        XCTAssertEqual(try tabs(of: model), ["a", "x", "b", "c", "d"])
        XCTAssertNil(id("x", in: other))
        let space = try strip(of: model).space
        XCTAssertNil(try XCTUnwrap(space.shownTab(try XCTUnwrap(id("x", in: space)))).folderID)

        try hand.show(model)
        hand.window.pointer = NSPoint(x: 400, y: 16)
        XCTAssertTrue(hand.drag.drop(try item("y")))
        XCTAssertEqual(try tabs(of: model), ["a", "x", "b", "y", "c", "d"], "Between a folder's tabs it goes into it")
    }

    /// A folder that goes as the tab is dropped before it leaves the tab where it came from, rather than somewhere else
    /// in the Space it was dropped in.
    func testATabDroppedBeforeAFolderThatIsGoneStaysInItsSpace() throws {
        let folder = FolderState.Seed(title: "Work", location: .current)
        let model = makeModel(
            [tab("a"), tab("b", folder: folder.id), tab("c", folder: folder.id), tab("d")], folders: [folder],
            beside: [tab("x")])
        let hand = try Hand(on: model, width: 800)
        defer { hand.drag.finish() }
        let other = try XCTUnwrap(model.browser.spaceModels.last)
        let moved = try XCTUnwrap(id("x", in: other))
        hand.window.pointer = NSPoint(x: 240, y: 16)
        let space = BrowserSpaceRuntimeAssignment(space: try strip(of: model).space)
        XCTAssertTrue(model.browser.deleteFolderAndContents(folder.id, matching: space))

        let item = BrowserTabDragItem(tabID: moved, spaceID: other.id, profileID: other.profileID)
        XCTAssertFalse(hand.drag.drop(item))
        let gap = SidebarListGap(section: .current, folderID: nil, beforeRowID: folder.id)
        XCTAssertFalse(model.browser.moveTab(item, into: space, at: gap))
        XCTAssertEqual(try tabs(of: model), ["a", "d"])
        XCTAssertNotNil(other.shownTab(moved))
    }

    /// The strip isn't drawn between the hover and the drop, so what the tab was to lie before may have gone elsewhere.
    func testATabDroppedBesideOneThatWasPinnedOrMovedStaysInItsSpace() throws {
        for moves in [true, false] {
            let model = makeModel([tab("a"), tab("b"), tab("c")], beside: [tab("x")])
            let hand = try Hand(on: model, width: 800)
            defer { hand.drag.finish() }
            let space = try strip(of: model).space
            let other = try XCTUnwrap(model.browser.spaceModels.last)
            let moved = try XCTUnwrap(id("x", in: other))
            let item = BrowserTabDragItem(tabID: moved, spaceID: other.id, profileID: other.profileID)
            hand.window.pointer = NSPoint(x: 240, y: 16)
            XCTAssertTrue(hand.drag.hover(item))
            XCTAssertEqual(hand.drag.lift?.place, OrbitTabStripPlace(isPinned: false, index: 1))
            let next = try XCTUnwrap(id("b", in: space))
            if moves {
                let end = SidebarListGap(section: .current, folderID: nil, beforeRowID: nil)
                XCTAssertTrue(model.browser.placeTabs([next], at: end, matching: .init(space: space)))
            } else {
                XCTAssertTrue(try model.browser.togglePin(next))
            }
            let before = names(try strip(of: model))

            XCTAssertFalse(hand.drag.drop(item))
            XCTAssertEqual(names(try strip(of: model)), before)
            XCTAssertNotNil(other.shownTab(moved))

            try hand.show(model)
            XCTAssertTrue(hand.drag.drop(item), "Drawn again, the strip has a place for it")
        }
    }

    /// A folder that ends the strip is before the tab that is dropped after it.
    func testATabDroppedAfterTheLastFolderLandsThere() throws {
        let folder = FolderState.Seed(title: "Work", location: .current)
        let model = makeModel(
            [tab("a"), tab("b", folder: folder.id), tab("c", folder: folder.id)], folders: [folder],
            beside: [tab("x")])
        let hand = try Hand(on: model, width: 800)
        defer { hand.drag.finish() }
        let other = try XCTUnwrap(model.browser.spaceModels.last)
        hand.window.pointer = NSPoint(x: 780, y: 16)
        XCTAssertTrue(
            hand.drag.drop(
                BrowserTabDragItem(
                    tabID: try XCTUnwrap(id("x", in: other)), spaceID: other.id, profileID: other.profileID)))
        XCTAssertEqual(try tabs(of: model), ["a", "b", "c", "x"])
        let space = try strip(of: model).space
        XCTAssertNil(space.shownTab(try XCTUnwrap(id("x", in: space)))?.folderID)
    }

    /// A refused drop leaves the tab, pin and all, in the window it came from.
    func testAPinDroppedBeforeOneThatWasUnpinnedStaysInItsWindow() throws {
        let source = makeModel([tab("p1", .pinned), tab("p2", .pinned), tab("p3", .pinned), tab("a"), tab("b")])
        let (to, from, coordinator) = try windows(of: source)
        let space = try XCTUnwrap(to.browser.shownSpace)
        let moved = try XCTUnwrap(
            from.browser.openNewTab(url: try XCTUnwrap(URL(string: "https://moved.test"))))
        XCTAssertTrue(try from.browser.togglePin(moved))
        let model = root(of: to, spaceAccess: source.spaceAccess)
        let hand = try Hand(on: model, width: 1_200, coordinator: coordinator)
        defer { hand.drag.finish() }
        let item = BrowserTabDragItem(
            tabID: moved, spaceID: space.id, profileID: space.profileID, windowID: from.id)
        hand.window.pointer = NSPoint(x: 50, y: 16)
        XCTAssertTrue(hand.drag.hover(item))
        XCTAssertEqual(hand.drag.lift?.place, OrbitTabStripPlace(isPinned: true, index: 1))

        XCTAssertTrue(try to.browser.togglePin(try XCTUnwrap(id("p2", in: space))))
        let before = names(try strip(of: model))
        XCTAssertFalse(hand.drag.drop(item))
        XCTAssertEqual(from.browser.shownSpace?.shownTab(moved)?.placement, .pinned)
        XCTAssertEqual(names(try strip(of: model)), before)

        try hand.show(model)
        XCTAssertTrue(hand.drag.drop(item))
        XCTAssertEqual(space.shownTab(moved)?.placement, .pinned)
        XCTAssertNil(from.browser.shownSpace?.shownTab(moved))
    }

    /// A window with a workspace of its own has the Space's tabs apart, so its pin is one more here.
    func testAPinFromAnotherWindowNeedsRoomAmongThePins() throws {
        let capacity = Ohm.TabPlacement.pinnedCapacity
        for count in [capacity, capacity - 1] {
            let source = makeModel((1...count).map { tab("p\($0)", .pinned) } + [tab("a"), tab("b")])
            let (to, from, coordinator) = try windows(of: source)
            let space = try XCTUnwrap(to.browser.shownSpace)
            let moved = try XCTUnwrap(
                from.browser.openNewTab(url: try XCTUnwrap(URL(string: "https://moved.test"))))
            XCTAssertTrue(try from.browser.togglePin(moved))
            let model = root(of: to, spaceAccess: source.spaceAccess)
            let hand = try Hand(on: model, width: 1_200, coordinator: coordinator)
            defer { hand.drag.finish() }
            let item = BrowserTabDragItem(
                tabID: moved, spaceID: space.id, profileID: space.profileID, windowID: from.id)
            let hasRoom = count < capacity

            hand.window.pointer = NSPoint(x: 60, y: 16)
            XCTAssertEqual(hand.drag.hover(item), hasRoom)
            XCTAssertEqual(hand.drag.drop(item), hasRoom)
            XCTAssertEqual(from.browser.shownSpace?.shownTab(moved)?.placement, hasRoom ? nil : .pinned)
            XCTAssertEqual(space.shownTab(moved)?.placement, hasRoom ? .pinned : nil)
            XCTAssertEqual(try strip(of: model).pins.count, capacity)
            guard !hasRoom else { continue }

            hand.window.pointer = NSPoint(x: 1_100, y: 16)
            XCTAssertTrue(hand.drag.drop(item), "Among the tabs it is unpinned, as the strip shows")
            XCTAssertEqual(space.shownTab(moved)?.placement, .current)
            XCTAssertNil(from.browser.shownSpace?.shownTab(moved))
        }
    }

    /// Two windows show the same Space, so its order alone wouldn't tell where the tab went.
    func testATabFromAnotherWindowMovesToThisOne() throws {
        let source = makeModel([tab("a"), tab("b"), tab("c")])
        let coordinator = BrowserMacWindowCoordinator(
            browser: source.browser, pages: source.pages, spaceAccess: source.spaceAccess,
            windowLayouts: BrowserWindowLayouts(defaults: nil), utilityDefaults: nil)
        let from = try XCTUnwrap(coordinator.model(for: .normal(sourceWindowID: nil)))
        let to = try XCTUnwrap(coordinator.model(for: .normal(sourceWindowID: from.id)))
        let model = root(of: to, spaceAccess: source.spaceAccess)
        let space = try strip(of: model).space
        let moved = try XCTUnwrap(id("c", in: space))
        to.browser.selectTab(try XCTUnwrap(id("a", in: space)))
        let hand = try Hand(on: model, coordinator: coordinator)
        defer { hand.drag.finish() }
        func item(from window: UUID) -> BrowserTabDragItem {
            BrowserTabDragItem(tabID: moved, spaceID: space.id, profileID: space.profileID, windowID: window)
        }

        hand.window.pointer = NSPoint(x: 60, y: 16)
        XCTAssertFalse(hand.drag.drop(item(from: UUID())), "A window that is gone gives nothing up")
        XCTAssertEqual(try tabs(of: model), ["a", "b", "c"])
        XCTAssertNotEqual(to.browser.shownTab?.id, moved)

        XCTAssertTrue(hand.drag.drop(item(from: from.id)))
        XCTAssertEqual(to.browser.shownTab?.id, moved, "The window it is dropped in shows it")
        XCTAssertEqual(try tabs(of: model), ["c", "a", "b"])

        try hand.show(model)
        to.browser.selectTab(try XCTUnwrap(id("a", in: space)))
        XCTAssertTrue(hand.drag.drop(item(from: from.id)), "Its place may be the one it has")
        XCTAssertEqual(to.browser.shownTab?.id, moved)
        XCTAssertEqual(try tabs(of: model), ["c", "a", "b"])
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
        _ tabs: [TabState.Seed], folders: [FolderState.Seed] = [], beside others: [TabState.Seed] = [],
        locks: Bool = false, mediaSessions: BrowserMediaSessionStore? = nil
    ) -> BrowserRootModel {
        let space = SpaceState.Seed(
            name: "Work", symbol: "circle", accent: .indigo, folders: folders, tabs: tabs,
            accessPolicy: locks ? .deviceOwnerAuthentication : .open)
        let other = SpaceState.Seed(name: "Home", symbol: "circle", accent: .indigo, folders: [], tabs: others)
        let browser = BrowserStore.hostingPages(
            SessionState.Seed(spaces: others.isEmpty ? [space] : [space, other]))
        browser.selectSpace(space.id)
        browser.selectTab(tabs.first { $0.placement == .current }?.id ?? tabs[0].id)
        return BrowserRootModel(
            browser: browser, pages: BrowserPagePool(browser: browser, mediaSessionStore: mediaSessions),
            chrome: BrowserChromeState(),
            spaceAccess: BrowserSpaceAccessController(core: browser.core, authenticator: DeviceOwner()),
            windowState: nil, startupBehavior: .lastActiveTab)
    }

    /// A window of `source`'s workspace, and one that borrows its Space for a workspace of its own.
    private func windows(
        of source: BrowserRootModel
    ) throws -> (BrowserMacWindowModel, BrowserMacWindowModel, BrowserMacWindowCoordinator) {
        let coordinator = BrowserMacWindowCoordinator(
            browser: source.browser, pages: source.pages, spaceAccess: source.spaceAccess,
            windowLayouts: BrowserWindowLayouts(defaults: nil), utilityDefaults: nil)
        let window = try XCTUnwrap(coordinator.model(for: .normal(sourceWindowID: nil)))
        let assignment = BrowserSpaceRuntimeAssignment(space: try XCTUnwrap(window.browser.shownSpace))
        let borrowing = try XCTUnwrap(
            coordinator.model(for: .temporary(sourceWindowID: window.id, assignment: assignment)))
        return (window, borrowing, coordinator)
    }

    private func root(
        of window: BrowserMacWindowModel, spaceAccess: BrowserSpaceAccessController
    ) -> BrowserRootModel {
        BrowserRootModel(
            browser: window.browser, pages: window.pages, chrome: window.chrome, spaceAccess: spaceAccess,
            windowState: window.windowState, startupBehavior: .lastActiveTab)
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

    private func metrics(_ width: CGFloat) -> OrbitTabStripMetrics {
        OrbitTabStripMetrics(
            isCompact: false, width: width, center: width / 2, tabWidth: 280, heldCount: nil,
            cache: OrbitTabStripCache())
    }

    private func tabs(of model: BrowserRootModel) throws -> [String] {
        names(try strip(of: model)).tabs.flatMap { $0 }
    }
}
