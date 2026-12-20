import Foundation
import WebKit

/// WebKit evaluates Reader Mode in its own isolated content world in the
/// web view's main frame.
@MainActor
enum BrowserReaderModeController {
    // MARK: - Static Variables

    static let contentWorld = WKContentWorld.world(name: "Ohm.ReaderMode")

    // MARK: - Actions - WebKit

    fileprivate static func evaluator(in webView: WKWebView) -> BrowserContentReaderModeDocument.Evaluate {
        { [weak webView] body, arguments in
            try await webView?.callAsyncJavaScript(
                body,
                arguments: arguments,
                in: nil,
                contentWorld: contentWorld
            )
        }
    }
}

extension BrowserContentReaderModeDocument {
    /// WebKit-backed Reader Mode document for macOS and iOS pages.
    convenience init(webView: WKWebView, translation: BrowserPageTranslation) {
        self.init(
            url: { [weak webView] in webView?.url },
            translation: translation,
            evaluate: BrowserReaderModeController.evaluator(in: webView)
        )
    }
}
