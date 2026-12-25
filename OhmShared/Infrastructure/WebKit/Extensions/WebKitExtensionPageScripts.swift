import WebKit

/// Runs the scripts an extension adds to a page whose security policy names
/// no such source, as Chrome does. Under `strict-dynamic` WebKit refuses
/// them without telling the extension, which then waits for good. The file
/// still comes through WebKit, so a page gets only what the extension lists
/// for it, and it runs as the page's own script would.
@available(macOS 15.4, *)
@MainActor
final class WebKitExtensionPageScripts: NSObject, WKScriptMessageHandlerWithReply {
    // MARK: - Static Variables

    private static let shared = WebKitExtensionPageScripts()
    private static let handlerName = "ohmExtensionScript"
    private static let world = WKContentWorld.world(name: "OhmExtensionScripts")
    private static let installed = NSHashTable<WKUserContentController>.weakObjects()
    private static let userScript = WKUserScript(
        source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world)

    // MARK: - Actions - Pages

    static func install(in controller: WKUserContentController) {
        guard !installed.contains(controller) else { return }
        installed.add(controller)
        controller.addScriptMessageHandler(shared, contentWorld: world, name: handlerName)
        controller.addUserScript(userScript)
    }

    func userContentController(
        _ controller: WKUserContentController, didReceive message: WKScriptMessage
    ) async -> (Any?, String?) {
        guard let source = message.body as? String, let webView = message.webView else { return (nil, "No script") }
        do {
            _ = try await webView.evaluateJavaScript("\(source)\n;null", in: message.frameInfo, contentWorld: .page)
            return (nil, nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    // MARK: - Script

    /// The violation names the file but not its element, and outside the
    /// extension's own world the element's address is masked, so each
    /// violation takes the first refused element not yet answered.
    private static let script = #"""
        (function() {
          var answered = new WeakSet();
          document.addEventListener('securitypolicyviolation', async function(event) {
            var address = event.blockedURI;
            if (event.disposition !== 'enforce' || !address.startsWith('webkit-extension://')) return;
            var element = Array.from(document.scripts).find(function(script) {
              return !answered.has(script) && /^webkit-(extension|masked-url):/.test(script.src);
            });
            if (!element) return;
            answered.add(element);
            var outcome = 'error';
            try {
              var response = await fetch(address);
              if (response.ok) {
                await webkit.messageHandlers.ohmExtensionScript.postMessage(await response.text());
                outcome = 'load';
              }
            } catch (_) {}
            element.dispatchEvent(new Event(outcome));
          }, true);
        })();
        """#
}
