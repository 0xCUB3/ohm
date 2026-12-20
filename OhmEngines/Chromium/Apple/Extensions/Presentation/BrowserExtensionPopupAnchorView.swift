import AppKit
import SwiftUI

/// How strongly an extension action's anchor view stands for its action when
/// more than one copy is visible in the same window.
enum BrowserExtensionAnchorStanding: Int, Comparable, Hashable, Sendable {
    case window = 0
    case toolbar = 1
    case sidebar = 2

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// A view that reports how strongly it stands for an extension action.
@MainActor
protocol BrowserExtensionAnchorStandingView: NSView {
    var standing: BrowserExtensionAnchorStanding { get set }
}

extension EnvironmentValues {
    @Entry var browserExtensionAnchorStanding = BrowserExtensionAnchorStanding.window
}

@MainActor
final class BrowserExtensionPopupAnchorView: NSView, BrowserExtensionAnchorStandingView {
    var popupAnchorDidChange: ((BrowserExtensionPopupAnchor) -> Void)?
    /// How strongly the control behind this view stands for its extension
    /// action, which decides between copies of it in one window.
    var standing = BrowserExtensionAnchorStanding.window
    /// The control this view stands for in the keyboard-anchor registry.
    var site: BrowserExtensionToolbarAnchorRegistry.Site? {
        didSet {
            guard site != oldValue else { return }
            if let oldValue {
                BrowserExtensionToolbarAnchorRegistry.unregister(self, as: oldValue)
            }
            if let site, window != nil {
                BrowserExtensionToolbarAnchorRegistry.register(self, as: site)
            }
        }
    }
    private var publishedScreenCenter: CGPoint?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let site {
            if window != nil {
                BrowserExtensionToolbarAnchorRegistry.register(self, as: site)
            } else {
                BrowserExtensionToolbarAnchorRegistry.unregister(self, as: site)
            }
        }
        publishScreenCenter()
    }

    override func layout() {
        super.layout()
        publishScreenCenter()
    }

    private func publishScreenCenter() {
        guard let window else { return }
        let windowRect = convert(bounds, to: nil)
        let screenRect = window.convertToScreen(windowRect)
        let center = CGPoint(x: screenRect.midX, y: screenRect.midY)
        guard center != publishedScreenCenter else { return }
        publishedScreenCenter = center
        popupAnchorDidChange?(BrowserExtensionPopupAnchor(sourceView: self))
    }
}
