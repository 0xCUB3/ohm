import XCTest

@testable import Ohm

@MainActor
final class OhmAskNotifierTests: XCTestCase {
    func testAChatCallsWhenItEndsOrWaitsAndNotOtherwise() {
        XCTAssertTrue(OhmAskNotifier.calls(for: .needsInput, after: .working))
        XCTAssertTrue(OhmAskNotifier.calls(for: .unreadDone, after: .working))
        XCTAssertTrue(OhmAskNotifier.calls(for: .failed, after: .needsInput))
        // Shown in a window behind another app, it ends without turning unread.
        XCTAssertTrue(OhmAskNotifier.calls(for: .active, after: .working))
        // Reading, settling and starting are the person's own.
        XCTAssertFalse(OhmAskNotifier.calls(for: .active, after: .unreadDone))
        XCTAssertFalse(OhmAskNotifier.calls(for: .settled, after: .unreadDone))
        XCTAssertFalse(OhmAskNotifier.calls(for: .working, after: .needsInput))
        XCTAssertFalse(OhmAskNotifier.calls(for: .needsInput, after: .needsInput))
    }
}
