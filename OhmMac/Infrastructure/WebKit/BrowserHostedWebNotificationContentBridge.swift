import Foundation
import WebKit

/// Supplies the foreground Notifications API that public embedded WebKit does
/// not host itself. The bridge runs only in the main frame and native code
/// validates the frame, origin, Space decision, and system authorization again
/// before acting on any message.
@MainActor
enum BrowserHostedWebNotificationContentBridge {
    // MARK: - Static Variables

    static let messageHandlerName = "ohmHostedNotifications"
    static let contentWorld = WKContentWorld.ohm

    private static let relay = WebKitScriptMessageRelay(
        messageHandlerName: messageHandlerName,
        eventPrefix: "ohm-notif",
        installedFlag: "__ohmHostedNotificationRelayInstalled",
        relayGlobal: "__ohmHostedNotificationRelay",
        relayQueueLimit: 32,
        pageQueueLimit: 32,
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

    static let source = #"""
        (() => {
          "use strict";
          __OHM_RELAY_PAGE_HANDSHAKE__
          if (!globalThis.isSecureContext) return;

          const instances = new Map();
          const identifiers = new WeakMap();
          const eventHandlers = new WeakMap();
          const pendingPermissions = new Map();
          let nextIdentifier = 1;
          let permission = "default";

          const post = (body) => sendToRelay({ version: 1, ...body });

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

          startRelay(receiveFromNative);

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
