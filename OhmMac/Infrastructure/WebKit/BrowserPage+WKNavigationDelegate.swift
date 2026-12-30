import AppKit
import Combine
import Foundation
import Observation
import OhmCore
import UniformTypeIdentifiers
import WebKit

extension BrowserPage: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation?) {
        invalidateFindDocument()
        linkHover?.beginNavigation()
        linkDrag?.beginNavigation()
        linkDrag?.clearFrames()
        focusRestoration.invalidate()
        beginProvisionalNavigation(navigation)
        pictureInPicture?.invalidate()
        cancelElementPicking()
        devNavigationDidStart(to: webView.url)
        beginHostedWebNotificationNavigation()
        readerModeSession?.invalidate()
        faviconSession?.invalidate()
        webKitAdapter?.reporter?.started(webView.url)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation?) {
        guard
            commitWebKitNavigation(
                navigation, in: webView, reporter: webKitAdapter?.reporter,
                beforeHistoryCommit: {
                    topColor.committed()
                    linkHover?.didCommitNavigation()
                    linkDrag?.didCommitNavigation()
                    pictureInPicture?.navigationDidCommit()
                })
        else { return }
        invalidateFindDocument()
        if !pageEngine.reportsNavigationState {
            webKitAdapter?.reporter?.stateChanged()
        }
        webKitAdapter?.webKitPage.resetAutomaticDownloads()
    }

    /// WebKit names this only privately. A system without it reports nothing, and the page shows no count.
    @objc(_webView:contentRuleListWithIdentifier:performedAction:forURL:)
    func webView(
        _ webView: WKWebView, contentRuleListWithIdentifier identifier: String, performedAction action: NSObject,
        forURL url: URL
    ) {
        recordBlockedContentRuleAction(action, forURL: url)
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
        webKitAdapter?.reporter?.redirected(to: redirectedURL)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        if navigationAction.targetFrame?.isMainFrame == true {
            webKitAdapter?.webKitPage.engine.noteRestoredRequest(navigationAction.request)
            if let url = navigationAction.request.url, url.isFileURL,
                webKitAdapter?.ownsUserContentController == true
            {
                Self.installNoteBridge(in: webView.configuration.userContentController)
            }
        }
        let decision = navigationDecider.decision(
            for: navigationAction, isAppInitiated: isAppInitiated(navigationAction, in: webView))
        decision.apply(to: self, for: navigationAction, in: webView, decisionHandler: decisionHandler)
    }

    /// Where the pointer clicked the link `navigationAction` follows, for a
    /// link the person activated, which a Peek grows from.
    func linkSourcePresentation(
        for navigationAction: WKNavigationAction, in webView: WKWebView
    ) -> BrowserPeekSourcePresentation? {
        navigationAction.navigationType == .linkActivated
            ? peekSourcePresentation(for: navigationAction.request.url, in: webView) : nil
    }

    /// Opens a modified click's link in a new tab of the page's Space.
    func routeModifiedLink(_ request: URLRequest, in spaceID: UUID, selecting: Bool) {
        openModifiedLink(request, spaceID, selecting)
    }

    private func peekSourcePresentation(
        for destinationURL: URL?,
        in webView: WKWebView
    ) -> BrowserPeekSourcePresentation? {
        guard let window = webView.window, let content = window.contentView else { return nil }
        let pointInWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let pointInWebView = webView.convert(pointInWindow, from: nil)
        guard webView.bounds.contains(pointInWebView) else { return nil }

        return BrowserPeekSourcePresentation(
            touchPoint: content.convert(pointInWindow, from: nil),
            in: content.bounds.size,
            hasTopLeadingOrigin: content.isFlipped,
            label: destinationURL?.host ?? "Link"
        )
    }

    private func downloadFeedbackSource(
        for destinationURL: URL?,
        in webView: WKWebView
    ) -> BrowserDownloadFeedbackSource? {
        guard
            let capture = downloadSourceStore.consume(
                destinationURL: destinationURL
            ),
            let window = webView.window,
            let contentView = window.contentView,
            webView.bounds.width > 0,
            webView.bounds.height > 0
        else { return nil }

        var pointInWebView = CGPoint(
            x: capture.normalizedTouchPoint.x * webView.bounds.width,
            y: capture.normalizedTouchPoint.y * webView.bounds.height
        )
        if !webView.isFlipped {
            pointInWebView.y = webView.bounds.height - pointInWebView.y
        }
        let pointInWindow = webView.convert(pointInWebView, to: nil)
        let pointInContent = contentView.convert(pointInWindow, from: nil)
        let pointFromTopLeading = CGPoint(
            x: pointInContent.x,
            y: contentView.isFlipped
                ? pointInContent.y
                : contentView.bounds.height - pointInContent.y
        )
        guard pointFromTopLeading.x.isFinite,
            pointFromTopLeading.y.isFinite
        else { return nil }
        return BrowserDownloadFeedbackSource(
            pointInGlobal: pointFromTopLeading,
            windowIdentifier: ObjectIdentifier(window)
        )
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
    ) {
        if navigationResponse.isForMainFrame {
            webKitAdapter?.webKitPage.engine.noteRestoredResponse(navigationResponse.response)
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
        startDownload(
            download, in: webView,
            // Only Ohm's trusted activation bridge may strengthen WebKit's own
            // initiation signal. A synthetic `.linkActivated` navigation is not proof
            // of a user gesture and must remain subject to automatic-download policy.
            isUserInitiated: feedbackSource != nil,
            feedbackSource: feedbackSource)
        discardEmptySurfaceIfNeeded()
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
        startDownload(
            download, in: webView,
            isUserInitiated: feedbackSource != nil,
            feedbackSource: feedbackSource)
        discardEmptySurfaceIfNeeded()
    }

    /// Hands a download the page's web view started to WebKit's binding, which
    /// runs it as the engine's own. Once the core says it began, the page
    /// shows it leaving, from the link the person clicked when the pointer
    /// has left the page.
    func startDownload(
        _ download: WKDownload, in webView: WKWebView, isUserInitiated: Bool,
        feedbackSource: BrowserDownloadFeedbackSource? = nil
    ) {
        guard allowsDownloads, let webKitPage = webKitAdapter?.webKitPage else {
            download.cancel { _ in }
            return
        }
        startedDownloadSource = feedbackSource
        webKitPage.startDownload(download, isUserInitiated: isUserInitiated)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        OhmDiagnosticJournal.shared.recordPageCrash(
            host: webView.url?.host() ?? live.documentURL?.host(),
            engine: BrowserEngineImplementation.Family.webKit.name,
            reason: "web_content_process_terminated",
            isPrivateSpace: isPrivateBrowsing)
        resetForWebContentProcessTermination()
        faviconSession?.invalidate()
        invalidateFindDocument()
        readerModeSession?.invalidate()
        linkHover?.beginNavigation()
        linkDrag?.beginNavigation()
        linkDrag?.clearFrames()
        focusRestoration.invalidate()
        pictureInPicture?.invalidate()
        reportWebContentProcessStopped()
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

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        guard isCurrentNavigation(navigation) else { return }
        activeNavigation = nil
        finishWebKitNavigation(in: webView) { [weak self] title, finishedURL in
            guard let self else { return }
            // The page keeps a clear under-page colour until its first load
            // finishes, so it follows the count once the count has moved.
            self.updateUnderPageBackground()
            self.webKitAdapter?.reporter?.finished(finishedURL, title: title)
        }
        mediaSessionCoordinator?.didFinishNavigation()
        refreshFavicon()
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
        didFail navigation: WKNavigation?,
        withError error: any Error
    ) {
        webKitAdapter?.webKitPage.engine.cancelPendingRestoreReload()
        if isCurrentNavigation(navigation) {
            navigationHistory.clearPendingLink()
            linkHover?.didFailNavigation()
            linkDrag?.didFinishNavigation()
            devNavigationDidFail()
        }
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
        webKitAdapter?.webKitPage.engine.cancelPendingRestoreReload()
        if isCurrentNavigation(navigation) {
            navigationHistory.clearPendingLink()
            linkHover?.didFailNavigation()
            linkDrag?.didFinishNavigation()
            devNavigationDidFail()
        }
        httpAuthenticationSession.authenticationFailed()
        recordNavigationFailure(
            error,
            replacedDocument: false,
            navigation: navigation
        )
    }
}
