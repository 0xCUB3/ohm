import AppKit
import SwiftUI
import WebKit

/// The page an Ask visual is drawn in, which lets the chat behind it show and scroll.
final class OrbitAskVisualWebView: WKWebView {
    // MARK: - Static Variables

    /// What stays of WebKit's own menu. The rest would copy an address as it
    /// is, or open, download or reload.
    private static let keptMenuItems: Set<String> = [
        "WKMenuItemIdentifierCopy", "WKMenuItemIdentifierLookUp", "WKMenuItemIdentifierTranslate",
        "WKMenuItemIdentifierSpeechMenu",
    ]

    // MARK: - Variables

    /// Whether the page scrolls, as it does in a sheet. In the chat only a
    /// sideways scroll is its own.
    var scrollsItself = false
    private var gestureIsSideways = false

    override var isOpaque: Bool { false }

    // MARK: - Actions

    func showNothingBehind() {
        setValue(false, forKey: "drawsBackground")
        underPageBackgroundColor = .clear
    }

    override func scrollWheel(with event: NSEvent) {
        if event.phase == .began || event.phase == .mayBegin || (event.phase.isEmpty && event.momentumPhase.isEmpty) {
            gestureIsSideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        } else if event.phase == .changed, !gestureIsSideways, event.scrollingDeltaY == 0, event.scrollingDeltaX != 0 {
            gestureIsSideways = true
        }
        if scrollsItself || gestureIsSideways {
            super.scrollWheel(with: event)
        } else {
            nextResponder?.scrollWheel(with: event)
        }
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        for item in menu.items where !Self.keptMenuItems.contains(item.identifier?.rawValue ?? "") {
            menu.removeItem(item)
        }
    }

    /// The visual takes no files, links or text dropped on it.
    override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}
}

/// Shows a visual's page in the chat. The page belongs to the visual, which
/// may take it back or show it elsewhere.
struct OrbitAskVisualSurface: NSViewRepresentable {
    // MARK: - Variables

    let webView: OrbitAskVisualWebView

    // MARK: - NSViewRepresentable

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        hold(in: view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        hold(in: view)
    }

    static func dismantleNSView(_ view: NSView, coordinator: ()) {
        for shown in view.subviews { shown.removeFromSuperview() }
    }

    // MARK: - Actions

    private func hold(in view: NSView) {
        guard webView.superview !== view else { return }
        for shown in view.subviews { shown.removeFromSuperview() }
        webView.frame = view.bounds
        webView.autoresizingMask = [.width, .height]
        view.addSubview(webView)
    }
}

extension NSImage {
    /// The picture's pixels.
    var ohmCGImage: CGImage? { cgImage(forProposedRect: nil, context: nil, hints: nil) }
}
