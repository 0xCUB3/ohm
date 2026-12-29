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

extension MobileBrowserPage {
    var handoffProbe: OhmPageProbeExecutor {
        OhmPageProbeExecutor(page: OhmMobilePageScripts(page: self))
    }

    func observeHandoffMovement(_ moved: @escaping @MainActor () -> Void) -> () -> Void {
        let scrollView = webView.scrollView
        var lastOffset = scrollView.contentOffset.y
        let observation = scrollView.observe(\.contentOffset) { scrollView, _ in
            MainActor.assumeIsolated {
                let offset = scrollView.contentOffset.y
                guard abs(offset - lastOffset) >= 24 else { return }
                lastOffset = offset
                moved()
            }
        }
        return { observation.invalidate() }
    }
}
