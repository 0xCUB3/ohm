import Foundation
import WebKit

/// Shared sandboxed WebKit configuration, navigation policy, and height-reporting lifecycle
/// for inline Ask visual cards (`ohm-visual`, `svg`, and `mermaid`).
@MainActor
final class OrbitAskVisualDocument: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    // MARK: - Static Variables

    static let heightMessageHandlerName = "ohmVisualHeight"

    private static let heightReporterSource = """
        (function() {
          function report() {
            var root = document.getElementById('ohm-root');
            if (!root) return;
            var h = Math.ceil(root.getBoundingClientRect().height);
            if (h > 0 && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.ohmVisualHeight) {
              window.webkit.messageHandlers.ohmVisualHeight.postMessage(h);
            }
          }
          window.addEventListener('load', report);
          var root = document.getElementById('ohm-root');
          if (root && typeof ResizeObserver !== 'undefined') {
            new ResizeObserver(report).observe(root);
          }
          report();
          setTimeout(report, 60);
        })();
        """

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
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let heightReporter = WKUserScript(
            source: Self.heightReporterSource,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: .defaultClient
        )
        config.userContentController.addUserScript(heightReporter)
        config.userContentController.add(
            self,
            contentWorld: .defaultClient,
            name: Self.heightMessageHandlerName
        )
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
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: heightMessageHandlerName,
            contentWorld: .defaultClient
        )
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
