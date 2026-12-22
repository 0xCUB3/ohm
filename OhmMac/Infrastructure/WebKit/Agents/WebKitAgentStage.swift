import AppKit
import WebKit

/// Where a WebKit page an agent works in lives while none of the person's windows shows it.
///
/// WebKit hides a page in no window: its `visibilityState` is hidden, animation frames and lazy content stop, timers
/// slow down, and a field that takes focus fires no focus or blur events. So the page moves to a window of its own that
/// never shows: transparent, below the desktop, out of every menu, window list and screen recording, and deaf to the
/// pointer. The window tells WebKit it is key, which makes the page count as focused, but never becomes key, so the
/// person's key window, first responder and menus stay as they are. A window of the person's that shows the page takes
/// its view back by itself, and the agent letting go ends the stage, so nothing renders once it is done.
@MainActor
final class WebKitAgentStage {
    // MARK: - Types

    private final class StageWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }

        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
        override func isAccessibilityElement() -> Bool { false }
        override func accessibilityChildren() -> [Any]? { [] }
    }

    private typealias SetFlag = @convention(c) (WKWebView, Selector, Bool) -> Void

    // MARK: - Static Variables

    private static let occlusionSelector = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")

    // MARK: - Variables

    private weak var webView: WKWebView?
    private let size: CGSize
    private var window: StageWindow?
    private var isHeld = true

    // MARK: - Initializers

    init(for webView: WKWebView, size: CGSize) {
        self.webView = webView
        self.size = size
        Self.detectOcclusion(false, of: webView)
        (webView as? BrowserDesktopWebView)?.onWindowChange = { [weak self] in
            // The view has yet to finish moving when its window changes.
            Task { @MainActor in self?.settle() }
        }
        settle()
    }

    // MARK: - Actions

    /// Lets the page go back to resting where it is, or in no window.
    func end() {
        isHeld = false
        guard let webView else { return close() }
        (webView as? BrowserDesktopWebView)?.onWindowChange = nil
        Self.detectOcclusion(true, of: webView)
        if webView.window === window { webView.removeFromSuperview() }
        close()
    }

    /// Takes the page in when it is in no window, and folds the stage once a window of the person's has it.
    private func settle() {
        guard isHeld, let webView else { return close() }
        guard let current = webView.window else { return stage(webView) }
        if current !== window { close() }
    }

    private func stage(_ webView: WKWebView) {
        // A host that let the view go for a moment, as in a tab switch, may still hold it out of a window.
        guard webView.superview == nil || webView.superview?.window == nil else { return }
        let frame = CGRect(origin: .zero, size: webView.frame.isEmpty ? size : webView.frame.size)
        let window = window ?? makeWindow(frame)
        self.window = window
        window.setContentSize(frame.size)
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.frame = frame
        webView.alphaValue = 1
        window.contentView?.addSubview(webView)
        window.orderBack(nil)
        window.makeFirstResponder(webView)
    }

    private func makeWindow(_ frame: CGRect) -> StageWindow {
        let window = StageWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        window.isExcludedFromWindowsMenu = true
        window.animationBehavior = .none
        window.ignoresMouseEvents = true
        window.sharingType = .none
        window.hasShadow = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.alphaValue = 0
        return window
    }

    private func close() {
        window?.orderOut(nil)
        window?.close()
        window = nil
    }

    /// WebKit also hides a page whose window other windows cover, which the stage always is, and which the person's
    /// own window may be while an agent works in a tab it shows.
    private static func detectOcclusion(_ detects: Bool, of webView: WKWebView) {
        guard webView.responds(to: occlusionSelector) else { return }
        unsafeBitCast(webView.method(for: occlusionSelector), to: SetFlag.self)(webView, occlusionSelector, detects)
    }
}
