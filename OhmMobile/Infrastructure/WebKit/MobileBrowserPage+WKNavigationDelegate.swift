import UIKit
import WebKit

extension MobileBrowserPage: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation?) {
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
        readerModeSession.invalidate()
        faviconSession.invalidate()
        reporter.started(webView.url)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation?) {
        guard isCurrentNavigation(navigation) else { return }
        if let reload = webKitPage.engine.reloadAfterRestoreIfNeeded() {
            activeNavigation = reload
            return
        }
        blockedRequests.send()
        if let url = webView.url { reporter.committed(url) }
        prepareStorefront(for: webView.url)
        blockedRequests.startDocument()
        zoomSession.committed(webView.url)
        mediaSessionCoordinator?.didCommitNavigation()
        committedNavigationCount &+= 1
        // A new document drops the supplements that described the old one; a
        // return to history keeps the entries the person may go forward to.
        webKitPage.engine.documentDidCommit()
        navigationHistory.documentDidCommit(in: webView.backForwardList)
        reporter.stateChanged()
        webKitPage.resetAutomaticDownloads()
    }

    /// WebKit names this only privately. A system without it reports nothing, and the page shows no count.
    @objc(_webView:contentRuleListWithIdentifier:performedAction:forURL:)
    func webView(
        _ webView: WKWebView, contentRuleListWithIdentifier identifier: String, performedAction action: NSObject,
        forURL url: URL
    ) {
        guard action.responds(to: NSSelectorFromString("blockedLoad")),
            action.value(forKey: "blockedLoad") as? Bool == true, let host = url.host()
        else { return }
        blockedRequests.record(host)
    }

    func webView(
        _ webView: WKWebView,
        didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation?
    ) {
        guard isCurrentNavigation(navigation),
            let redirectedURL = webView.url
        else { return }
        prepareStorefront(for: redirectedURL)
        navigationHistory.redirectLink(to: redirectedURL)
        reporter.redirected(to: redirectedURL)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        guard isCurrentNavigation(navigation) else { return }
        completeNavigation()
        mediaSessionCoordinator?.didFinishNavigation()
        Task { [weak self] in
            await self?.refreshReaderModeAvailability()
        }
        Task { [weak self] in
            await self?.translation.look(at: self?.translationDocument)
        }
        Task {
            await httpAuthenticationSession.authenticationSucceeded()
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        let followsLinkTap = navigationAction.navigationType == .linkActivated
        if navigationAction.targetFrame?.isMainFrame == true {
            mainFrameFollowsLinkTap = followsLinkTap
            webKitPage.engine.noteRestoredRequest(navigationAction.request)
        }
        // A new-tab link to a file downloads from this page, so no tab slides
        // in only to close again once the file arrives. If a web page answers
        // instead, `didBecome` opens the tab after all.
        if Self.guessesFile(navigationAction) {
            decisionHandler(.download)
            return
        }
        let decision = navigationDecider.decision(
            for: navigationAction, isAppInitiated: isAppInitiated(navigationAction))
        decision.apply(to: self, for: navigationAction, in: webView, decisionHandler: decisionHandler)
    }

    /// A Peek here comes up in the middle, not out of its link.
    func linkSourcePresentation(
        for navigationAction: WKNavigationAction, in webView: WKWebView
    ) -> BrowserPeekSourcePresentation? { nil }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
    ) {
        if navigationResponse.isForMainFrame {
            webKitPage.engine.noteRestoredResponse(navigationResponse.response)
        }
        // Only a link the person tapped downloads its file: a reload, a
        // history step or a tab restoring what it showed keeps showing it.
        if navigationResponse.isForMainFrame, mainFrameFollowsLinkTap, Self.isFile(navigationResponse) {
            decisionHandler(.download)
            return
        }
        decideResponsePolicy(for: navigationResponse, in: webView, decisionHandler: decisionHandler)
    }

    func webView(
        _ webView: WKWebView,
        navigationAction: WKNavigationAction,
        didBecome download: WKDownload
    ) {
        var openPage: (@MainActor () -> Void)?
        if Self.guessesFile(navigationAction) {
            let request = navigationAction.request
            let selecting = corePage.selectsOpenedWindow(gesture: navigationAction.linkGesture)
            openPage = { [weak self] in self?.openLinkInNewTab(request, selecting: selecting) }
        }
        startDownload(download, from: navigationAction.request.url, openPage: openPage)
        discardEmptySurfaceIfNeeded()
    }

    func webView(
        _ webView: WKWebView,
        navigationResponse: WKNavigationResponse,
        didBecome download: WKDownload
    ) {
        startDownload(download, from: download.originalRequest?.url ?? navigationResponse.response.url)
        discardEmptySurfaceIfNeeded()
    }

    /// Hands a download the page's web view started to WebKit's binding, which
    /// runs it as the engine's own. Only Ohm's trusted activation bridge counts
    /// it as the person's own. `openPage` shows what a guessed file turned out
    /// to be when a web page answers.
    private func startDownload(
        _ download: WKDownload, from url: URL?, openPage: (@MainActor () -> Void)? = nil
    ) {
        let isPressed = downloadSourceStore.consume(destinationURL: url) != nil
        guard let binding = webKitPage.binding else {
            download.cancel { _ in }
            return
        }
        binding.downloads.start(
            download, from: webKitPage, isUserInitiated: isPressed && webView.window != nil, openPage: openPage)
    }

    func webView(
        _ webView: WKWebView,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler:
            @escaping @MainActor @Sendable (
                URLSession.AuthChallengeDisposition,
                URLCredential?
            ) -> Void
    ) {
        answerChallenge(challenge, completionHandler: completionHandler)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webKitPage.engine.cancelPendingRestoreReload()
        sitePermissionSession.resetMediaGrants()
        sitePermissionRequests.cancelAll()
        faviconSession.invalidate()
        translation.reset()
        readerModeSession.invalidate()
        mediaSessionCoordinator?.webContentProcessDidTerminate()
        httpAuthenticationSession.authenticationFailed()
        recordWebContentTermination()
    }

    func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation?,
        withError error: any Error
    ) {
        webKitPage.engine.cancelPendingRestoreReload()
        if isCurrentNavigation(navigation) { navigationHistory.clearPendingLink() }
        httpAuthenticationSession.authenticationFailed()
        recordNavigationFailure(
            error,
            replacedDocument: true,
            navigation: navigation
        )
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation?,
        withError error: any Error
    ) {
        webKitPage.engine.cancelPendingRestoreReload()
        if isCurrentNavigation(navigation) { navigationHistory.clearPendingLink() }
        httpAuthenticationSession.authenticationFailed()
        recordNavigationFailure(
            error,
            replacedDocument: false,
            navigation: navigation
        )
    }
}
