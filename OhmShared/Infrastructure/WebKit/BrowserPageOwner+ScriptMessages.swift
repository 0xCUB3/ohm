import Foundation
import WebKit

// MARK: - Actions - Script messages

extension BrowserPageOwner {
    // Each message goes to the page whose web view sent it.

    func routeGeolocationMessage(_ message: WKScriptMessage) {
        residentPage(sending: message)?.receiveGeolocationMessage(message)
    }

    func routeBlockedPopupMessage(_ message: WKScriptMessage) {
        residentPage(sending: message)?.receiveBlockedPopupMessage(message)
    }

    func routeMediaSessionMessage(_ message: WKScriptMessage) {
        residentPage(sending: message)?.receiveMediaSessionMessage(message)
    }

    /// The resident page whose web view posted `message`.
    func residentPage(sending message: WKScriptMessage) -> BrowserPlatformPage? {
        guard let sourceWebView = message.webView else { return nil }
        return host.residentPages.first { $0.webKitView === sourceWebView }
    }
}
