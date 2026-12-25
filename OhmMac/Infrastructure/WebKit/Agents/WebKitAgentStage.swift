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
    private static let topChromeHeight: CGFloat = 52
    private static let defaultWindowInset = CGPoint(x: 40, y: 40)
    private static let activeStages = NSMapTable<NSView, WebKitAgentStage>.weakToWeakObjects()

    // MARK: - Variables

    private weak var webView: WKWebView?
    private let size: CGSize
    private var configuredSize: CGSize?
    private var appearance: NSAppearance?
    private let originalAppearance: NSAppearance?
    private var window: StageWindow?
    private var isHeld = true

    // MARK: - Initializers

    init(for webView: WKWebView, size: CGSize) {
        self.webView = webView
        self.size = size
        self.originalAppearance = webView.appearance
        Self.activeStages.setObject(self, forKey: webView)
        Self.detectOcclusion(false, of: webView)
        (webView as? BrowserDesktopWebView)?.onWindowChange = { [weak self] in
            // The view has yet to finish moving when its window changes.
            Task { @MainActor in self?.settle() }
        }
        settle()
    }

    // MARK: - Actions

    @discardableResult
    static func configure(for view: NSView, size: CGSize?, appearance: NSAppearance?) -> Bool {
        guard let stage = activeStages.object(forKey: view) else { return false }
        stage.configure(size: size, appearance: appearance)
        return true
    }

    /// Updates a staged page's viewport size and/or effective appearance without affecting other windows.
    func configure(size: CGSize?, appearance: NSAppearance?) {
        if let size, size.width >= 1, size.height >= 1 {
            configuredSize = size
        } else if size == nil {
            configuredSize = nil
        }
        self.appearance = appearance
        guard let webView else { return }
        if let window {
            if let targetSize = configuredSize ?? (size == nil ? self.size : nil) {
                let referenceWindow = Self.activeReferenceWindow()
                let screen = window.screen ?? referenceWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first
                let contentRect = Self.contentRect(size: targetSize, matching: referenceWindow, on: screen)
                window.setFrame(window.frameRect(forContentRect: contentRect), display: false)
                webView.frame = CGRect(origin: .zero, size: targetSize)
            }
            window.appearance = appearance
        }
        webView.appearance = appearance ?? originalAppearance
        webView.layoutSubtreeIfNeeded()
    }

    /// Lets the page go back to resting where it is, or in no window.
    func end() {
        isHeld = false
        configuredSize = nil
        appearance = nil
        guard let webView else { return close() }
        Self.activeStages.removeObject(forKey: webView)
        (webView as? BrowserDesktopWebView)?.onWindowChange = nil
        webView.appearance = originalAppearance
        Self.detectOcclusion(true, of: webView)
        if webView.window === window { webView.removeFromSuperview() }
        close()
    }

    /// Re-stages a held page immediately before native input delivery so a recent
    /// detach never falls back to synthetic events while `onWindowChange` drains.
    func ensureStaged() {
        settle()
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
        let contentSize = configuredSize ?? (webView.frame.isEmpty ? size : webView.frame.size)
        let referenceWindow = Self.activeReferenceWindow()
        let screen = referenceWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let contentRect = Self.contentRect(size: contentSize, matching: referenceWindow, on: screen)
        let window = window ?? makeWindow(contentRect, on: screen)
        self.window = window
        // Place the window at the target screen's global coordinates so backingScaleFactor, screenX/Y,
        // and outerHeight > innerHeight reflect the active browser display.
        window.setFrame(window.frameRect(forContentRect: contentRect), display: false)
        window.appearance = appearance
        webView.appearance = appearance ?? originalAppearance
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.frame = CGRect(origin: .zero, size: contentSize)
        webView.alphaValue = 1
        window.contentView?.addSubview(webView)
        window.orderBack(nil)
        window.makeFirstResponder(webView)
    }

    private func makeWindow(_ contentRect: CGRect, on screen: NSScreen?) -> StageWindow {
        // `NSWindow(contentRect:styleMask:backing:defer:screen:)` interprets `contentRect.origin`
        // relative to `screen.frame.origin` when `screen` is non-nil.
        let localOrigin =
            screen.map { CGPoint(x: contentRect.origin.x - $0.frame.minX, y: contentRect.origin.y - $0.frame.minY) }
            ?? contentRect.origin
        let localRect = CGRect(origin: localOrigin, size: contentRect.size)
        let window = StageWindow(
            contentRect: localRect, styleMask: [.titled], backing: .buffered, defer: false, screen: screen)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.standardWindowButton(.closeButton)?.isHidden = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.isReleasedWhenClosed = false
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        window.isExcludedFromWindowsMenu = true
        window.animationBehavior = .none
        window.acceptsMouseMovedEvents = true
        window.ignoresMouseEvents = true
        window.sharingType = .none
        window.hasShadow = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.alphaValue = 0
        return window
    }

    private static func activeReferenceWindow() -> NSWindow? {
        guard let app = NSApp else { return nil }
        if let main = app.mainWindow, !(main is StageWindow), main.isVisible { return main }
        if let key = app.keyWindow, !(key is StageWindow), key.isVisible { return key }
        return app.windows.first { !($0 is StageWindow) && $0.isVisible && $0.canBecomeMain }
    }

    private static func contentRect(
        size contentSize: CGSize, matching referenceWindow: NSWindow?, on screen: NSScreen?
    ) -> CGRect {
        let origin: CGPoint
        if let referenceWindow {
            origin = referenceWindow.convertToScreen(referenceWindow.contentLayoutRect).origin
        } else if let visibleFrame = screen?.visibleFrame {
            origin = CGPoint(
                x: visibleFrame.minX + defaultWindowInset.x,
                y: max(visibleFrame.minY, visibleFrame.maxY - contentSize.height - topChromeHeight))
        } else {
            origin = defaultWindowInset
        }
        return CGRect(origin: origin, size: contentSize)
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
