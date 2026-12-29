import UIKit
import XCTest

@testable import OhmMobile

@MainActor
final class MobileBarTuckTests: XCTestCase {
    // MARK: - Types

    private final class FakePanGestureRecognizer: UIPanGestureRecognizer {
        var fakeVelocity: CGPoint = .zero

        override func velocity(in view: UIView?) -> CGPoint {
            fakeVelocity
        }
    }

    private final class FakeScrollView: UIScrollView {
        let fakePan = FakePanGestureRecognizer()
        var fakeDragging = false
        var fakeTracking = false
        var fakeDecelerating = false

        override var panGestureRecognizer: UIPanGestureRecognizer { fakePan }
        override var isDragging: Bool { fakeDragging }
        override var isTracking: Bool { fakeTracking }
        override var isDecelerating: Bool { fakeDecelerating }
    }

    // MARK: - Actions - Velocity

    func testVelocityOverridesPositionOnLift() {
        XCTAssertTrue(OrbitWebViewScrollObserver.shouldCollapse(velocityY: -101, fraction: 0.2))
        XCTAssertFalse(OrbitWebViewScrollObserver.shouldCollapse(velocityY: 101, fraction: 0.8))

        XCTAssertFalse(OrbitWebViewScrollObserver.shouldCollapse(velocityY: -100, fraction: 0.49))
        XCTAssertTrue(OrbitWebViewScrollObserver.shouldCollapse(velocityY: 100, fraction: 0.5))
        XCTAssertFalse(OrbitWebViewScrollObserver.shouldCollapse(velocityY: 0, fraction: 0.49))
        XCTAssertTrue(OrbitWebViewScrollObserver.shouldCollapse(velocityY: 0, fraction: 0.5))
    }

    // MARK: - Actions - Single Source of Truth

    func testSettlingFromPartialTuckNeverDipsOutsideStartToTarget() {
        let scrollView = makeScrollView()
        let observer = OrbitWebViewScrollObserver()
        var presentationCollapsed = false
        var tuckSeenDuringSettle: CGFloat?

        observer.isCollapsed = { presentationCollapsed }
        observer.settle = { collapsed in
            // Read before presentation updates to simulate the separate UIHostingController.
            tuckSeenDuringSettle = observer.effectiveTuck
            presentationCollapsed = collapsed
        }

        observer.observe(scrollView)
        scrollView.fakeDragging = true
        scrollView.fakeTracking = true
        scrollView.contentOffset.y = 70  // +20 pt / 56 pt = ~0.357

        let partial = observer.effectiveTuck
        XCTAssertGreaterThan(partial, 0.3)
        XCTAssertLessThan(partial, 0.4)

        // Finger flicks down (negative velocityY) despite fraction < 0.5.
        scrollView.fakePan.fakeVelocity = CGPoint(x: 0, y: -260)
        scrollView.fakeTracking = false
        scrollView.fakeDecelerating = true
        scrollView.contentOffset.y = 72

        XCTAssertEqual(tuckSeenDuringSettle, 1.0, "effectiveTuck must not dip to stale 0 before presentation updates")
        XCTAssertNil(observer.fraction)
        XCTAssertTrue(observer.isTucked)
        XCTAssertEqual(observer.effectiveTuck, 1.0)
        XCTAssertTrue(presentationCollapsed)
    }

    func testExpandingFromPartialTuckOnUpwardFlickNeverBalloons() {
        let scrollView = makeScrollView()
        let observer = OrbitWebViewScrollObserver()
        var presentationCollapsed = true
        var tuckSeenDuringSettle: CGFloat?

        observer.isCollapsed = { presentationCollapsed }
        observer.settle = { collapsed in
            tuckSeenDuringSettle = observer.effectiveTuck
            presentationCollapsed = collapsed
        }

        observer.observe(scrollView)
        XCTAssertEqual(observer.effectiveTuck, 1.0)

        // Pull back slightly toward top so fraction is ~0.64 (still >= 0.5).
        scrollView.fakeDragging = true
        scrollView.fakeTracking = true
        scrollView.contentOffset.y = 30  // -20 pt / 56 pt => ~0.643

        XCTAssertGreaterThan(observer.effectiveTuck, 0.5)
        XCTAssertLessThan(observer.effectiveTuck, 1.0)

        // Finger flicks up (positive velocityY) so it should expand instead of snapping back to 1.
        scrollView.fakePan.fakeVelocity = CGPoint(x: 0, y: 240)
        scrollView.fakeTracking = false
        scrollView.fakeDecelerating = true
        scrollView.contentOffset.y = 28

        XCTAssertEqual(
            tuckSeenDuringSettle, 0.0, "effectiveTuck must not balloon to stale 1 before presentation updates")
        XCTAssertNil(observer.fraction)
        XCTAssertFalse(observer.isTucked)
        XCTAssertEqual(observer.effectiveTuck, 0.0)
        XCTAssertFalse(presentationCollapsed)
    }

    func testReconcilesWhenPresentationRefusesCollapse() {
        let scrollView = makeScrollView()
        let observer = OrbitWebViewScrollObserver()
        var settleCalls: [Bool] = []

        observer.isCollapsed = { false }
        observer.settle = { settleCalls.append($0) }

        observer.observe(scrollView)
        scrollView.fakeDragging = true
        scrollView.fakeTracking = true
        scrollView.contentOffset.y = 70

        observer.rest(isCollapsed: true)

        XCTAssertEqual(settleCalls, [true])
        XCTAssertNil(observer.fraction)
        XCTAssertFalse(observer.isTucked)
        XCTAssertEqual(observer.effectiveTuck, 0.0)
    }

    func testSyncCollapsedMirrorsExternalResets() {
        let observer = OrbitWebViewScrollObserver()
        XCTAssertEqual(observer.effectiveTuck, 0.0)

        observer.syncCollapsed(true)
        XCTAssertTrue(observer.isTucked)
        XCTAssertEqual(observer.effectiveTuck, 1.0)

        observer.syncCollapsed(false)
        XCTAssertFalse(observer.isTucked)
        XCTAssertEqual(observer.effectiveTuck, 0.0)
    }

    // MARK: - Helpers

    private func makeScrollView() -> FakeScrollView {
        let scrollView = FakeScrollView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        scrollView.contentSize = CGSize(width: 390, height: 2400)
        scrollView.contentOffset = CGPoint(x: 0, y: 50)
        return scrollView
    }
}
