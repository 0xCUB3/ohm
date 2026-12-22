import Dispatch
import Observation
import UIKit
import UniformTypeIdentifiers
import WebKit

extension MobileBrowserPage: WKNavigationDelegate {
    private func downloadFeedbackSource(
        for destinationURL: URL?,
        in webView: WKWebView
    ) -> BrowserDownloadFeedbackSource? {
        guard
            let capture = downloadSourceStore.consume(
                destinationURL: destinationURL
            ),
            let window = webView.window,
            webView.bounds.width > 0,
            webView.bounds.height > 0
        else { return nil }
        let pointInWebView = CGPoint(
            x: capture.normalizedTouchPoint.x * webView.bounds.width,
            y: capture.normalizedTouchPoint.y * webView.bounds.height
        )
        let pointInWindow = webView.convert(pointInWebView, to: window)
        guard pointInWindow.x.isFinite, pointInWindow.y.isFinite else {
            return nil
        }
        return BrowserDownloadFeedbackSource(
            pointInGlobal: pointInWindow,
            windowIdentifier: ObjectIdentifier(window)
        )
    }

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
        linkActivationSourceStore.removeAll()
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
        blockedRequests.startDocument()
        zoomSession.committed(webView.url)
        mediaSessionCoordinator?.didCommitNavigation()
        committedNavigationCount &+= 1
        // A new document drops the supplements that described the old one; a
        // return to history keeps the entries the person may go forward to.
        navigationHistory.documentDidCommit(in: webView.backForwardList)
        refreshNavigationState()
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
        // in only to close again once the file arrives.
        if followsLinkTap, navigationAction.targetFrame == nil, Self.namesFile(navigationAction.request.url) {
            decisionHandler(.download)
            return
        }
        navigationDecider.decision(
            for: navigationAction,
            isAppInitiated: isAppInitiated(navigationAction)
        ).apply(to: self, for: navigationAction, in: webView, decisionHandler: decisionHandler)
    }

    /// Where the person touched the link `navigationAction` follows, for a
    /// link they activated at the top level, which a Peek grows from.
    func linkSourcePresentation(
        for navigationAction: WKNavigationAction, in webView: WKWebView
    ) -> BrowserPeekSourcePresentation? {
        let gesture = navigationAction.linkGesture
        return gesture.userActivated && gesture.topLevel
            ? linkActivationSourceStore.consume(destinationURL: navigationAction.request.url) : nil
    }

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
        let feedbackSource = downloadFeedbackSource(
            for: navigationAction.request.url,
            in: webView
        )
        startDownload(download, feedbackSource: feedbackSource)
        discardDownloadOnlySurfaceIfNeeded()
    }

    func webView(
        _ webView: WKWebView,
        navigationResponse: WKNavigationResponse,
        didBecome download: WKDownload
    ) {
        let feedbackSource = downloadFeedbackSource(
            for: download.originalRequest?.url
                ?? navigationResponse.response.url,
            in: webView
        )
        startDownload(download, feedbackSource: feedbackSource)
        discardDownloadOnlySurfaceIfNeeded()
    }

    /// Hands a download the page's web view started to WebKit's binding, which
    /// runs it as the engine's own. Only Ohm's trusted activation bridge counts
    /// it as the person's own.
    private func startDownload(_ download: WKDownload, feedbackSource: BrowserDownloadFeedbackSource?) {
        webKitPage.startDownload(
            download,
            isUserInitiated: feedbackSource != nil)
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
        httpAuthenticationSession.authenticationFailed()
        recordNavigationFailure(
            error,
            replacedDocument: false,
            navigation: navigation
        )
    }
}
