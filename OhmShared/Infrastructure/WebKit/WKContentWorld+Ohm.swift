import WebKit

extension WKContentWorld {
    /// Where Ohm's own page scripts run, out of the page's reach. They share it
    /// because each world costs every document, in every frame, megabytes and
    /// milliseconds. Code from elsewhere, such as an agent's, an extension's or
    /// a filter list's, never runs here.
    static let ohm = WKContentWorld.world(name: "app.ohm.browser")
}
