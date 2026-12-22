import OhmPageProbe
import WebKit

/// Runs Ohm's page scripts in a page on iPhone and iPad, in a world the page's own scripts can't reach.
@MainActor
struct OhmMobilePageScripts: OhmPageScriptRunning {
    // MARK: - Static Variables

    private static let world = WKContentWorld.world(name: "Ohm.Agent")

    // MARK: - Variables

    let page: MobileBrowserPage

    // MARK: - Actions

    func runProbe(_ body: String) async throws -> Any? {
        try await page.webView.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: Self.world)
    }
}
