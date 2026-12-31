import Foundation

extension ProbeScript {
    // MARK: - Actions - Compatibility Signals

    /// Corrects missing window dimensions and automation signals in WebKit's page world.
    public static func compatibilityMainWorldScript() -> String {
        """
        (() => {
          "use strict";
          // A windowed WKWebView can report zero even after layout. Read the viewport
          // on demand so the fallback tracks resizes and works before the first layout.
          for (const [name, inner] of [["outerWidth", "innerWidth"], ["outerHeight", "innerHeight"]]) {
            const descriptor = Object.getOwnPropertyDescriptor(window, name);
            if (!descriptor?.configurable || !descriptor.get || window[name] !== 0) continue;
            const fallback = {
              get [name]() {
                const nativeValue = descriptor.get.call(this);
                let viewport;
                try { viewport = window.top[inner]; } catch (_) {}
                return Math.max(nativeValue, viewport || window[inner]);
              }
            };
            Object.defineProperty(window, name, {
              ...descriptor,
              get: Object.getOwnPropertyDescriptor(fallback, name).get
            });
          }
          try {
            if (navigator.webdriver !== false) {
              const descriptor = Object.getOwnPropertyDescriptor(Navigator.prototype, "webdriver");
              Object.defineProperty(Navigator.prototype, "webdriver", {
                get: Object.getOwnPropertyDescriptor({ get webdriver() { return false; } }, "webdriver").get,
                configurable: descriptor ? descriptor.configurable : true,
                enumerable: descriptor ? descriptor.enumerable : true
              });
            }
          } catch (_) {}
          try {
            if (/HeadlessChrome/.test(navigator.userAgent)) {
              const descriptor = Object.getOwnPropertyDescriptor(Navigator.prototype, "userAgent");
              const value = navigator.userAgent.replace(/HeadlessChrome/g, "Chrome");
              Object.defineProperty(Navigator.prototype, "userAgent", {
                get: Object.getOwnPropertyDescriptor({ get userAgent() { return value; } }, "userAgent").get,
                configurable: descriptor ? descriptor.configurable : true,
                enumerable: descriptor ? descriptor.enumerable : true
              });
            }
          } catch (_) {}
        })();
        """
    }
}
