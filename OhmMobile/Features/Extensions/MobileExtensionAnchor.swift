import SwiftUI
import UIKit

/// Marks where an extension button or the page menu button sits so extension
/// popovers on iPad point at it.
struct MobileExtensionAnchor: UIViewRepresentable {
    // MARK: - Types

    final class Marker: UIView {
        var extensionID: String?
    }

    // MARK: - Static Variables

    private static let markers = NSHashTable<Marker>.weakObjects()

    // MARK: - Variables

    /// The extension this button represents, or nil for the page menu fallback.
    var extensionID: String? = nil

    // MARK: - Actions - View

    func makeUIView(context: Context) -> Marker {
        let marker = Marker()
        marker.isUserInteractionEnabled = false
        marker.extensionID = extensionID
        Self.markers.add(marker)
        return marker
    }

    func updateUIView(_ marker: Marker, context: Context) {
        marker.extensionID = extensionID
    }

    // MARK: - Actions - Popovers

    /// Where `extensionID`'s popover opens in `window`: its own visible button,
    /// the visible page menu button, or the top bar center.
    static func source(for extensionID: String, in window: UIWindow) -> (view: UIView, rect: CGRect) {
        let visible = markers.allObjects.filter { isVisible($0, in: window) }
        if let button = visible.first(where: { $0.extensionID == extensionID }) {
            return (button, button.bounds)
        }
        if let menu = visible.first(where: { $0.extensionID == nil }) {
            return (menu, menu.bounds)
        }
        let rect = CGRect(x: window.bounds.midX, y: window.safeAreaInsets.top + 44, width: 1, height: 1)
        return (window, rect)
    }

    /// Where an extension popover opens when no extension button is named.
    static func source(in window: UIWindow) -> (view: UIView, rect: CGRect) {
        source(for: "", in: window)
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
