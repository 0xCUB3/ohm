import Observation
import SwiftUI
import UIKit
import WebKit

/// Follows a page's scrolling for the address bar, which tucks as the page
/// moves up and comes back as it moves down. It watches the scroll view
/// without replacing WebKit's own `UIScrollViewDelegate`.
@Observable
@MainActor
final class OrbitWebViewScrollObserver {
    // MARK: - Static Variables

    /// How far the page scrolls to tuck the bar all the way.
    private static let distance: CGFloat = 56
    /// Near its top a page always has the whole bar.
    private static let topZone: CGFloat = 12
    /// Minimum vertical lift velocity (pt/s) before velocity overrides position.
    private static let settleVelocityThreshold: CGFloat = 100

    // MARK: - Variables

    /// How far the bar is tucked while the finger moves it, or nil at rest.
    private(set) var fraction: CGFloat?
    /// Whether it rests tucked, which changes together with `fraction` as it settles.
    private(set) var isTucked = false

    /// How far the bar is tucked, from 0 for all of it to 1.
    var effectiveTuck: CGFloat { fraction ?? (isTucked ? 1 : 0) }

    /// Keeps the whole bar while something stands on it.
    @ObservationIgnored var staysFull = false { didSet { if staysFull { rest(isCollapsed: false) } } }

    @ObservationIgnored private weak var observedScrollView: UIScrollView?
    @ObservationIgnored private var observation: NSKeyValueObservation?
    @ObservationIgnored private var lastOffsetY: CGFloat = 0

    // MARK: - Actions

    func observe(_ webView: WKWebView?) {
        let scrollView = webView?.scrollView
        guard scrollView !== observedScrollView else { return }
        observation?.invalidate()
        observation = nil
        observedScrollView?.panGestureRecognizer.removeTarget(self, action: #selector(fingerMoved))
        observedScrollView = scrollView
        lastOffsetY = scrollView?.contentOffset.y ?? 0
        fraction = nil
        isTucked = false
        guard let scrollView else { return }
        scrollView.panGestureRecognizer.addTarget(self, action: #selector(fingerMoved))
        observation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] scrollView, _ in
            // UIKit moves a scroll view on the main thread alone.
            MainActor.assumeIsolated { self?.follow(scrollView) }
        }
    }

    /// Determines whether the bar collapses or expands when the finger lifts.
    private static func shouldCollapse(velocityY: CGFloat, fraction: CGFloat) -> Bool {
        if abs(velocityY) > settleVelocityThreshold {
            return velocityY < 0
        }
        return fraction >= 0.5
    }

    private func follow(_ scrollView: UIScrollView) {
        let offset = scrollView.contentOffset.y
        let delta = offset - lastOffsetY
        lastOffsetY = offset
        let top = -scrollView.adjustedContentInset.top
        guard offset > top + Self.topZone, scrollView.contentSize.height > scrollView.bounds.height + 48 else {
            rest(isCollapsed: false)
            return
        }
        // Past the end the page is only bouncing back.
        let end = scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height
        guard !staysFull, scrollView.isDragging || scrollView.isDecelerating, delta != 0, offset < end else { return }
        let next = min(1, max(0, effectiveTuck + delta / Self.distance))
        if next == 0 || next == 1 {
            rest(isCollapsed: next == 1)
        } else if scrollView.isTracking {
            if let current = fraction, abs(next - current) < 0.005 { return }
            var transaction = Transaction()
            transaction.tracksVelocity = true
            withTransaction(transaction) { fraction = next }
        } else if let current = fraction {
            settleFromScroll(scrollView, currentFraction: current)
        }
    }

    /// Sends the bar the rest of the way once the finger lifts.
    @objc private func fingerMoved(_ recognizer: UIPanGestureRecognizer) {
        guard let current = fraction, recognizer.state == .ended || recognizer.state == .cancelled else { return }
        guard let scrollView = observedScrollView else {
            rest(isCollapsed: Self.shouldCollapse(velocityY: 0, fraction: current))
            return
        }
        settleFromScroll(scrollView, currentFraction: current)
    }

    private func settleFromScroll(_ scrollView: UIScrollView, currentFraction: CGFloat) {
        let velocityY = scrollView.panGestureRecognizer.velocity(in: scrollView).y
        rest(isCollapsed: Self.shouldCollapse(velocityY: velocityY, fraction: currentFraction))
    }

    /// Goes the rest of the way, or to where something outside the page wants it.
    func rest(isCollapsed: Bool) {
        guard fraction != nil || isTucked != isCollapsed else { return }
        withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : OrbitMobileTokens.tabMotion) {
            (fraction, isTucked) = (nil, isCollapsed)
        }
    }
}
