import Foundation
import WebKit

/// Observes the result of top-level document calls to WebKit's native
/// `window.open` without deciding whether a window is allowed or creating one.
/// WebKit remains the sole popup policy engine and accepted requests continue to
/// `WKUIDelegate`, where `BrowserPopupCoordinator` preserves opener semantics.
@MainActor
enum BrowserBlockedPopupContentBridge {
    static let messageHandlerName = "ohmBlockedPopup"
    static let contentWorld = WKContentWorld.ohm

    static func install(
        in userContentController: WKUserContentController,
        receive: @escaping @MainActor (WKScriptMessage) -> Void
    ) -> BrowserScriptMessageProxy {
        let handshakeNonce = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let proxy = BrowserScriptMessageProxy(receive: receive)
        userContentController.add(
            proxy,
            contentWorld: contentWorld,
            name: messageHandlerName
        )
        userContentController.addUserScript(
            WKUserScript(
                source: relaySource(handshakeNonce: handshakeNonce),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: contentWorld
            )
        )
        userContentController.addUserScript(
            WKUserScript(
                source: pageSource(handshakeNonce: handshakeNonce),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .page
            )
        )
        return proxy
    }

    static func relaySource(handshakeNonce: String) -> String {
        let handshakeEvent = jsonStringLiteral("ohm-popup-hs-\(handshakeNonce)")
        let readyEvent = jsonStringLiteral("ohm-popup-rdy-\(handshakeNonce)")
        return """
            (() => {
              "use strict";
              if (globalThis.__ohmBlockedPopupRelayInstalled) return;
              globalThis.__ohmBlockedPopupRelayInstalled = true;
              const HANDSHAKE_EVENT = \(handshakeEvent);
              const READY_EVENT = \(readyEvent);
              const handler = webkit.messageHandlers.ohmBlockedPopup;
              if (!handler || typeof handler.postMessage !== "function") return;
              const add = EventTarget.prototype.addEventListener;
              const remove = EventTarget.prototype.removeEventListener;
              const dispatch = EventTarget.prototype.dispatchEvent;
              const stop = Event.prototype.stopImmediatePropagation;
              const CE = CustomEvent;
              const parse = JSON.parse;
              const stringify = JSON.stringify;
              const detailOf = Object.getOwnPropertyDescriptor(CE.prototype, "detail")?.get;
              let active = false;

              const onHandshake = (ev) => {
                stop.call(ev);
                if (active) return;
                let info;
                try {
                  const raw = detailOf ? detailOf.call(ev) : ev.detail;
                  info = typeof raw === "string" ? parse(raw) : raw;
                } catch (_) {
                  return;
                }
                if (!info || typeof info.reqEvent !== "string" || !info.reqEvent) return;
                if (typeof info.resEvent !== "string" || !info.resEvent) return;
                active = true;
                remove.call(document, HANDSHAKE_EVENT, onHandshake, true);
                add.call(document, info.reqEvent, (reqEv) => {
                  stop.call(reqEv);
                  try {
                    const raw = detailOf ? detailOf.call(reqEv) : reqEv.detail;
                    const payload = typeof raw === "string" ? parse(raw) : raw;
                    if (payload && typeof payload === "object") handler.postMessage(payload);
                  } catch (_) {}
                }, { capture: true });
                dispatch.call(document, new CE(info.resEvent, { detail: stringify({ __ohmAck: true }) }));
              };
              add.call(document, HANDSHAKE_EVENT, onHandshake, { capture: true });
              dispatch.call(document, new CE(READY_EVENT));
            })();
            """
    }

    static func pageSource(handshakeNonce: String) -> String {
        let handshakeEvent = jsonStringLiteral("ohm-popup-hs-\(handshakeNonce)")
        let readyEvent = jsonStringLiteral("ohm-popup-rdy-\(handshakeNonce)")
        return
            source
            .replacingOccurrences(of: "__OHM_POPUP_HANDSHAKE_EVENT__", with: handshakeEvent)
            .replacingOccurrences(of: "__OHM_POPUP_READY_EVENT__", with: readyEvent)
    }

    private static func jsonStringLiteral(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
            let array = String(data: data, encoding: .utf8),
            array.count >= 2
        else { return "\"\"" }
        return String(array.dropFirst().dropLast())
    }

    /// The smallest page-world seam capable of seeing WebKit's rejected result.
    /// A standard function wrapper preserves `name`, `length`, arguments,
    /// receiver, return value, exceptions, and allowed `WindowProxy` values
    /// without exposing a `Proxy` or page-world message handler.
    static let source = #"""
        (() => {
          "use strict";
          const descriptor = Object.getOwnPropertyDescriptor(globalThis, "open");
          const nativeOpen = descriptor?.value;
          if (typeof nativeOpen !== "function" || !descriptor || !("value" in descriptor)) {
            return;
          }

          const HANDSHAKE_EVENT = __OHM_POPUP_HANDSHAKE_EVENT__;
          const READY_EVENT = __OHM_POPUP_READY_EVENT__;
          const add = EventTarget.prototype.addEventListener;
          const remove = EventTarget.prototype.removeEventListener;
          const dispatch = EventTarget.prototype.dispatchEvent;
          const stop = Event.prototype.stopImmediatePropagation;
          const CE = CustomEvent;
          const stringify = JSON.stringify;
          const parse = JSON.parse;
          const detailOf = Object.getOwnPropertyDescriptor(CE.prototype, "detail")?.get;
          const randomName = () => {
            if (typeof globalThis.crypto?.randomUUID === "function") {
              return globalThis.crypto.randomUUID();
            }
            const bytes = new Uint8Array(16);
            globalThis.crypto.getRandomValues(bytes);
            return Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
          };
          const reqEvent = randomName();
          const resEvent = randomName();
          const documentIdentifier = randomName();
          let didReport = false;
          let relayReady = false;
          const pendingToRelay = [];

          const flushToRelay = () => {
            while (relayReady && pendingToRelay.length) {
              try {
                dispatch.call(document, new CE(reqEvent, {
                  detail: stringify(pendingToRelay.shift())
                }));
              } catch (_) {}
            }
          };

          const post = (payload) => {
            if (!relayReady) {
              if (pendingToRelay.length < 4) pendingToRelay.push(payload);
              return;
            }
            try {
              dispatch.call(document, new CE(reqEvent, { detail: stringify(payload) }));
            } catch (_) {}
          };

          const sendHandshake = () => {
            dispatch.call(document, new CE(HANDSHAKE_EVENT, {
              detail: stringify({ reqEvent, resEvent })
            }));
          };

          const onRelayReady = (ev) => {
            stop.call(ev);
            remove.call(document, READY_EVENT, onRelayReady, true);
            if (!relayReady) sendHandshake();
          };

          const onAck = (ev) => {
            stop.call(ev);
            try {
              const raw = detailOf ? detailOf.call(ev) : ev.detail;
              const message = typeof raw === "string" ? parse(raw) : raw;
              if (message && message.__ohmAck === true) {
                relayReady = true;
                remove.call(document, READY_EVENT, onRelayReady, true);
                remove.call(document, resEvent, onAck, true);
                flushToRelay();
              }
            } catch (_) {}
          };

          add.call(document, READY_EVENT, onRelayReady, { capture: true });
          add.call(document, resEvent, onAck, { capture: true });
          sendHandshake();

          const observedOpen = function open() {
            const hadUserActivation = globalThis.navigator?.userActivation?.isActive === true;
            const result = Reflect.apply(nativeOpen, this, arguments);
            if (result === null && !hadUserActivation && !didReport) {
              didReport = true;
              post({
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
