import Observation
import UIKit
import WebKit

/// Non-invasive KVO observer on a `WKWebView`'s scroll view that reports scroll
/// direction for auto-tucking the iPhone floating capsule without replacing
/// WebKit's own `UIScrollViewDelegate`.
@Observable
@MainActor
final class OrbitWebViewScrollObserver {
    // MARK: - Variables

    private(set) var isTucked = false

    @ObservationIgnored private weak var observedScrollView: UIScrollView?
    @ObservationIgnored private var observation: NSKeyValueObservation?
    @ObservationIgnored private var lastOffsetY: CGFloat = 0
    @ObservationIgnored private var accumulatedDelta: CGFloat = 0

    // MARK: - Actions

    func observe(_ webView: WKWebView?) {
        let scrollView = webView?.scrollView
        guard scrollView !== observedScrollView else { return }
        observation?.invalidate()
        observation = nil
        observedScrollView = scrollView
        lastOffsetY = scrollView?.contentOffset.y ?? 0
        accumulatedDelta = 0
        isTucked = false
        guard let scrollView else { return }
        observation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] sv, _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleScroll(
                        offsetY: sv.contentOffset.y,
                        contentHeight: sv.contentSize.height,
                        boundsHeight: sv.bounds.height,
                        isUserScroll: sv.isDragging || sv.isDecelerating
                    )
                }
            } else {
                let offsetY = sv.contentOffset.y
                let contentHeight = sv.contentSize.height
                let boundsHeight = sv.bounds.height
                let isDraggingOrDecelerating = sv.isDragging || sv.isDecelerating
                Task { @MainActor [weak self] in
                    self?.handleScroll(
                        offsetY: offsetY,
                        contentHeight: contentHeight,
                        boundsHeight: boundsHeight,
                        isUserScroll: isDraggingOrDecelerating
                    )
                }
            }
        }
    }

    func reveal() {
        accumulatedDelta = 0
        if isTucked { isTucked = false }
    }

    private func handleScroll(
        offsetY: CGFloat,
        contentHeight: CGFloat,
        boundsHeight: CGFloat,
        isUserScroll: Bool
    ) {
        defer { lastOffsetY = offsetY }
        if offsetY <= 12 || contentHeight <= boundsHeight + 48 {
            accumulatedDelta = 0
            if isTucked { isTucked = false }
            return
        }
        guard isUserScroll else { return }
        let delta = offsetY - lastOffsetY
        if abs(delta) > 120 { return }
        if (delta > 0 && accumulatedDelta < 0) || (delta < 0 && accumulatedDelta > 0) {
            accumulatedDelta = 0
        }
        accumulatedDelta += delta
        if accumulatedDelta > 28, !isTucked {
            isTucked = true
            accumulatedDelta = 0
        } else if accumulatedDelta < -18, isTucked {
            isTucked = false
            accumulatedDelta = 0
        }
    }
}
