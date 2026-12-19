import Foundation
import WebKit

/// Shared sandboxed WebKit configuration, navigation policy, and height-reporting lifecycle
/// for inline Ask visual cards (`ohm-visual`, `svg`, and `mermaid`).
@MainActor
final class OrbitAskVisualDocument: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    // MARK: - Static Variables

    private static let heightMessageHandlerName = "ohmVisualHeight"

    // MARK: - Variables

    private let onHeightChange: @MainActor (CGFloat) -> Void
    private var lastHTML: String = ""

    // MARK: - Initializers

    init(onHeightChange: @escaping @MainActor (CGFloat) -> Void) {
        self.onHeightChange = onHeightChange
    }

    // MARK: - Actions

    func makeWebView(html: String) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(self, name: Self.heightMessageHandlerName)
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        loadIfNeeded(html, in: webView)
        return webView
    }

    func loadIfNeeded(_ html: String, in webView: WKWebView) {
        guard lastHTML != html else { return }
        lastHTML = html
        webView.loadHTMLString(html, baseURL: nil)
    }

    static func dismantle(_ webView: WKWebView) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: heightMessageHandlerName)
        webView.navigationDelegate = nil
    }

    // MARK: - WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        if navigationAction.navigationType == .other,
            navigationAction.request.url?.absoluteString == "about:blank"
        {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == Self.heightMessageHandlerName else { return }
        let reportedHeight: CGFloat?
        if let height = message.body as? CGFloat {
            reportedHeight = height
        } else if let num = message.body as? NSNumber {
            reportedHeight = CGFloat(num.doubleValue)
        } else {
            reportedHeight = nil
        }
        guard let height = reportedHeight, height > 0 else { return }
        onHeightChange(height)
    }
}
