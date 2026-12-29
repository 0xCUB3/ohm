import Foundation
import WebKit

// MARK: - Actions - WebKit

extension BrowserChallengeContentBridge {
    static let contentWorld = WKContentWorld.ohm
    private static let userScript = WKUserScript(
        source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: contentWorld)

    /// Installs the bridge in every document `userContentController` serves.
    static func install(
        in userContentController: WKUserContentController,
        receive: @escaping @MainActor (WKScriptMessage) -> Void
    ) -> BrowserScriptMessageProxy {
        userContentController.installContentBridge(
            name: messageHandlerName, userScript: userScript, contentWorld: contentWorld, receive: receive)
    }
}
