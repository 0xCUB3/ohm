import AppKit
import SwiftUI
import XCTest

@testable import Ohm

/// Ask's sidebar in a whole browser window, which is never seen and never has the keyboard.
@MainActor
final class OrbitMacShellAskSidebarTests: XCTestCase {
    // MARK: - Opening

    /// The toolbar makes its items before the first conversation is there to fill them in.
    func testTheFirstOpeningFillsInTheToolbar() async throws {
        let shell = try open()
        shell.toggle()
        try await shell.rest()

        let history = try XCTUnwrap(shell.item("ask.history")?.view)
        XCTAssertGreaterThan(history.fittingSize.width, 20)
        XCTAssertTrue(history is any BrowserToolbarHostedView)
        let menu = try XCTUnwrap((shell.item("ask.more") as? NSMenuToolbarItem)?.menu)
        menu.update()
        XCTAssertGreaterThan(menu.numberOfItems, 0)
    }

    /// Ask wakes with the first use of it, and never because a window is open.
    func testAWindowThatStaysClosedLeavesAskAsleep() async throws {
        let shell = try open()
        try await Task.sleep(for: .milliseconds(1600))
        XCTAssertEqual(shell.activations(), 0)
        shell.toggle()
        try await shell.rest()
        XCTAssertEqual(shell.activations(), 1)
    }

    /// The toolbar takes the width the sidebar really gets where the window has no room for the person's, and never
    /// another one first.
    func testTheToolbarTakesTheWidthANarrowWindowGives() async throws {
        let windows: [(BrowserTabLayout, CGFloat)] = [
            (.standard, 600), (.standard, 800), (.compact, 800), (.vertical, 800), (.vertical, 1000),
        ]
        for (layout, width) in windows {
            let shell = try open(layout: layout, width: width, askWidth: 640)
            shell.toggle()
            var taken: Set<Int> = []
            for _ in 0..<60 {
                try await Task.sleep(for: .milliseconds(15))
                let edge = try shell.edge.askWidth
                if edge > 0 { taken.insert(Int(edge.rounded())) }
            }
            let pane = try shell.pane.frame.width
            XCTAssertLessThan(pane, 640, layout.rawValue)
            XCTAssertEqual(taken, [Int(pane.rounded())], "\(layout.rawValue) at \(width)")
        }
    }

    // MARK: - Right to left

    func testTheToolbarDividesWhereAskIsFromRightToLeft() async throws {
        let shell = try open(direction: .rightToLeft)
        shell.toggle()
        try await shell.rest()
        let pane = try shell.pane
        let place = pane.convert(pane.bounds, to: nil)
        XCTAssertEqual(place.minX, 0, accuracy: 1)

        let edge = try shell.edge
        let divider = edge.convert(edge.arrangedSubviews[0].frame, to: nil).maxX
        XCTAssertEqual(divider, place.maxX, accuracy: 1)
        let page = try shell.toolbar.state.page
        XCTAssertEqual(page.lowerBound, place.maxX, accuracy: 1)
        XCTAssertEqual(page.upperBound, shell.window.frame.width, accuracy: 1)
        let covered = edge.ask(covering: place.width, beside: page)
        XCTAssertEqual(covered.lowerBound, place.minX, accuracy: 1)
        XCTAssertEqual(covered.upperBound, place.maxX, accuracy: 1)
    }

    // MARK: - Width

    /// Only a drag of the line beside the sidebar is the person's word on its width.
    func testOnlyADragOfItsDividerSetsTheWidth() async throws {
        let shell = try open()
        shell.toggle()
        try await shell.rest()
        let pane = try shell.pane

        try shell.resize(to: 450, duringADragAt: 200)
        try await shell.rest()
        XCTAssertNil(shell.defaults.object(forKey: "ohm.ask.drawerWidth"))
        let start = pane.frame.width

        try shell.drag(from: pane.convert(pane.bounds, to: nil).minX, by: -60)
        try await shell.rest()
        let dragged = shell.defaults.double(forKey: "ohm.ask.drawerWidth")
        XCTAssertEqual(dragged, start + 60, accuracy: 4)

        try shell.resize(to: 300, duringADragAt: 200)
        try await shell.rest()
        XCTAssertEqual(shell.defaults.double(forKey: "ohm.ask.drawerWidth"), dragged)
    }

    /// A press of the divider is over once the mouse goes down or up anywhere else, in another window too.
    func testAPressOfTheDividerEndsInAnotherWindow() async throws {
        let (first, second) = (try open(askWidth: 640), try open())
        first.toggle()
        try await first.rest()
        let divider = try first.pane.convert(try first.pane.bounds, to: nil).minX

        try first.drag(from: divider, by: 0)
        try first.resize(to: 352, duringADragAt: 200, in: second)
        try await first.rest()
        XCTAssertEqual(first.defaults.double(forKey: "ohm.ask.drawerWidth"), 640)

        // Another window's drag says nothing of this one, even where its press went unheard.
        try first.drag(from: divider, by: 0)
        try first.resize(to: 352, duringADragAt: nil, in: second)
        try await first.rest()
        XCTAssertEqual(first.defaults.double(forKey: "ohm.ask.drawerWidth"), 640)
    }

