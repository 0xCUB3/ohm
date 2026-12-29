import Observation
import SwiftUI
import UIKit
import WebKit

/// Follows a page's scrolling for the address bar, which tucks as the page
/// moves up and comes back as it moves down. It watches the scroll view
/// without replacing WebKit's own `UIScrollViewDelegate`.
///
/// Whether the bar is tucked is the presentation's to say. This only holds how
/// far the finger has it between the two while the finger is down.
@Observable
@MainActor
final class OrbitWebViewScrollObserver {
    // MARK: - Static Variables

    /// How far the page scrolls to tuck the bar all the way.
    private static let distance: CGFloat = 56
    /// Near its top a page always has the whole bar.
    private static let topZone: CGFloat = 12

    // MARK: - Variables

    /// How far the bar is tucked while the finger moves it, or nil at rest.
    private(set) var fraction: CGFloat?

    /// Whether the presentation has the bar tucked.
    @ObservationIgnored var isCollapsed: () -> Bool = { false }
    /// Tells the presentation where the bar came to rest.
    @ObservationIgnored var settle: (_ isCollapsed: Bool) -> Void = { _ in }

    @ObservationIgnored private weak var observedScrollView: UIScrollView?
    @ObservationIgnored private var observation: NSKeyValueObservation?
    @ObservationIgnored private var lastOffsetY: CGFloat = 0
    @ObservationIgnored private var isTucking = false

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
        guard let scrollView else { return }
        scrollView.panGestureRecognizer.addTarget(self, action: #selector(fingerMoved))
        observation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] scrollView, _ in
            // UIKit moves a scroll view on the main thread alone.
            MainActor.assumeIsolated { self?.follow(scrollView) }
        }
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
        guard scrollView.isDragging || scrollView.isDecelerating, delta != 0, offset < end else { return }
        isTucking = delta > 0
        let next = min(1, max(0, (fraction ?? (isCollapsed() ? 1 : 0)) + delta / Self.distance))
        if next == 0 || next == 1 {
            rest(isCollapsed: next == 1)
        } else if scrollView.isTracking {
            if let current = fraction, abs(next - current) < 0.005 { return }
            var transaction = Transaction()
            transaction.tracksVelocity = true
            withTransaction(transaction) { fraction = next }
        } else if fraction != nil {
            rest(isCollapsed: isTucking)
        }
    }

    /// Sends the bar the rest of the way once the finger lifts.
    @objc private func fingerMoved(_ recognizer: UIPanGestureRecognizer) {
        guard fraction != nil, recognizer.state == .ended || recognizer.state == .cancelled else { return }
        rest(isCollapsed: isTucking)
    }

    private func rest(isCollapsed: Bool) {
        guard fraction != nil || self.isCollapsed() != isCollapsed else { return }
        withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : OrbitMobileTokens.tabMotion) {
            fraction = nil
            settle(isCollapsed)
        }
    }
}
