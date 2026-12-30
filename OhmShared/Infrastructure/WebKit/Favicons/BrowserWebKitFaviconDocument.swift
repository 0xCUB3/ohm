import Foundation
import WebKit

@MainActor
final class BrowserWebKitFaviconDocument: BrowserFaviconDocument {
    private let webView: WKWebView
    private let profileID: UUID

    init(webView: WKWebView, profileID: UUID) {
        self.webView = webView
        self.profileID = profileID
    }

    var url: URL? { webView.url }

    func capture() async -> Data? {
        await BrowserFaviconCapture.capture(from: webView)
    }

    /// A private page has only the icon it brings itself, as what the shared loader keeps could outlive its session.
    func fallback(for url: URL) async -> Data? {
        guard webView.configuration.websiteDataStore.isPersistent else { return nil }
        return await BrowserFaviconFallbackLoader.shared.data(for: url, profileID: profileID)
    }
}
