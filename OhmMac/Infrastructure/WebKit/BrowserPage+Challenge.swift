import Foundation
import WebKit

extension BrowserPage {
    /// Routes a message from the challenge bridge to this page's session. A
    /// popup shares its opener's user content controller, so a message another
    /// page's web view sent goes to that page.
    func receiveChallengeMessage(_ scriptMessage: WKScriptMessage) {
        guard let webView = webKitView else { return }
        if let source = scriptMessage.webView, source !== webView {
            webKitEnginePage?.binding?.page(showing: source)?.host?.receiveChallengeMessage(scriptMessage)
            return
        }
        let origin = scriptMessage.frameInfo.securityOrigin
        challengeSession?.receive(
            scriptMessage.body,
            from: BrowserContentFrame(
                isMainFrame: scriptMessage.frameInfo.isMainFrame,
                securityProtocol: origin.protocol, host: origin.host, port: origin.port,
                handle: scriptMessage.frameInfo))
    }
}
