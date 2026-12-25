import Foundation
import WebKit

/// Observes the result of top-level document calls to WebKit's native
/// `window.open` without deciding whether a window is allowed or creating one.
/// WebKit remains the sole popup policy engine and accepted requests continue to
/// `WKUIDelegate`, where `BrowserPopupCoordinator` preserves opener semantics.
@MainActor
enum BrowserBlockedPopupContentBridge {
    // MARK: - Static Variables

    static let messageHandlerName = "ohmBlockedPopup"
    static let contentWorld = WKContentWorld.ohm

    private static let relay = WebKitScriptMessageRelay(
        messageHandlerName: messageHandlerName,
        eventPrefix: "ohm-popup",
        installedFlag: "__ohmBlockedPopupRelayInstalled",
        pageQueueLimit: 4,
        source: source
    )

    private static let sharedPageScript = WKUserScript(
        source: relay.sharedPageBodySource(),
        injectionTime: .atDocumentStart,
        forMainFrameOnly: relay.forMainFrameOnly,
        in: .page
    )

    // MARK: - Actions

    static func install(
        in userContentController: WKUserContentController,
        receive: @escaping @MainActor (WKScriptMessage) -> Void
    ) -> BrowserScriptMessageProxy {
        relay.install(in: userContentController, sharedPageScript: sharedPageScript, receive: receive)
    }

    static func relaySource(handshakeNonce: String) -> String {
        relay.relaySource(handshakeNonce: handshakeNonce)
    }

    static func pageSource(handshakeNonce: String) -> String {
        relay.pageSource(handshakeNonce: handshakeNonce)
    }

    /// The smallest page-world seam capable of seeing WebKit's rejected result.
    /// A standard function wrapper preserves `name`, `length`, arguments,
    /// receiver, return value, exceptions, and allowed `WindowProxy` values
    /// without exposing a `Proxy` or page-world message handler.
    static let source = #"""
        (() => {
          "use strict";
          __OHM_RELAY_PAGE_HANDSHAKE__
          const descriptor = Object.getOwnPropertyDescriptor(globalThis, "open");
          const nativeOpen = descriptor?.value;
          if (typeof nativeOpen !== "function" || !descriptor || !("value" in descriptor)) {
            return;
          }

          const documentIdentifier = randomName();
          let didReport = false;
          startRelay();

          const observedOpen = function open() {
            const hadUserActivation = globalThis.navigator?.userActivation?.isActive === true;
            const result = Reflect.apply(nativeOpen, this, arguments);
            if (result === null && !hadUserActivation && !didReport) {
              didReport = true;
              sendToRelay({
                version: 1,
                event: "blocked",
                documentIdentifier,
                userActivated: false
              });
            }
            return result;
          };

          if (typeof nativeOpen.length === "number") {
            try {
              Object.defineProperty(observedOpen, "length", {
                value: nativeOpen.length,
                configurable: true,
                enumerable: false,
                writable: false
              });
            } catch (_) {}
          }

          try {
            Object.defineProperty(globalThis, "open", {
              ...descriptor,
              value: observedOpen
            });
          } catch (_) {}
        })();
        """#
}