    // MARK: - Support

    private struct Shell {
        let window: NSWindow
        let model: BrowserRootModel
        let defaults: UserDefaults
        let activations: @MainActor () -> Int

        @MainActor var toolbar: BrowserWindowToolbar {
            get throws { try XCTUnwrap(window.toolbar?.delegate as? BrowserWindowToolbar) }
        }
        @MainActor var edge: BrowserToolbarAskEdge { get throws { try toolbar.askEdge } }
        /// The split with Ask's pane last, inside the one with the sidebar of tabs.
        @MainActor var split: NSSplitView {
            get throws {
                let own = try edge
                let splits = Self.views(NSSplitView.self, in: try XCTUnwrap(window.contentView)).filter { $0 !== own }
                return try XCTUnwrap(splits.last)
            }
        }
        @MainActor var pane: NSView { get throws { try XCTUnwrap(split.arrangedSubviews.last) } }

        @MainActor func item(_ name: String) -> NSToolbarItem? {
            window.toolbar?.items.first { $0.itemIdentifier.rawValue == name }
        }
        @MainActor func toggle() { model.chrome.askDrawerRequest = .toggle }
        func rest() async throws { try await Task.sleep(for: .milliseconds(900)) }

        /// Drags from `x` as the person does, and has AppKit follow the drag to its end.
        @MainActor func drag(from x: CGFloat, by distance: CGFloat) throws {
            for (type, part) in [(NSEvent.EventType.leftMouseDragged, 0.5), (.leftMouseDragged, 1), (.leftMouseUp, 1)] {
                NSApp.postEvent(try event(type, at: x + distance * part), atStart: false)
            }
            NSApp.sendEvent(try event(.leftMouseDown, at: x))
        }

        /// Resizes the sidebar while a drag goes on in `other` or here, which started at `x` or unheard.
        @MainActor func resize(to width: CGFloat, duringADragAt x: CGFloat?, in other: Shell? = nil) throws {
            let source = other ?? self
            if let x { NSApp.sendEvent(try source.event(.leftMouseDown, at: x)) }
            NSApp.postEvent(try source.event(.leftMouseDragged, at: (x ?? 200) + 60), atStart: true)
            _ = NSApp.nextEvent(matching: .leftMouseDragged, until: .now + 1, inMode: .default, dequeue: true)
            XCTAssertEqual(NSApp.currentEvent?.type, .leftMouseDragged)
            let split = try split
            split.setPosition(split.bounds.width - width, ofDividerAt: 0)
        }

        @MainActor func event(_ type: NSEvent.EventType, at x: CGFloat) throws -> NSEvent {
            try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x, y: window.frame.height / 2), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }

        @MainActor private static func views<Kind: NSView>(_ kind: Kind.Type, in view: NSView) -> [Kind] {
            ((view as? Kind).map { [$0] } ?? []) + view.subviews.flatMap { views(kind, in: $0) }
        }
    }

    private func open(
        layout: BrowserTabLayout = .standard, width: CGFloat = 1400, askWidth: Double? = nil,
        direction: LayoutDirection = .leftToRight
    ) throws -> Shell {
        let name = "shell.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.set(layout.rawValue, forKey: BrowserTabLayout.storageKey)
        if let askWidth { defaults.set(askWidth, forKey: "ohm.ask.drawerWidth") }

        let tab = TabState.Seed(title: "Tab", url: URL(string: "https://shell.ohm.test"), placement: .current)
        let space = SpaceState.Seed(name: "Test", symbol: "circle", accent: .indigo, folders: [], tabs: [tab])
        let browser = BrowserStore.hostingPages(SessionState.Seed(spaces: [space]))
        let access = BrowserSpaceAccessController(core: browser.core, authenticator: DeviceOwner())
        let model = BrowserRootModel(
            browser: browser,
            pages: BrowserPagePool(browser: browser, workspaceKind: .persistent, usesEphemeralWebsiteDataStores: true),
            chrome: BrowserChromeState(), spaceAccess: access, windowState: nil, startupBehavior: .lastActiveTab)
        var activations = 0
        let ohm = OhmIntelligenceHost {
            activations += 1
            return OhmIntelligence(local: { _, _ in nil }, hosting: { _, _ in nil })
        }
        let kind = BrowserMacWindowKind.browser
        let window = kind.makeWindow(identifiedBy: UUID())
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        kind.host(
            OrbitMacShellView(
                model: model, transientBrowsing: BrowserTransientBrowsingCoordinator(), shortcuts: nil
            )
            .environment(ohm).environment(\.layoutDirection, direction).defaultAppStorage(defaults)
            // AppKit's slide waits for a display, which may be asleep.
            .transaction { $0.disablesAnimations = true },
            in: window)
        window.setContentSize(NSSize(width: width, height: 700))
        window.orderFrontRegardless()
        addTeardownBlock { @MainActor in
            window.close()
            browser.close()
            defaults.removePersistentDomain(forName: name)
        }
        RunLoop.main.run(until: .now + 0.4)
        return Shell(window: window, model: model, defaults: defaults, activations: { activations })
    }
}
