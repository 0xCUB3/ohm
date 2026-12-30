import WebKit

/// A popup WebKit makes for a page's document: the configuration WebKit
/// derived from its opener's, which the popup's page must use exactly as
/// given, since it carries the opener's website data store and shares its
/// user content controller, and the window features the page requested.
struct WebKitPopup {
    // MARK: - Variables

    let configuration: WKWebViewConfiguration
    /// Nil unless the page requested a window, even one with no explicit dimensions.
    let geometry: BrowserQuickWindowGeometry?

    // MARK: - Initializers

    init(configuration: WKWebViewConfiguration, geometry: BrowserQuickWindowGeometry? = nil) {
        self.configuration = configuration
        self.geometry = geometry
    }
}
