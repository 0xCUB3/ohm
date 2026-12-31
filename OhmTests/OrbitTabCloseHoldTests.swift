import AppKit
import XCTest

@testable import Ohm

@MainActor
final class OrbitTabCloseHoldTests: XCTestCase {
    // MARK: - Types

    private final class Window: NSWindow {
        var focused = true
        override var isKeyWindow: Bool { focused }
        override var mouseLocationOutsideOfEventStream: NSPoint { NSPoint(x: 16, y: 25) }
    }

    // MARK: - Variables

    private let space = UUID()
    private let a = UUID(), b = UUID(), c = UUID(), d = UUID()
    private lazy var window = makeWindow()
    private var registeredWindow: Window?
    private lazy var hold: OrbitTabCloseHold = {
        let view = NSView(frame: NSRect(x: 10, y: 20, width: 100, height: 30))
        window.contentView?.addSubview(view)
        let hold = OrbitTabCloseHold()
        hold.attach(to: view) { [weak self] in self?.registeredWindow }
        return hold
    }()

    // MARK: - Tests

    func testOnlyRepeatedClosesWithASuccessorKeepTheOriginalCount() throws {
        try click(b)
        hold.changed(from: strip(a, b, c, d), to: strip(a, c, d))
        XCTAssertEqual(hold.heldCount, 4)
        try click(c)
        hold.changed(from: strip(a, c, d), to: strip(a, d))
        XCTAssertEqual(hold.heldCount, 4)
        try click(d)
        hold.changed(from: strip(a, d), to: strip(a))
        XCTAssertNil(hold.heldCount)
        let first = UUID()
        try click(first)
        hold.changed(from: strip(first, a, b, c, d), to: strip(a, b, c, d))
        try click(d)
        hold.changed(from: strip(a, b, c, d), to: strip(a, b, c))
        XCTAssertNil(hold.heldCount)
        try click(a)
        hold.changed(from: strip(a, b), to: strip(b))
        XCTAssertNil(hold.heldCount)
    }

    func testOnlyTheClickedEntryCanLeaveTheSameStrip() throws {
        let old = strip(a, b, c, d)
        hold.changed(from: old, to: strip(a, c, d))
        XCTAssertNil(hold.heldCount)
        try click(b)
        hold.changed(from: old, to: .init(spaceID: UUID(), entries: [a, c, d]))
        XCTAssertNil(hold.heldCount)
        try click(b)
        hold.changed(from: old, to: strip(c, a, d))
        XCTAssertNil(hold.heldCount)
        try click(b)
        hold.changed(from: old, to: strip(a, c, d))
        hold.changed(from: strip(a, c, d), to: old)
        XCTAssertNil(hold.heldCount)
    }

    func testDeferredCloseSurvivesMovementInsideTheFullScreenToolbar() throws {
        let browser = makeWindow()
        window.focused = false
        try click(b)
        hold.changed(from: strip(a, b, c, d), to: strip(a, c, d))
        XCTAssertNil(hold.heldCount)

        registeredWindow = browser
        let completion = try click(b)
        hold.handle(try mouse(.mouseMoved, at: NSPoint(x: 16, y: 25)))
        completion(true)
        hold.changed(from: strip(a, b, c, d), to: strip(a, c, d))
        XCTAssertEqual(hold.heldCount, 4)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: browser)
        XCTAssertNil(hold.heldCount)
        browser.focused = false
        try click(b)
        hold.changed(from: strip(a, b, c, d), to: strip(a, c, d))
        XCTAssertNil(hold.heldCount)
    }

    func testInterruptionOrRefusalCancelsOnlyThePendingClick() throws {
        let old = strip(a, b, c, d)
        let new = strip(a, c, d)
        for event in [try mouse(.mouseMoved, at: .zero), try mouse(.leftMouseDown), try keyDown()] {
            try click(b)
            hold.handle(event)
            hold.changed(from: old, to: new)
            XCTAssertNil(hold.heldCount)
        }
        let declined = try click(b)
        declined(false)
        hold.changed(from: old, to: new)
        XCTAssertNil(hold.heldCount)
        let earlier = try click(b)
        try click(b)
        earlier(false)
        hold.changed(from: old, to: new)
        XCTAssertEqual(hold.heldCount, 4)
    }

    func testLeavingTheStripOrTypingEndsRepeatedCloses() throws {
        for event in [try mouse(.mouseMoved, at: .zero), try mouse(.leftMouseDown, at: .zero), try keyDown()] {
            try click(b)
            hold.changed(from: strip(a, b, c, d), to: strip(a, c, d))
            hold.handle(try mouse(.leftMouseDown))
            XCTAssertEqual(hold.heldCount, 4)
            hold.handle(event)
            XCTAssertNil(hold.heldCount)
        }
    }

    // MARK: - Actions - Fixtures

    private func makeWindow() -> Window {
        Window(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: .borderless, backing: .buffered, defer: false)
    }

    @discardableResult
    private func click(_ id: UUID) throws -> @MainActor (Bool) -> Void {
        hold.clicked(id, event: try mouse(.leftMouseUp))
    }

    private func mouse(_ type: NSEvent.EventType, at point: NSPoint = NSPoint(x: 15, y: 25)) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0))
    }

    private func keyDown() throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: NSPoint(x: 15, y: 25), modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "a",
                charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
    }

    private func strip(_ ids: UUID...) -> OrbitTabCloseHold.Strip { .init(spaceID: space, entries: ids) }
}
