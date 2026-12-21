import WebKit

/// A popup WebKit makes for a page's document: the configuration WebKit
/// derived from its opener's, which the popup's page must use exactly as
/// given, since it carries the opener's website data store and shares its
/// user content controller, and the window features the page requested.
struct WebKitPopup {
    // MARK: - Types

    /// Pure-value snapshot of the window features WebKit reported for a popup
    /// request, keeping `WebKitEnginePage` independent of `WKWindowFeatures`.
    struct WindowFeatures: Equatable, Sendable {
        let requestsPopup: Bool
        let width: Double?
        let height: Double?
        let x: Double?
        let y: Double?
        let allowsResizing: Bool

        init(
            requestsPopup: Bool = false,
            width: Double? = nil,
            height: Double? = nil,
            x: Double? = nil,
            y: Double? = nil,
            allowsResizing: Bool = true
        ) {
            self.requestsPopup = requestsPopup
            self.width = width
            self.height = height
            self.x = x
            self.y = y
            self.allowsResizing = allowsResizing
        }

        var geometry: BrowserQuickWindowGeometry {
            BrowserQuickWindowGeometry(
                width: width,
                height: height,
                x: x,
                y: y,
                allowsResizing: allowsResizing
            )
        }
    }

    // MARK: - Variables

    let configuration: WKWebViewConfiguration
    let features: WindowFeatures
    /// Whether the page asked for a popup window, with window features, as a
    /// sign-in window does, rather than a new tab.
    var wantsWindow: Bool { features.requestsPopup }

    // MARK: - Initializers

    init(configuration: WKWebViewConfiguration, wantsWindow: Bool = false) {
        self.configuration = configuration
        features = WindowFeatures(requestsPopup: wantsWindow)
    }

    init(configuration: WKWebViewConfiguration, features: WindowFeatures) {
        self.configuration = configuration
        self.features = features
    }
}
