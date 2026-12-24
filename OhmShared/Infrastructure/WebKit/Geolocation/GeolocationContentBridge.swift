import Foundation
import WebKit

/// Supplies Ohm's standards-shaped Geolocation API. WebKit's site decision
/// delegate does not establish the host app's Core Location authorization, so
/// Ohm owns both layers and never reports a site grant that macOS or iOS
/// cannot honor.
@MainActor
enum BrowserGeolocationContentBridge {
    static let messageHandlerName = "ohmGeolocation"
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
                forMainFrameOnly: false,
                in: contentWorld
            )
        )
        userContentController.addUserScript(
            WKUserScript(
                source: pageSource(handshakeNonce: handshakeNonce),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false,
                in: .page
            )
        )
        return proxy
    }

    static func relaySource(handshakeNonce: String) -> String {
        let handshakeEvent = jsonStringLiteral("ohm-geo-hs-\(handshakeNonce)")
        let readyEvent = jsonStringLiteral("ohm-geo-rdy-\(handshakeNonce)")
        return """
            (() => {
              "use strict";
              if (globalThis.__ohmGeolocationRelayInstalled) return;
              globalThis.__ohmGeolocationRelayInstalled = true;
              const HANDSHAKE_EVENT = \(handshakeEvent);
              const READY_EVENT = \(readyEvent);
              const handler = webkit.messageHandlers.ohmGeolocation;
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

              Object.defineProperty(globalThis, "__ohmGeolocationRelay", {
                value: Object.freeze({ receive: dispatchToPage }),
                configurable: false,
                enumerable: false,
                writable: false
              });
            })();
            """
    }

    static func pageSource(handshakeNonce: String) -> String {
        let handshakeEvent = jsonStringLiteral("ohm-geo-hs-\(handshakeNonce)")
        let readyEvent = jsonStringLiteral("ohm-geo-rdy-\(handshakeNonce)")
        return
            source
            .replacingOccurrences(of: "__OHM_GEO_HANDSHAKE_EVENT__", with: handshakeEvent)
            .replacingOccurrences(of: "__OHM_GEO_READY_EVENT__", with: readyEvent)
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
          const geoProto = globalThis.Geolocation?.prototype;
          if (!geoProto) return;
          const nativeGetCurrent = Object.getOwnPropertyDescriptor(geoProto, "getCurrentPosition");
          const nativeWatch = Object.getOwnPropertyDescriptor(geoProto, "watchPosition");
          const nativeClear = Object.getOwnPropertyDescriptor(geoProto, "clearWatch");
          if (typeof nativeGetCurrent?.value !== "function"
              || typeof nativeWatch?.value !== "function"
              || typeof nativeClear?.value !== "function") return;

          const HANDSHAKE_EVENT = __OHM_GEO_HANDSHAKE_EVENT__;
          const READY_EVENT = __OHM_GEO_READY_EVENT__;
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
          const pending = new Map();
          const watches = new Map();
          const onChangeHandlers = new WeakMap();
          let nextIdentifier = 1;
          let permissionState = "prompt";
          let permissionReady = null;
          let resolvePermissionReady = null;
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
            const payload = { version: 1, documentIdentifier, ...body };
            if (!relayReady) {
              if (pendingToRelay.length < 64) pendingToRelay.push(payload);
              return;
            }
            try {
              dispatch.call(document, new CE(reqEvent, {
                detail: stringify(payload)
              }));
            } catch (_) {}
          };

          const ensurePermissionQueried = () => {
            if (!permissionReady) {
              permissionReady = new Promise((resolve) => {
                const timer = setTimeout(() => resolvePermissionReady?.(), 2000);
                resolvePermissionReady = () => {
                  if (!resolvePermissionReady) return;
                  resolvePermissionReady = null;
                  clearTimeout(timer);
                  resolve(permissionStatus);
                };
              });
              post({ action: "queryPermission" });
            }
            return permissionReady;
          };

          const documentAllowsGeolocation = () => {
            const policy = document.permissionsPolicy || document.featurePolicy;
            return !policy || typeof policy.allowsFeature !== "function"
              || policy.allowsFeature("geolocation");
          };

          const normalizedOptions = (options = {}) => ({
            enableHighAccuracy: options?.enableHighAccuracy === true,
            maximumAge: Number.isFinite(Number(options?.maximumAge))
              ? Math.max(Number(options.maximumAge), 0) : 0,
            timeout: Number.isFinite(Number(options?.timeout))
              ? Math.max(Number(options.timeout), 0) : null
          });

          const positionError = (code, message) => Object.freeze({
            code,
            message,
            PERMISSION_DENIED: 1,
            POSITION_UNAVAILABLE: 2,
            TIMEOUT: 3
          });

          const scheduleTimeout = (registration) => {
            if (registration.options.timeout == null) return;
            registration.timer = setTimeout(() => {
              registration.timer = null;
              if (registration.kind === "current") {
                pending.delete(registration.identifier);
                post({ action: "cancel", identifier: registration.identifier });
              }
              registration.error?.(positionError(3, "The location request timed out."));
            }, registration.options.timeout);
          };

          const makeRegistration = (kind, identifier, success, error, options) => {
            const registration = {
              kind,
              identifier,
              success,
              error: typeof error === "function" ? error : null,
              options: normalizedOptions(options),
              timer: null
            };
            scheduleTimeout(registration);
            return registration;
          };

          const failForDocumentPolicy = (error) => {
            queueMicrotask(() => error?.(positionError(
              1,
              "Geolocation is disabled by this document's Permissions Policy."
            )));
          };

          const assertGeolocationReceiver = (receiver) => {
            if (!(receiver instanceof globalThis.Geolocation)) {
              throw new TypeError("Illegal invocation");
            }
          };

          const defineMethod = (target, name, descriptor, fn) => {
            Object.defineProperty(fn, "length", {
              value: descriptor.value.length,
              configurable: true,
              enumerable: false,
              writable: false
            });
            Object.defineProperty(target, name, {
              value: fn,
              configurable: descriptor.configurable,
              enumerable: descriptor.enumerable,
              writable: descriptor.writable
            });
          };

          try {
            defineMethod(geoProto, "getCurrentPosition", nativeGetCurrent, function getCurrentPosition(success, error, options) {
              assertGeolocationReceiver(this);
              if (typeof success !== "function") {
                throw new TypeError("The success callback must be a function.");
              }
              if (!documentAllowsGeolocation()) {
                failForDocumentPolicy(error);
                return;
              }
              const identifier = `current-${nextIdentifier++}`;
              const registration = makeRegistration(
                "current", identifier, success, error, options
              );
              pending.set(identifier, registration);
              ensurePermissionQueried();
              post({ action: "getCurrentPosition", identifier, options: registration.options });
            });
            defineMethod(geoProto, "watchPosition", nativeWatch, function watchPosition(success, error, options) {
              assertGeolocationReceiver(this);
              if (typeof success !== "function") {
                throw new TypeError("The success callback must be a function.");
              }
              const watchID = nextIdentifier++;
              const identifier = `watch-${watchID}`;
              if (!documentAllowsGeolocation()) {
                failForDocumentPolicy(error);
                return watchID;
              }
              const registration = makeRegistration(
                "watch", identifier, success, error, options
              );
              watches.set(watchID, registration);
              ensurePermissionQueried();
              post({ action: "watchPosition", identifier, options: registration.options });
              return watchID;
            });
            defineMethod(geoProto, "clearWatch", nativeClear, function clearWatch(watchID) {
              assertGeolocationReceiver(this);
              const registration = watches.get(Number(watchID));
              if (!registration) return;
              watches.delete(Number(watchID));
              if (registration.timer) clearTimeout(registration.timer);
              post({ action: "cancel", identifier: registration.identifier });
            });
          } catch (_) {
            return;
          }

          class PermissionStatus extends EventTarget {
            get state() { return permissionState; }
            get onchange() { return onChangeHandlers.get(this) || null; }
            set onchange(value) {
              const previous = onChangeHandlers.get(this);
              if (previous) {
                this.removeEventListener("change", previous);
              }
              const next = typeof value === "function" ? value : null;
              if (next) {
                onChangeHandlers.set(this, next);
                this.addEventListener("change", next);
              } else {
                onChangeHandlers.delete(this);
              }
            }
          }
          Object.defineProperty(PermissionStatus.prototype, Symbol.toStringTag, {
            value: "PermissionStatus",
            configurable: true
          });
          const permissionStatus = new PermissionStatus();

          const receiveFromNative = (message) => {
            if (!message || typeof message !== "object") return;
            if (message.documentIdentifier && message.documentIdentifier !== documentIdentifier) return;
            if (message.type === "permission") {
              const nextState = message.state === "granted"
                ? "granted" : message.state === "denied" ? "denied" : "prompt";
              if (permissionState !== nextState) {
                permissionState = nextState;
                permissionStatus.dispatchEvent(new Event("change"));
              }
              resolvePermissionReady?.();
              return;
            }
            const current = pending.get(message.identifier);
            const watch = Array.from(watches.values()).find(
              (registration) => registration.identifier === message.identifier
            );
            const registration = current || watch;
            if (!registration) return;
            if (registration.timer) {
              clearTimeout(registration.timer);
              registration.timer = null;
            }
            if (message.type === "position") {
              if (current) pending.delete(message.identifier);
              registration.success(Object.freeze({
                coords: Object.freeze(message.coords),
                timestamp: message.timestamp
              }));
              if (watch) scheduleTimeout(registration);
              return;
            }
            if (message.type === "error") {
              if (current) pending.delete(message.identifier);
              if (message.code === 1 && watch) {
                for (const [watchID, candidate] of watches) {
                  if (candidate === watch) watches.delete(watchID);
                }
              }
              registration.error?.(positionError(message.code, message.message));
              if (watch && message.code !== 1) scheduleTimeout(registration);
            }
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

          const permissionsProto = globalThis.Permissions?.prototype;
          const nativeQueryDescriptor = permissionsProto
            ? Object.getOwnPropertyDescriptor(permissionsProto, "query")
            : null;
          if (permissionsProto && typeof nativeQueryDescriptor?.value === "function") {
            const nativeQuery = nativeQueryDescriptor.value;
            try {
              defineMethod(permissionsProto, "query", nativeQueryDescriptor, function query(descriptor) {
                if (descriptor?.name === "geolocation") {
                  return ensurePermissionQueried();
                }
                return Reflect.apply(nativeQuery, this, arguments);
              });
            } catch (_) {}
          } else if (navigator.permissions && typeof navigator.permissions.query === "function") {
            const nativeQuery = navigator.permissions.query;
            const ownDescriptor = Object.getOwnPropertyDescriptor(navigator.permissions, "query")
              ?? { configurable: true, enumerable: true, writable: true, value: nativeQuery };
            try {
              defineMethod(navigator.permissions, "query", ownDescriptor, function query(descriptor) {
                if (descriptor?.name === "geolocation") {
                  return ensurePermissionQueried();
                }
                return Reflect.apply(nativeQuery, this, arguments);
              });
            } catch (_) {}
          }

          addEventListener("pagehide", () => {
            if (pending.size || watches.size) post({ action: "cancelAll" });
          }, {
            once: true,
            passive: true
          });
        })();
        """#
}
