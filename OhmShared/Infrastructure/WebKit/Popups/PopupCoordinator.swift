import Foundation
import WebKit

@MainActor
final class BrowserPopupCoordinator {
    // MARK: - Types

    /// Routes a popup destination another application owns into the
    /// external-scheme consent path.
    typealias ExternalSchemeHandOff =
        @MainActor (
            URL,
            BrowserPopupTrigger,
            SiteOrigin?
        ) -> Void

    // MARK: - Variables

    private let handOffExternalScheme: ExternalSchemeHandOff

    // MARK: - Initializers

    init(handOffExternalScheme: @escaping ExternalSchemeHandOff = { _, _, _ in }) {
        self.handOffExternalScheme = handOffExternalScheme
    }

    // MARK: - Actions - Popups

    /// WebKit waits for the core to adopt a popup on its opener's engine.
    /// A destination can be nil for `window.open()`. A refusal returns no view.
    func resolveOpen(
        for navigationAction: WKNavigationAction,
        currentURL: URL?,
        offer: (URL?) -> WKWebView?
    ) -> WKWebView? {
        guard navigationAction.targetFrame == nil else { return nil }
        // A popup is never app-initiated. Settle the scheme before creating a page
        // so an external hand-off leaves no empty tab behind.
        let url = navigationAction.request.url
        switch SchemeHandling.disposition(for: url).kind {
        case .engine:
            // WebKit keeps the opener only if it gets the adopted view synchronously.
            return offer(url)
        case .blocked:
            return nil
        case .handOff:
            guard let url else { return nil }
            handOffExternalScheme(
                url,
                BrowserPopupTrigger.classify(navigationAction.navigationType),
                navigationAction.requestingOrigin(fallingBackTo: currentURL)
            )
            return nil
        }
    }
}
