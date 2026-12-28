import Foundation

extension ProbeScript {
    // MARK: - Actions - Compatibility Signals

    /// A small main-world guard for WebKit pages. Real WebKit already reports
    /// `navigator.webdriver` false, so this only corrects an automation or
    /// headless environment and leaves the standard APIs untouched otherwise.
    public static func compatibilityMainWorldScript() -> String {
        """
        (() => {
          "use strict";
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
