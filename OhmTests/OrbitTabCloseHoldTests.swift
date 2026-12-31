import AppKit
import XCTest

@testable import Ohm

@MainActor
final class OrbitTabCloseHoldTests: XCTestCase {
    // MARK: - Variables

    private let space = UUID()
    private let a = UUID(), b = UUID(), c = UUID(), d = UUID()

    // MARK: - Tests

    func testOnlyRepeatedClosesWithASuccessorKeepTheOriginalCount() {
        let hold = OrbitTabCloseHold()
        hold.update(from: strip(a, b, c, d), to: strip(a, c, d), clicked: b)
        XCTAssertEqual(hold.heldCount, 4)
        hold.update(from: strip(a, c, d), to: strip(a, d), clicked: c)
        XCTAssertEqual(hold.heldCount, 4)
        hold.update(from: strip(a, d), to: strip(a), clicked: d)
        XCTAssertNil(hold.heldCount)
        let first = UUID()
        hold.update(from: strip(first, a, b, c, d), to: strip(a, b, c, d), clicked: first)
        hold.update(from: strip(a, b, c, d), to: strip(a, b, c), clicked: d)
        XCTAssertNil(hold.heldCount)
        hold.update(from: strip(a, b), to: strip(b), clicked: a)
        XCTAssertNil(hold.heldCount)
    }

    func testOnlyTheClickedEntryCanLeaveTheSameStrip() {
        let hold = OrbitTabCloseHold()
        let old = strip(a, b, c, d)
        hold.update(from: old, to: strip(a, c, d), clicked: nil)
        XCTAssertNil(hold.heldCount)
        hold.update(from: old, to: .init(spaceID: UUID(), entries: [a, c, d]), clicked: b)
        XCTAssertNil(hold.heldCount)
        hold.update(from: old, to: strip(c, a, d), clicked: b)
        XCTAssertNil(hold.heldCount)
        hold.update(from: old, to: strip(a, c, d), clicked: b)
        hold.update(from: strip(a, c, d), to: old, clicked: nil)
        XCTAssertNil(hold.heldCount)
    }

    func testLeavingTheStripTypingOrResigningKeyEndsRepeatedCloses() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: .borderless, backing: .buffered, defer: false)
        let view = NSView(frame: NSRect(x: 10, y: 20, width: 100, height: 30))
        window.contentView?.addSubview(view)
        let hold = OrbitTabCloseHold()
        hold.view = view
        func begin() {
            hold.update(from: strip(a, b, c, d), to: strip(a, c, d), clicked: b)
            XCTAssertEqual(hold.heldCount, 4)
        }
        func mouse(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
            try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0))
        }
        for type in [NSEvent.EventType.mouseMoved, .leftMouseDown] {
            begin()
            hold.handle(try mouse(type, at: NSPoint(x: 15, y: 25)))
            XCTAssertEqual(hold.heldCount, 4)
            hold.handle(try mouse(type, at: .zero))
            XCTAssertNil(hold.heldCount)
        }
        begin()
        hold.handle(
            try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: NSPoint(x: 15, y: 25), modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "a",
                    charactersIgnoringModifiers: "a",
                    isARepeat: false, keyCode: 0)))
        XCTAssertNil(hold.heldCount)
        begin()
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertNil(hold.heldCount)
    }

    // MARK: - Actions - Fixtures

    private func strip(_ ids: UUID...) -> OrbitTabCloseHold.Strip { .init(spaceID: space, entries: ids) }
}
