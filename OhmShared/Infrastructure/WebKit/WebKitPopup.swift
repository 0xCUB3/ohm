import WebKit

/// A popup WebKit makes for a page's document: the configuration WebKit
/// derived from its opener's, which carries the opener's website data store and
/// ties the popup to it as `window.opener`, and the window features the page
/// requested. The binding replaces only its user content controller, which
/// WebKit shares with the opener's, so each page blocks for its own site.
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
