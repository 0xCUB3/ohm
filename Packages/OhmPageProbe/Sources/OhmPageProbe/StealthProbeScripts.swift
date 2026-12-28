import Foundation

extension ProbeScript {
    // MARK: - Actions - Bot-Detection Evasion

    /// The main-world script that runs at document start in every page Ohm opens.
    ///
    /// Ohm renders in real WebKit and Chromium, so its TLS, HTTP and rendering
    /// identity already match those engines. This script only removes the
    /// automation signals those engines can carry when hosted: a true
    /// `navigator.webdriver`, a headless user-agent token, and the lack of a
    /// native-looking `Function.prototype.toString` for the few page-world
    /// wrappers Ohm installs (such as passkeys). It records the wrapped
    /// functions in a per-document WeakMap and exposes `markNative` under a
    /// random non-enumerable key so later Ohm scripts can register wrappers
    /// without exposing an Ohm-branded global.
    public static func stealthMainWorldScript(channelNonce: String) -> String {
        let key = ProbeScript.encodeJSONString(channelNonce)
        return """
            (() => {
              "use strict";
              const key = \(key);
              if (typeof globalThis[key] === "function") return;
              const registry = new WeakMap();
              const nativeToString = Function.prototype.toString;
              const patchedToString = function toString() {
                const fake = registry.get(this);
                return fake === undefined ? nativeToString.call(this) : fake;
              };
              registry.set(patchedToString, "function toString() { [native code] }");
              try {
                Object.defineProperty(Function.prototype, "toString", {
                  value: patchedToString,
                  writable: true,
                  enumerable: false,
                  configurable: true
                });
              } catch (_) {}
              const markNative = (fn, name) => {
                if (typeof fn !== "function") return fn;
                const label = typeof name === "string" && name ? name : (fn.name || "");
                try {
                  if (label && fn.name !== label) {
                    Object.defineProperty(fn, "name", { value: label, configurable: true });
                  }
                  registry.set(fn, "function " + label + "() { [native code] }");
                } catch (_) {}
                return fn;
              };
              try {
                Object.defineProperty(globalThis, key, {
                  value: markNative,
                  configurable: true,
                  enumerable: false,
                  writable: false
                });
              } catch (_) {}
              // A person's browser never says it is driven by WebDriver.
              try {
                if (navigator.webdriver !== false) {
                  const descriptor = Object.getOwnPropertyDescriptor(Navigator.prototype, "webdriver");
                  const getter = function webdriver() { return false; };
                  markNative(getter, "get webdriver");
                  Object.defineProperty(Navigator.prototype, "webdriver", {
                    get: getter,
                    configurable: descriptor ? descriptor.configurable : true,
                    enumerable: descriptor ? descriptor.enumerable : true
                  });
                }
              } catch (_) {}
              // A headed browser does not carry the headless token.
              try {
                if (/HeadlessChrome/.test(navigator.userAgent)) {
                  const value = navigator.userAgent.replace(/HeadlessChrome/g, "Chrome");
                  const descriptor = Object.getOwnPropertyDescriptor(Navigator.prototype, "userAgent");
                  const getter = function userAgent() { return value; };
                  markNative(getter, "get userAgent");
                  Object.defineProperty(Navigator.prototype, "userAgent", {
                    get: getter,
                    configurable: descriptor ? descriptor.configurable : true,
                    enumerable: descriptor ? descriptor.enumerable : true
                  });
                }
              } catch (_) {}
            })();
            """
    }
}
