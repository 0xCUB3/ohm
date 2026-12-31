import Foundation
import WebKit

/// The page's navigation gates that read WebKit's own navigation objects.
extension BrowserPlatformPage {
    // MARK: - Static Variables

    private static let blockedLoadSelector = NSSelectorFromString("blockedLoad")

    // MARK: - Variables

    /// The WebKit port behind this page, or nil when another engine hosts it.
    var webKitEngine: BrowserWebKitPageEngine? { (pageEngine as any BrowserPageEngine) as? BrowserWebKitPageEngine }

    // MARK: - Actions - Navigation

    /// Tells the core WebKit ended the page's web content process. The core
    /// decides whether WebKit reloads it now, once a window shows it, or
    /// whether the page shows the failure.
    func reportWebContentProcessStopped() {
        noteProcessStopped()
        corePage.report(
            PageCrashed(
                pageID: corePage.id, domain: WKError.errorDomain,
                code: Int64(WKError.Code.webContentProcessTerminated.rawValue)))
    }

    /// True when Ohm, not web content, asked for this navigation. Two signals
    /// answer that: the exact URL Ohm last passed to `load(_:)`, which web
    /// content never reaches, and a source frame that is not a web document —
    /// WebKit reports an empty origin for a load the app started against a web
    /// view with no page yet, and a `file:` origin for a local document's own
    /// links. Only such a navigation may reach a `file:` URL.
    func isAppInitiated(_ navigationAction: WKNavigationAction, in webView: WKWebView? = nil) -> Bool {
        if let appInitiatedURL, navigationAction.request.url == appInitiatedURL {
            return true
        }
        // Returning through history to a local file Ohm already opened (for example, clicking Back after following a
        // link inside a local PDF) comes from a web security origin, so honor the existing back/forward list entry.
        if navigationAction.navigationType == .backForward,
            navigationAction.targetFrame?.isMainFrame == true,
            let url = navigationAction.request.url, url.isFileURL,
            let list = webView?.backForwardList
        {
            let target = url.standardizedFileURL
            let items = list.backList + list.forwardList + [list.currentItem].compactMap(\.self)
            if items.contains(where: { $0.url.isFileURL && $0.url.standardizedFileURL == target }) {
                return true
            }
        }
        if let sourceOriginProvider = navigationAction as? any BrowserNavigationActionSourceOriginProviding {
            guard let origin = sourceOriginProvider.browserSourceOrigin else {
                return false
            }
            if origin.scheme.isEmpty, origin.host.isEmpty {
                return true
            }
            return UrlScheme.named(origin.scheme) == .file
        }
        let origin = navigationAction.sourceFrame.securityOrigin
        let scheme = origin.protocol.lowercased()
        if scheme.isEmpty, origin.host.isEmpty {
            return true
        }
        return UrlScheme.named(scheme) == .file
    }

