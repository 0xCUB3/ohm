import WebKit

extension BrowserPlatformPage {
    // MARK: - Actions - Content blocking

    /// Gives a main-frame navigation to `url` what blocks on its site, and
    /// takes out what must not where the site is paused, before the page
    /// loads it. `reuseIfSameOrigin` keeps the scriptlets of the page's frames
    /// when the site and its filter stay the same.
    func prepareContentBlocking(for url: URL, reuseIfSameOrigin: Bool = false) {
        guard let webKitView else { return }
        contentRules?.navigating(to: url, in: webKitView)
        scriptlets.navigating(
            to: url, in: webKitView.configuration.userContentController, reuseIfSameOrigin: reuseIfSameOrigin)
    }

    /// Reloads the page once the person used `blockingSwitch` at `url` and
    /// what blocks was prepared, unless it moved elsewhere or its site was
    /// switched back meanwhile.
    func reload(after blockingSwitch: SiteContentBlockingSwitch, at url: URL, in core: OhmKernel) {
        guard live.documentURL == url, follows(blockingSwitch, at: url, in: core) else { return }
        // Until the site's document commits, a reload would give up its
        // navigation and load the document before it again.
        guard navigationReporter?.pendingURL == nil else {
            webKitEngine?.reloadOnCommit { [weak self] in
                guard let self else { return false }
                return follows(blockingSwitch, at: webKitView?.url, in: core)
            }
            return
        }
        // Not the reload button's, which stops a page that is still loading.
        reload()
    }

    /// Whether the page's Space blocks at `url` as `blockingSwitch` left the
    /// site it was used on, which `url` must still be of.
    private func follows(_ blockingSwitch: SiteContentBlockingSwitch, at url: URL?, in core: OhmKernel) -> Bool {
        guard let current = SiteContentBlockingSwitch(core: core, spaceID: spaceID, url: url) else { return false }
        return current.spaceID == blockingSwitch.spaceID && current.origin == blockingSwitch.origin
            && current.blocks != blockingSwitch.blocks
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
