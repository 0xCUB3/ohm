import Foundation
import WebKit

/// WebKit runs Ohm's Media Session relay in the isolated Ohm world and
/// addresses it by the document identifier the coordinator issued.
@MainActor
final class BrowserWebKitMediaSessionTransport: BrowserMediaSessionTransport {
    private(set) weak var webView: WKWebView?

    init(webView: WKWebView) {
        self.webView = webView
    }

    var mediaSessionLocation: String? { webView?.url?.absoluteString }

    func activateMediaSession(documentIdentifier: String) {
        call(
            "globalThis.__ohmMediaSessionRelay?.activate(documentIdentifier);",
            ["documentIdentifier": documentIdentifier]
        )
    }

    func setMediaSessionMuted(_ muted: Bool, documentIdentifier: String) {
        call(
            """
            globalThis.__ohmMediaSessionRelay?.setMuted(
              muted,
              documentIdentifier
            );
            """,
            ["muted": muted, "documentIdentifier": documentIdentifier]
        )
    }

    private func call(_ body: String, _ arguments: [String: Any]) {
        Task { @MainActor [weak webView] in
            _ = try? await webView?.callAsyncJavaScript(
                body,
                arguments: arguments,
                in: nil,
                contentWorld: BrowserMediaSessionContentBridge.contentWorld
            )
        }
    }
}
