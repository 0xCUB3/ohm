import AppKit
import SwiftUI

/// This view only anchors the WebKit-owned popover. Ohm presents its own content with ohmPopover.
/// Marks where an extension's icon is, for its popup to point at, whether the
/// person clicked it, pressed its shortcut or the extension opened it itself.
struct BrowserExtensionAnchor: NSViewRepresentable {
    // MARK: - Types

    final class Marker: NSView {
        var extensionID = ""
    }

    // MARK: - Static Variables

    private static let markers = NSHashTable<Marker>.weakObjects()
    /// How far from the window's trailing edge a popup points when the toolbar
    /// shows no icon for it.
    private static let trailingInset: CGFloat = 40

    // MARK: - Variables

    let extensionID: String

    // MARK: - Actions - View

    func makeNSView(context: Context) -> Marker {
        let marker = Marker()
        Self.markers.add(marker)
        return marker
    }

    func updateNSView(_ marker: Marker, context: Context) { marker.extensionID = extensionID }

    // MARK: - Actions - Popups

    /// Where `extensionID`'s popup opens in `window`: its icon, or the toolbar's trailing end.
    static func source(for extensionID: String, in window: NSWindow) -> (view: NSView, rect: NSRect)? {
        let shown = markers.allObjects.first {
            $0.extensionID == extensionID && $0.window === window && !$0.isHiddenOrHasHiddenAncestor
        }
        if let shown { return (shown, shown.bounds) }
        guard let content = window.contentView else { return nil }
        let top = content.isFlipped ? content.safeAreaInsets.top : content.bounds.maxY - content.safeAreaInsets.top
        return (content, NSRect(x: content.bounds.maxX - trailingInset, y: top, width: 1, height: 1))
    }
}
