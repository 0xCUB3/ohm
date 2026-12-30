import WebKit

extension BrowserPlatformPage {
    // MARK: - Variables

    /// The scriptlets of the page's content controller, or nil when WebKit
    /// does not host the page.
    var scriptlets: BrowserPageScriptletSession? {
        webKitEnginePage?.controllerUse.scriptlets(core: downloadCenter.core, spaceID: spaceID)
    }

    // MARK: - Actions - Content blocking

    /// Gives a main-frame navigation to `url` what blocks on its site, and
    /// takes out what must not where the site is paused, before the page
    /// loads it. `reuseIfSameOrigin` keeps the scriptlets of the page's frames
    /// when the site and its filter stay the same.
    func prepareContentBlocking(for url: URL, reuseIfSameOrigin: Bool = false) {
        guard let webKitView, let webKitEnginePage else { return }
        contentRules?.navigating(to: url, in: webKitView)
        let controller = webKitView.configuration.userContentController
        if webKitEnginePage.ownsUserContentController {
            scriptlets?.navigating(to: url, in: controller, reuseIfSameOrigin: reuseIfSameOrigin)
        } else {
            scriptlets?.popupNavigating(to: url, in: controller)
        }
    }

    /// Has the page's scriptlets follow whether its site blocks now.
    func refreshScriptlets() {
        guard let webKitView, webKitEnginePage?.ownsUserContentController == true else { return }
        scriptlets?.blockingMayHaveChanged(in: webKitView.configuration.userContentController)
    }

    func applyContentBlocking(
        policy: ContentBlockingPolicy,
        balancedRuleList: WKContentRuleList?,
        activation: BrowserContentRuleListActivation = .onNextNavigation
    ) {
        applyContentBlocking(
            policy: policy,
            balancedRuleLists: balancedRuleList.map { [$0] } ?? [],
            activation: activation
        )
    }
}