    /// Attaches the Chrome Web Store bridge before a matching main-frame
    /// navigation loads, redirects, or commits.
    func prepareStorefront(for url: URL?) {
        if #available(macOS 15.4, *), let webKitPage = webKitEnginePage {
            webKitPage.binding?.extensions?.prepareStorefront(for: url, on: webKitPage)
        }
    }

    /// Lets the core judge the link `navigationAction` follows, once WebKit may
    /// load it, and answers WebKit. Each platform says where the person
    /// activated the link and opens a modified click's tab.
    func decideLinkPolicy(
        for navigationAction: WKNavigationAction,
        in webView: WKWebView,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        let sourcePresentation = linkSourcePresentation(for: navigationAction, in: webView)
        // The core decides what the link does, as it does for Chromium's.
        // Non-user-activated navigations always load in place, so skip the
        // core question for redirects, reloads, and app-initiated loads.
        let webKitPage = webKitEnginePage
        let gesture = navigationAction.linkGesture
        let decision =
            gesture.userActivated
            ? (webKitPage?.linkActivation(to: navigationAction.request.url, gesture: gesture) ?? .navigate)
            : .navigate
        // A Peek keeps its link's referrer through a staged request, as it
        // does on Chromium.
        let engineNavigation = decision.stagesLink ? webKitPage?.stageLink(navigationAction.request) : nil
        if let request = decision.peekRequest(
            destinationURL: navigationAction.request.url,
            context: linkNavigationContext, sourcePresentation: sourcePresentation,
            engineNavigation: engineNavigation)
        {
            openPeek(request)
            decisionHandler(.cancel)
            return
        }
        if let engineNavigation { corePage.discardStagedLink(engineNavigation) }
        if decision.opensTab {
            openLinkInNewTab(navigationAction.request, selecting: decision.selectsTab)
            decisionHandler(.cancel)
            return
        }
        if navigationAction.targetFrame?.isMainFrame == true {
            if navigationAction.navigationType == .linkActivated {
                navigationHistory.recordLink(to: navigationAction.request.url, in: webView.backForwardList)
            }
            if let url = addressToReopen(for: navigationAction) {
                decisionHandler(.cancel)
                // The network's answer replaces the redirect WebKit kept. The
                // cancelled navigation fails late, and must not end this one.
                activeNavigation = webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
                return
            }
            let url = navigationAction.request.url
            prepareStorefront(for: url)
            let isBackForward = navigationAction.navigationType == .backForward
            // `prepareToLoad` already prepared this exact app-initiated URL
            // right before calling `webView.load`, so only what blocks is asked
            // about again: the site may have been paused since.
            let alreadyPrepared = url != nil && url == appInitiatedURL
            let load: @MainActor () -> Void = { [self] in
                // Same-origin history traversals skip redundant scriptlet FFI.
                if let url,
                    alreadyPrepared || isBackForward && scriptlets.reuseIfSameOrigin(for: url)
                {
                    prepareContentBlocking(for: url, reuseIfSameOrigin: true)
                } else {
                    prepareForNavigation(to: url)
                }
                decisionHandler(.allow)
            }
            guard let webKitPage, let contentRules else { return load() }
            webKitPage.whenProtected(for: url, in: contentRules, proceed: load)
            return
        } else if navigationAction.targetFrame != nil, let url = navigationAction.request.url {
            scriptlets.navigatingFrame(to: url, in: webView.configuration.userContentController)
        }
        decisionHandler(.allow)
    }

    /// The address to open again when `navigationAction` follows a redirect
    /// without cookies, or nil to let it go on. WebKit keeps a permanent
    /// redirect together with the request that met it, so one a script fetched
    /// without cookies, as YouTube's does youtube.com, later sends a visit on
    /// without them too, and the site opens signed out. WebKit fixed this in
    /// 326614@main, so this can go once every system Ohm runs on has that.
    ///
    /// Only an address Ohm opened starts again, and only once. One a page
    /// chose goes on as it is: opened as Ohm's own, it would get cookies its
    /// site withholds from other sites' links.
    private func addressToReopen(for navigationAction: WKNavigationAction) -> URL? {
        let request = navigationAction.request
        if !request.httpShouldHandleCookies, navigationAction.navigationType == .other {
            return navigationHistory.takeOpening()
        }
        let isOpening = request.httpMethod == "GET" && request.url == appInitiatedURL
        navigationHistory.recordOpening(of: isOpening ? request.url : nil)
        return nil
    }

    /// Opens a link's request in a new tab of the Space the page belongs to.
    func openLinkInNewTab(_ request: URLRequest, selecting: Bool) {
        let opener = linkNavigationContext
        BrowserStore.$modifiedLinkOpenerID.withValue(opener?.tabID) {
            routeModifiedLink(request, in: opener?.spaceID ?? spaceID, selecting: selecting)
        }
    }

    /// Answers WebKit for a navigation's response: a media file the page opened
    /// directly plays in a document of its own, and anything else loads when
    /// WebKit can show it.
    func decideResponsePolicy(
        for navigationResponse: WKNavigationResponse,
        in webView: WKWebView,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
    ) {
        if let mediaNavigation = BrowserDirectMediaNavigation.classify(
            canShowMIMEType: navigationResponse.canShowMIMEType,
            isForMainFrame: navigationResponse.isForMainFrame,
            response: navigationResponse.response
        ) {
            decisionHandler(.cancel)
            Task { @MainActor [weak webView] in
                webView?.loadSimulatedRequest(
                    mediaNavigation.request,
                    responseHTML: mediaNavigation.responseHTML
                )
            }
            return
        }
        decisionHandler(
            BrowserNavigationResponseIntent.classify(
                canShowMIMEType: navigationResponse.canShowMIMEType,
                response: navigationResponse.response,
                isForMainFrame: navigationResponse.isForMainFrame
            ).policy
        )
    }

    /// Lets the page's host retire the page when its first navigation became
    /// a download or went to another app, leaving it with nothing to show.
    func discardEmptySurfaceIfNeeded() {
        guard committedNavigationCount == 0 else { return }
        Task { @MainActor [weak self] in
            guard let self, committedNavigationCount == 0 else { return }
            host?.discardEmptyPage(self)
        }
    }

    func isCurrentNavigation(_ navigation: WKNavigation?) -> Bool {
        // WebKit can deliver a callback late, after its navigation finished or
        // was replaced. An identified navigation is only current while it is
        // still the active one, so a stale failure cannot paint an error over a
        // page that already loaded. Callbacks that identify no navigation stay
        // accepted because WebKit reports unattributed loads that way.
        guard let navigation else { return true }
        return activeNavigation === navigation
    }

    // MARK: - Actions - Navigation Delegate

    /// WebKit names this only privately. A system without it reports nothing, and the page shows no count.
    @objc(_webView:contentRuleListWithIdentifier:performedAction:forURL:)
    func webView(
        _ webView: WKWebView, contentRuleListWithIdentifier identifier: String, performedAction action: NSObject,
        forURL url: URL
    ) {
        typealias BooleanGetter = @convention(c) (AnyObject, Selector) -> Bool
        guard action.responds(to: Self.blockedLoadSelector),
            unsafeBitCast(action.method(for: Self.blockedLoadSelector), to: BooleanGetter.self)(
                action, Self.blockedLoadSelector),
            let host = url.host()
        else { return }
        blockedRequests.record(host)
    }

    @objc(webView:didReceiveServerRedirectForProvisionalNavigation:)
    func webView(
        _ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation?
    ) {
        guard webView === webKitView, isCurrentNavigation(navigation), let redirectedURL = webView.url else { return }
        prepareStorefront(for: redirectedURL)
        navigationHistory.redirectLink(to: redirectedURL)
        navigationReporter?.redirected(to: redirectedURL)
    }

    @objc(webView:didFailNavigation:withError:)
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: any Error) {
        recordWebKitNavigationFailure(error, in: webView, replacedDocument: true, navigation: navigation)
    }

    @objc(webView:didFailProvisionalNavigation:withError:)
    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation?, withError error: any Error
    ) {
        recordWebKitNavigationFailure(error, in: webView, replacedDocument: false, navigation: navigation)
    }

    /// Resets per-document state shared by macOS and iOS when a provisional navigation begins.
    func beginProvisionalNavigation(_ navigation: WKNavigation?) {
        translation.reset()
        sitePermissionSession.resetMediaGrants()
        sitePermissionRequests.cancelAll()
        activeNavigation = navigation
        // Reloads and history traversal do not necessarily pass through the
        // app-level load path. Retire the old document's session as soon as
        // WebKit starts any replacement navigation.
        mediaSessionCoordinator?.prepareForNavigation()
        elementPicker.finish()
        isAwaitingPopupNavigation = false
        beginBlockedPopupNavigation()
        beginGeolocationNavigation()
        // WebKit accepted the navigation Ohm asked for, so the authorization
        // that came with it is spent.
        consumeAppInitiatedURL()
        pendingServerTrustIdentity = nil
        credentialState.didStartNavigation()
    }

    /// Applies shared commit bookkeeping and returns `false` if a reload replaced this commit.
    func commitWebKitNavigation(
        _ navigation: WKNavigation?, in webView: WKWebView, reporter: EnginePageReporter?,
        beforeHistoryCommit: () -> Void = {}
    ) -> Bool {
        guard isCurrentNavigation(navigation) else { return false }
        if let reload = webKitEngine?.reloadOnCommitIfNeeded() {
            activeNavigation = reload
            return false
        }
        blockedRequests.send()
        if let url = webView.url { reporter?.committed(url) }
        prepareStorefront(for: webView.url)
        blockedRequests.startDocument()
        zoomSession.committed(webView.url)
        mediaSessionCoordinator?.didCommitNavigation()
        beforeHistoryCommit()
        committedNavigationCount &+= 1
        // A new document drops the supplements that described the old one; a
        // return to history keeps the entries the person may go forward to.
        webKitEngine?.documentDidCommit()
        navigationHistory.documentDidCommit(in: webView.backForwardList)
        return true
    }

    /// Resolves a finished navigation's title (falling back to `document.title`) while guarding against stale loads.
    func finishWebKitNavigation(
        in webView: WKWebView, onFinish: @escaping @MainActor (String?, URL) -> Void
    ) {
        let committedNavigation = committedNavigationCount
        let finish: @MainActor (String?) -> Void = { [weak self, weak webView] title in
            guard let self, let webView,
                self.activeNavigation == nil,
                self.committedNavigationCount == committedNavigation,
                let finishedURL = webView.url
            else { return }
            self.completedNavigationCount &+= 1
            onFinish(title, finishedURL)
        }
        if let cachedTitle = webView.title, !cachedTitle.isEmpty {
            finish(cachedTitle)
            return
        }
        Task { @MainActor [weak self, weak webView] in
            guard let self, let webView else { return }
            let documentTitle = try? await webView.evaluateJavaScript("document.title") as? String
            // A move within the document while its title was read, such as a
            // script router's first `replaceState`, belongs to this load,
            // which finishes where the document is now.
            guard self.activeNavigation == nil, self.committedNavigationCount == committedNavigation else { return }
            finish(documentTitle?.isEmpty == false ? documentTitle : webView.title)
        }
    }

    /// Keeps the under-page background clear until the first navigation finishes.
    func updateUnderPageBackground() {
        webKitView?.underPageBackgroundColor = completedNavigationCount == 0 ? .clear : nil
    }

    /// Resets per-document state shared by macOS and iOS after the web content process terminates.
    func resetForWebContentProcessTermination() {
        webKitEngine?.cancelReloadOnCommit()
        sitePermissionSession.resetMediaGrants()
        sitePermissionRequests.cancelAll()
        translation.reset()
        mediaSessionCoordinator?.webContentProcessDidTerminate()
        credentialState.webContentProcessDidTerminate()
        httpAuthenticationSession.authenticationFailed()
    }

    /// Tells the core the page's current navigation failed with `error`,
    /// which `replacedDocument` when it came after the new document took the
    /// page's place. A navigation that became a download or was cancelled is
    /// no failure, and only ends.
    private func recordWebKitNavigationFailure(
        _ error: any Error, in webView: WKWebView, replacedDocument: Bool, navigation: WKNavigation?
    ) {
        // A late WebKit callback must not reach the reporter of a replacement engine.
        guard webView === webKitView else { return }
        webKitEngine?.cancelReloadOnCommit()
        if isCurrentNavigation(navigation) {
            navigationHistory.clearPendingLink()
            #if os(macOS)
                invalidateDesktopNavigation()
            #endif
        }
        httpAuthenticationSession.authenticationFailed()
        guard isCurrentNavigation(navigation), let reporter = navigationReporter else { return }
        activeNavigation = nil
        // A load that ends here commits no entry to take the core's identity.
        navigationHistory.expectEntry(nil)
        if let failure = PageFailure(
            error: error, replacedDocument: replacedDocument, fallbackURL: reporter.pendingURL ?? webKitView?.url)
        {
            reporter.failed(failure)
        } else {
            reporter.interrupted()
        }
    }

    // MARK: - Actions - Shared Script Message Routing

    /// Forwards a script message a web view other than this page's posted to the page that owns it.
    func forwardForeignScriptMessage(
        _ scriptMessage: WKScriptMessage, in webView: WKWebView, using handler: (any WebKitPageHosting) -> Void
    ) -> Bool {
        guard let source = scriptMessage.webView, source !== webView else { return false }
        if let target = webKitEnginePage?.binding?.page(showing: source)?.host { handler(target) }
        return true
    }

    func receiveCredentialMessage(_ scriptMessage: WKScriptMessage) {
        guard let webView = webKitView else { return }
        if forwardForeignScriptMessage(
            scriptMessage, in: webView, using: { $0.receiveCredentialMessage(scriptMessage) })
        {
            return
        }
        credentialSession.receive(scriptMessage, in: webView)
    }

    func receiveCosmeticFilterMessage(_ scriptMessage: WKScriptMessage) {
        guard let webView = webKitView else { return }
        if forwardForeignScriptMessage(
            scriptMessage, in: webView, using: { $0.receiveCosmeticFilterMessage(scriptMessage) })
        {
            return
        }
        let session =
            cosmeticFilters
            ?? BrowserCosmeticFilterSession(
                webView: webView, core: downloadCenter.core, spaceID: spaceID, picker: elementPicker)
        cosmeticFilters = session
        session.receive(scriptMessage)
    }

    /// Builds the `PageSnapshot` reported to the core from a WebKit view's live state.
    func webKitPageSnapshot(pendingURL: String?, in webView: WKWebView, media: PageMediaActivity) -> PageSnapshot {
        let overrides = serverTrustOverrides
        let profileID = profileID
        return PageSnapshot(
            url: webView.url?.absoluteString,
            pendingURL: pendingURL,
            title: webView.title ?? "",
            isLoading: webView.isLoading,
            security: PageSecurityFacts(
                webKitURL: webView.url,
                hasOnlySecureContent: webView.hasOnlySecureContent,
                serverTrust: webView.serverTrust,
                isApprovedOverride: { overrides.isApproved($0, for: profileID) }),
            media: media)
    }

    /// Installs the content bridges shared between macOS and iOS on a page's own controller.
    func installSharedContentBridges(
        in controller: WKUserContentController, allowsCredentialAccess: Bool, installsPasskeyBridge: Bool
    ) {
        _ = BrowserBlockedPopupContentBridge.install(in: controller) { [weak self] in
            self?.receiveBlockedPopupMessage($0)
        }
        _ = BrowserGeolocationContentBridge.install(in: controller) { [weak self] in
            self?.receiveGeolocationMessage($0)
        }
        _ = BrowserCosmeticFilterContentBridge.install(in: controller) { [weak self] in
            self?.receiveCosmeticFilterMessage($0)
        }
        guard allowsCredentialAccess else { return }
        _ = BrowserCredentialContentBridge.install(in: controller) { [weak self] in
            self?.receiveCredentialMessage($0)
        }
        if installsPasskeyBridge {
            _ = Self.installPasskeyBridge(in: controller) { [weak self] in
                self?.receiveWebAuthnScriptMessage($0)
            }
        }
    }
}
