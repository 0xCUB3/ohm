import Foundation
import WebKit

/// Supplies Ohm's standards-shaped Geolocation API. WebKit's site decision
/// delegate does not establish the host app's Core Location authorization, so
/// Ohm owns both layers and never reports a site grant that macOS or iOS
/// cannot honor.
@MainActor
enum BrowserGeolocationContentBridge {
    // MARK: - Static Variables

    static let messageHandlerName = "ohmGeolocation"
    static let contentWorld = WKContentWorld.ohm

    private static let relay = WebKitScriptMessageRelay(
        messageHandlerName: messageHandlerName,
        eventPrefix: "ohm-geo",
        installedFlag: "__ohmGeolocationRelayInstalled",
        forMainFrameOnly: false,
        relayGlobal: "__ohmGeolocationRelay",
        relayQueueLimit: 32,
        pageQueueLimit: 64,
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
          const geoProto = globalThis.Geolocation?.prototype;
          if (!geoProto) return;
          const nativeGetCurrent = Object.getOwnPropertyDescriptor(geoProto, "getCurrentPosition");
          const nativeWatch = Object.getOwnPropertyDescriptor(geoProto, "watchPosition");
          const nativeClear = Object.getOwnPropertyDescriptor(geoProto, "clearWatch");
          if (typeof nativeGetCurrent?.value !== "function"
              || typeof nativeWatch?.value !== "function"
              || typeof nativeClear?.value !== "function") return;

          let runtime = null;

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

          const ensureRuntime = () => {
            if (runtime) return runtime;
            const documentIdentifier = randomName();
            const pending = new Map();
            const watches = new Map();
            const onChangeHandlers = new WeakMap();
            let nextIdentifier = 1;
            let permissionState = "prompt";
            let permissionReady = null;
            let resolvePermissionReady = null;

            const post = (body) => sendToRelay({ version: 1, documentIdentifier, ...body });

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

            startRelay(receiveFromNative);

            addEventListener("pagehide", () => {
              if (pending.size || watches.size) post({ action: "cancelAll" });
            }, {
              once: true,
              passive: true
            });

            runtime = {
              getCurrentPosition(success, error, options) {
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
              },
              watchPosition(success, error, options) {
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
              },
              clearWatch(watchID) {
                const registration = watches.get(Number(watchID));
                if (!registration) return;
                watches.delete(Number(watchID));
                if (registration.timer) clearTimeout(registration.timer);
                post({ action: "cancel", identifier: registration.identifier });
              },
              queryPermission: ensurePermissionQueried
            };
            return runtime;
          };

          try {
            defineMethod(geoProto, "getCurrentPosition", nativeGetCurrent, function getCurrentPosition(success, error, options) {
              assertGeolocationReceiver(this);
              ensureRuntime().getCurrentPosition(success, error, options);
            });
            defineMethod(geoProto, "watchPosition", nativeWatch, function watchPosition(success, error, options) {
              assertGeolocationReceiver(this);
              return ensureRuntime().watchPosition(success, error, options);
            });
            defineMethod(geoProto, "clearWatch", nativeClear, function clearWatch(watchID) {
              assertGeolocationReceiver(this);
              if (!runtime) return;
              runtime.clearWatch(watchID);
            });
          } catch (_) {
            return;
          }

          const permissionsProto = globalThis.Permissions?.prototype;
          const nativeQueryDescriptor = permissionsProto
            ? Object.getOwnPropertyDescriptor(permissionsProto, "query")
            : null;
          if (permissionsProto && typeof nativeQueryDescriptor?.value === "function") {
            const nativeQuery = nativeQueryDescriptor.value;
            try {
              defineMethod(permissionsProto, "query", nativeQueryDescriptor, function query(descriptor) {
                if (descriptor?.name === "geolocation") {
                  return ensureRuntime().queryPermission();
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
                  return ensureRuntime().queryPermission();
                }
                return Reflect.apply(nativeQuery, this, arguments);
              });
            } catch (_) {}
          }
        })();
        """#
}
