import Foundation
import WebKit

/// Supplies the foreground Notifications API that public embedded WebKit does
/// not host itself. The bridge runs only in the main frame and native code
/// validates the frame, origin, Space decision, and system authorization again
/// before acting on any message.
@MainActor
enum BrowserHostedWebNotificationContentBridge {
    static let messageHandlerName = "ohmHostedNotifications"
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
        let handshakeEvent = jsonStringLiteral("ohm-notif-hs-\(handshakeNonce)")
        let readyEvent = jsonStringLiteral("ohm-notif-rdy-\(handshakeNonce)")
        return """
            (() => {
              "use strict";
              if (globalThis.__ohmHostedNotificationRelayInstalled) return;
              globalThis.__ohmHostedNotificationRelayInstalled = true;
              const HANDSHAKE_EVENT = \(handshakeEvent);
              const READY_EVENT = \(readyEvent);
              const handler = webkit.messageHandlers.ohmHostedNotifications;
              if (!handler || typeof handler.postMessage !== "function") return;
              const add = EventTarget.prototype.addEventListener;
              const remove = EventTarget.prototype.removeEventListener;
              const dispatch = EventTarget.prototype.dispatchEvent;
              const stop = Event.prototype.stopImmediatePropagation;
              const CE = CustomEvent;
              const parse = JSON.parse;
              const stringify = JSON.stringify;
              const detailOf = Object.getOwnPropertyDescriptor(CE.prototype, "detail")?.get;
              let resEvent = null;
              let active = false;
              const pendingToPage = [];

              const dispatchToPage = (payload) => {
                if (!resEvent) {
                  if (pendingToPage.length < 32) pendingToPage.push(payload);
                  return;
                }
                try {
                  dispatch.call(document, new CE(resEvent, { detail: stringify(payload) }));
                } catch (_) {}
              };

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
                resEvent = info.resEvent;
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
                dispatchToPage({ __ohmAck: true });
                while (pendingToPage.length) {
                  dispatchToPage(pendingToPage.shift());
                }
              };
              add.call(document, HANDSHAKE_EVENT, onHandshake, { capture: true });
              dispatch.call(document, new CE(READY_EVENT));

              Object.defineProperty(globalThis, "__ohmHostedNotificationRelay", {
                value: Object.freeze({ receive: dispatchToPage }),
                configurable: false,
                enumerable: false,
                writable: false
              });
            })();
            """
    }

    static func pageSource(handshakeNonce: String) -> String {
        let handshakeEvent = jsonStringLiteral("ohm-notif-hs-\(handshakeNonce)")
        let readyEvent = jsonStringLiteral("ohm-notif-rdy-\(handshakeNonce)")
        return
            source
            .replacingOccurrences(of: "__OHM_NOTIF_HANDSHAKE_EVENT__", with: handshakeEvent)
            .replacingOccurrences(of: "__OHM_NOTIF_READY_EVENT__", with: readyEvent)
    }

    private static func jsonStringLiteral(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
            let array = String(data: data, encoding: .utf8),
            array.count >= 2
        else { return "\"\"" }
        return String(array.dropFirst().dropLast())
    }

    static let source = #"""
        (() => {
          "use strict";
          if (!globalThis.isSecureContext) return;

          const HANDSHAKE_EVENT = __OHM_NOTIF_HANDSHAKE_EVENT__;
          const READY_EVENT = __OHM_NOTIF_READY_EVENT__;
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
          const instances = new Map();
          const identifiers = new WeakMap();
          const eventHandlers = new WeakMap();
          const pendingPermissions = new Map();
          let nextIdentifier = 1;
          let permission = "default";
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

          const post = (body) => {
            const payload = { version: 1, ...body };
            if (!relayReady) {
              if (pendingToRelay.length < 32) pendingToRelay.push(payload);
              return;
            }
            try {
              dispatch.call(document, new CE(reqEvent, {
                detail: stringify(payload)
              }));
            } catch (_) {}
          };

          const emit = (notification, type) => {
            if (!notification) return;
            notification.dispatchEvent(new Event(type));
          };

          class Notification extends EventTarget {
            static get permission() { return permission; }
            static get maxActions() { return 0; }

            static requestPermission(callback) {
              const requestID = `permission-${nextIdentifier++}`;
              const result = new Promise((resolve) => {
                pendingPermissions.set(requestID, { resolve, callback });
                post({ action: "requestPermission", requestID });
              });
              return result;
            }

            constructor(title, options = {}) {
              super();
              if (permission !== "granted") {
                throw new DOMException(
                  "Notification permission has not been granted for this origin.",
                  "NotAllowedError"
                );
              }
              this.title = String(title);
              this.body = options.body == null ? "" : String(options.body);
              this.tag = options.tag == null ? "" : String(options.tag);
              this.lang = options.lang == null ? "" : String(options.lang);
              this.dir = options.dir === "rtl" ? "rtl" : options.dir === "ltr" ? "ltr" : "auto";
              this.data = options.data;
              this.silent = options.silent === true;
              this.requireInteraction = false;
              this.renotify = false;
              this.vibrate = [];
              this.actions = [];
              this.badge = "";
              this.icon = options.icon == null ? "" : String(options.icon);
              this.image = options.image == null ? "" : String(options.image);
              this.timestamp = Number.isFinite(options.timestamp) ? options.timestamp : Date.now();
              const identifier = `notification-${nextIdentifier++}`;
              identifiers.set(this, identifier);
              eventHandlers.set(this, Object.create(null));
              instances.set(identifier, this);
              post({
                action: "create",
                identifier,
                title: this.title,
                body: this.body,
                silent: this.silent
              });
            }

            close() {
              const identifier = identifiers.get(this);
              if (!identifier || !instances.delete(identifier)) return;
              post({ action: "close", identifier });
              emit(this, "close");
            }
          }

          for (const type of ["click", "show", "error", "close"]) {
            Object.defineProperty(Notification.prototype, `on${type}`, {
              configurable: true,
              enumerable: true,
              get() { return eventHandlers.get(this)?.[type] || null; },
              set(value) {
                let handlers = eventHandlers.get(this);
                if (!handlers) {
                  handlers = Object.create(null);
                  eventHandlers.set(this, handlers);
                }
                if (handlers[type]) this.removeEventListener(type, handlers[type]);
                handlers[type] = typeof value === "function" ? value : null;
                if (handlers[type]) this.addEventListener(type, handlers[type]);
              }
            });
          }

          const receiveFromNative = (message) => {
            if (!message || typeof message !== "object") return;
            if (message.type === "permission") {
              permission = message.permission === "granted"
                ? "granted"
                : message.permission === "denied" ? "denied" : "default";
              const pending = pendingPermissions.get(message.requestID);
              if (pending) {
                pendingPermissions.delete(message.requestID);
                pending.resolve(permission);
                if (typeof pending.callback === "function") pending.callback(permission);
              }
              return;
            }
            if (message.type !== "event") return;
            const notification = instances.get(message.identifier);
            if (!notification) return;
            if (message.event === "click") emit(notification, "click");
            if (message.event === "show") emit(notification, "show");
            if (message.event === "error") emit(notification, "error");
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

          add.call(document, READY_EVENT, onRelayReady, { capture: true });
          add.call(document, resEvent, (ev) => {
            stop.call(ev);
            try {
              const raw = detailOf ? detailOf.call(ev) : ev.detail;
              const message = typeof raw === "string" ? parse(raw) : raw;
              if (message && message.__ohmAck === true) {
                relayReady = true;
                remove.call(document, READY_EVENT, onRelayReady, true);
                flushToRelay();
                return;
              }
              receiveFromNative(message);
            } catch (_) {}
          }, { capture: true });

          sendHandshake();

          Object.defineProperty(globalThis, "Notification", {
            value: Notification,
            configurable: false,
            enumerable: false,
            writable: false
          });
          post({ action: "queryPermission", requestID: "initial" });
        })();
        """#
}
