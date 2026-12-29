import Foundation
import WebKit

/// Forwards a content bridge's messages to `receive` without becoming a retain
/// cycle.
///
/// `WKUserContentController` owns every handler it is given, and the page owns
/// the controller. A page hands over this proxy and captures itself weakly in
/// `receive`.
@MainActor
final class BrowserScriptMessageProxy: NSObject, WKScriptMessageHandler {
    private let receive: @MainActor (WKScriptMessage) -> Void

    init(receive: @escaping @MainActor (WKScriptMessage) -> Void) {
        self.receive = receive
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        receive(message)
    }
}

extension WKUserContentController {
    /// Registers a content bridge's script message handler and document-start user script together.
    @MainActor
    @discardableResult
    func installContentBridge(
        name: String,
        userScript: WKUserScript,
        contentWorld: WKContentWorld = .ohm,
        receive: @escaping @MainActor (WKScriptMessage) -> Void
    ) -> BrowserScriptMessageProxy {
        let proxy = BrowserScriptMessageProxy(receive: receive)
        add(proxy, contentWorld: contentWorld, name: name)
        addUserScript(userScript)
        return proxy
    }
}

extension WKWebView {
    /// Observes a KVO property and runs `action` synchronously on the main actor when already on the main thread.
    func observeOnMain<Value>(
        _ keyPath: KeyPath<WKWebView, Value>,
        options: NSKeyValueObservingOptions = [.new],
        _ action: @escaping @MainActor (WKWebView) -> Void
    ) -> NSKeyValueObservation {
        observe(keyPath, options: options) { webView, _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { action(webView) }
            } else {
                Task { @MainActor in action(webView) }
            }
        }
    }
}
