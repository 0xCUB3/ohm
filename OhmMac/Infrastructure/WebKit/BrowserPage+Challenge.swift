import Foundation
import WebKit

extension BrowserPage {
    /// Routes a message from the challenge bridge to this page's session, or
    /// one another page's web view sent to that page.
    func receiveChallengeMessage(_ scriptMessage: WKScriptMessage) {
        guard let webView = webKitView else { return }
        if forwardForeignScriptMessage(
            scriptMessage, in: webView, using: { $0.receiveChallengeMessage(scriptMessage) })
        {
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
