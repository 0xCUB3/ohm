import SwiftUI
import XCTest

@testable import Ohm

final class OrbitAskScrollFollowTests: XCTestCase {
    private func follows(
        _ follows: Bool, from old: (y: CGFloat, height: CGFloat), to new: (y: CGFloat, height: CGFloat),
        phase: ScrollPhase, scrolls: Bool = false
    ) -> Bool {
        OrbitAskScrollFollow.follows(
            follows, from: .init(contentOffsetY: old.y, contentHeight: old.height, viewportHeight: 400),
            to: .init(contentOffsetY: new.y, contentHeight: new.height, viewportHeight: 400), phase: phase,
            scrolls: scrolls)
    }

    func testOnlyThePersonStopsAChatFollowingItsEnd() {
        // The reply grew, or its layout moved the content up.
        XCTAssertTrue(follows(true, from: (600, 1000), to: (600, 1300), phase: .idle))
        XCTAssertTrue(follows(true, from: (600, 1000), to: (500, 1100), phase: .idle))
        // They scrolled up, with a trackpad and with a wheel.
        XCTAssertFalse(follows(true, from: (600, 1000), to: (590, 1000), phase: .interacting))
        XCTAssertFalse(follows(true, from: (600, 1000), to: (500, 1000), phase: .idle, scrolls: true))
        // A narrower chat puts its place right a moment after its size changed.
        XCTAssertTrue(follows(true, from: (600, 1000), to: (500, 1000), phase: .idle))
        // More text leaves them where they read, and coming back to the end follows again.
        XCTAssertFalse(follows(false, from: (500, 1000), to: (500, 1300), phase: .idle))
        XCTAssertTrue(follows(false, from: (850, 1300), to: (890, 1300), phase: .decelerating))
    }
}
