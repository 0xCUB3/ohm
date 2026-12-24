import SwiftUI
import UIKit

/// Marks where the page menu button sits in the address bar so extension
/// popovers on iPad point at it.
struct MobileExtensionAnchor: UIViewRepresentable {
    // MARK: - Types

    final class Marker: UIView {}

    // MARK: - Static Variables

    private static let markers = NSHashTable<Marker>.weakObjects()

    // MARK: - Actions - View

    func makeUIView(context: Context) -> Marker {
        let marker = Marker()
        marker.isUserInteractionEnabled = false
        Self.markers.add(marker)
        return marker
    }

    func updateUIView(_ marker: Marker, context: Context) {}

    // MARK: - Actions - Popovers

    /// Where an extension popover opens in `window`: the visible page menu
    /// button, or the top bar center.
    static func source(in window: UIWindow) -> (view: UIView, rect: CGRect) {
        if let shown = markers.allObjects.first(where: { isVisible($0, in: window) }) {
            return (shown, shown.bounds)
        }
        let rect = CGRect(x: window.bounds.midX, y: window.safeAreaInsets.top + 44, width: 1, height: 1)
        return (window, rect)
    }

    private static func isVisible(_ view: UIView, in window: UIWindow) -> Bool {
        guard view.window === window, view.bounds.width > 0, view.bounds.height > 0 else { return false }
        var current: UIView? = view
        while let node = current {
            if node.isHidden || node.alpha <= 0.01 { return false }
            current = node.superview
        }
        let frame = view.convert(view.bounds, to: window)
        return window.bounds.intersects(frame)
    }
}
