import AppKit
import WebKit

/// Shows an extension's own pages, such as its settings, in one window per
/// extension. WebKit runs such a page only in a view built for that
/// extension, which a browser tab's never is.
@available(macOS 15.4, *)
@MainActor
final class WebKitExtensionPages: NSObject, NSWindowDelegate, WKUIDelegate, WKNavigationDelegate {
    // MARK: - Static Variables

    /// How soon after a person used an extension it may open a page of its own.
    private static let actionLifetime: TimeInterval = 5
    private static var nextTopLeft = NSPoint.zero

    // MARK: - Variables

    private unowned let store: WebKitExtensionStore
    private var windows: [ObjectIdentifier: NSWindow] = [:]
    private var lastAction = Date.distantPast
    /// Whether the person is using an extension.
    var hasPersonActed: Bool { Date.now.timeIntervalSince(lastAction) < Self.actionLifetime }

    // MARK: - Initializers

    init(store: WebKitExtensionStore) {
        self.store = store
    }

    // MARK: - Actions - Showing

    func personActed() { lastAction = .now }

    /// An extension asked for the page itself, which it may only while the person is using it.
    func showIfPersonActed(_ url: URL, of context: WKWebExtensionContext) {
        guard hasPersonActed else { return }
        show(url, of: context)
    }

    func show(_ url: URL, of context: WKWebExtensionContext) {
        let key = ObjectIdentifier(context)
        if let window = windows[key], let webView = window.contentView as? WKWebView {
            webView.load(URLRequest(url: url))
            window.makeKeyAndOrderFront(nil)
            return
        }
        guard let configuration = context.webViewConfiguration else { return }
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 860, height: 640), configuration: configuration)
        webView.underPageBackgroundColor = .windowBackgroundColor
        webView.uiDelegate = self
        webView.navigationDelegate = self
        let window = NSWindow(
            contentRect: webView.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = context.webExtension.displayName ?? String(localized: "Extension")
        window.isReleasedWhenClosed = false
        window.contentView = webView
        window.delegate = self
        Self.nextTopLeft = window.cascadeTopLeft(from: Self.nextTopLeft)
        windows[key] = window
        webView.load(URLRequest(url: url))
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: - Actions - Window

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        windows = windows.filter { $0.value !== window }
    }

    // MARK: - Actions - Navigation

    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        open(navigationAction.request.url)
        return nil
    }

    /// A link to the web leaves the extension's window for a tab.
    func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard navigationAction.targetFrame?.isMainFrame == true, let url = navigationAction.request.url,
            url.webScheme != nil
        else { return .allow }
        open(url)
        return .cancel
    }

    private func open(_ url: URL?) {
        guard let url, url.webScheme != nil else { return }
        store.openInBrowser(url)
    }
}
