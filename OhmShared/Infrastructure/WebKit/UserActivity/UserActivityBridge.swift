import WebKit

@MainActor
enum BrowserUserActivityBridge {
    static let messageHandlerName = "ohmUserActivity"
    static let contentWorld = WKContentWorld.ohm
    private static let userScript = WKUserScript(
        source: source,
        injectionTime: .atDocumentStart,
        forMainFrameOnly: false,
        in: contentWorld
    )

    static func install(
        in userContentController: WKUserContentController,
        receive: @escaping @MainActor () -> Void
    ) -> BrowserScriptMessageProxy {
        userContentController.installContentBridge(
            name: messageHandlerName, userScript: userScript, contentWorld: contentWorld
        ) { message in
            guard message.name == messageHandlerName else { return }
            receive()
        }
    }

    private static let source = #"""
        (() => {
          let lastSignal = -Infinity;
          let trailingSignal = 0;
          const deliver = () => {
            trailingSignal = 0;
            lastSignal = performance.now();
            try {
              globalThis.webkit.messageHandlers.ohmUserActivity.postMessage(true);
            } catch (_) {}
          };
          const signal = event => {
            if (!event.isTrusted) return;
            const now = performance.now();
            const remaining = 15000 - (now - lastSignal);
            if (remaining <= 0) {
              if (trailingSignal) clearTimeout(trailingSignal);
              deliver();
              return;
            }
            if (trailingSignal) clearTimeout(trailingSignal);
            trailingSignal = setTimeout(deliver, remaining);
          };
          for (const type of ["pointerdown", "keydown", "wheel", "touchstart"]) {
            globalThis.addEventListener(type, signal, { capture: true, passive: true });
          }
        })();
        """#
}
