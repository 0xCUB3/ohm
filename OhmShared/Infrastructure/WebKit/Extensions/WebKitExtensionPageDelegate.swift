import WebKit

/// Shared action-lifetime and web-link routing delegate for extension pages on macOS and iOS.
@available(macOS 15.4, *)
@MainActor
final class WebKitExtensionPageDelegate: NSObject, WKUIDelegate, WKNavigationDelegate {
    // MARK: - Static Variables

    /// How soon after a person used an extension it may open a page of its own.
    private static let actionLifetime: TimeInterval = 5

    // MARK: - Variables

    private let onOpenInBrowser: @MainActor (URL) -> Void
    private var lastAction = Date.distantPast
    /// Whether the person is using an extension.
    var hasPersonActed: Bool { Date.now.timeIntervalSince(lastAction) < Self.actionLifetime }

    // MARK: - Initializers

    init(onOpenInBrowser: @escaping @MainActor (URL) -> Void) {
        self.onOpenInBrowser = onOpenInBrowser
    }

    // MARK: - Actions

    func personActed() { lastAction = .now }

    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        open(navigationAction.request.url)
        return nil
    }

    /// A link to the web leaves the extension's window or sheet for a browser tab.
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
        onOpenInBrowser(url)
    }
}
