import AppKit
import Foundation
import WebKit

extension BrowserPage: WKUIDelegate {
    // MARK: - Actions - Desktop Callbacks

    /// Only a wheel gesture WebKit leaves unused can take Ohm's Back action.
    @objc(_webView:didNotHandleWheelEvent:)
    func webView(_ webView: WKWebView, didNotHandleWheelEvent event: NSEvent?) {
        guard let event, webView === self.webKitView else { return }
        (webView as? BrowserDesktopWebView)?.trackBackSwipe(event)
    }

    /// The PDF HUD supplies live document bytes through this SPI instead of
    /// creating a WKDownload; refetching can lose edits or authenticated state.
    @objc(_webView:saveDataToFile:suggestedFilename:mimeType:originatingURL:)
    func webView(
        _ webView: WKWebView,
        saveDataToFile data: Data,
        suggestedFilename: String,
        mimeType: String,
        originatingURL: URL
    ) {
        guard webView === self.webKitView else { return }
        let assignment = BrowserSpaceRuntimeAssignment(spaceID: spaceID, profileID: profileID)
        let feedbackSource = BrowserMacDownloadFeedbackSource.capture(in: webView)
        Task { [downloadCenter, spaceName] in
            await downloadCenter.saveData(
                data, suggestedFilename: suggestedFilename, mimeType: mimeType,
                originatingURL: originatingURL, assignment: assignment,
                spaceName: spaceName, feedbackSource: feedbackSource)
        }
    }

    /// Covers desktop PiP entry from WebKit's video menu, including cross-origin frames.
    @objc(_webView:hasVideoInPictureInPictureDidChange:)
    func webView(_ webView: WKWebView, hasVideoInPictureInPictureDidChange isActive: Bool) {
        guard webView === webKitView else { return }
        if isActive, webKitEngine?.hasVideoInPictureInPicture != true {
            BrowserPictureInPicturePresenter.webKitEntered(from: self)
        }
        pictureInPicture?.nativePresentationDidChange(isActive: isActive)
        webKitEngine?.hasVideoInPictureInPicture = isActive
        refreshMediaActivity()
    }

    /// WebKit exposes `beforeunload` only through this desktop SPI.
    @objc(_webView:runBeforeUnloadConfirmPanelWithMessage:initiatedByFrame:completionHandler:)
    func webView(
        _ webView: WKWebView,
        runBeforeUnloadConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        let engine = webKitEngine
        engine?.beforeUnloadPanelWillAppear()
        askScriptDialog(.beforeUnload, message: message, defaultText: nil, frame: frame) { leaving, _ in
            completionHandler(leaving)
            engine?.beforeUnloadPanelDidFinish(leaving: leaving)
        }
    }

    /// Fullscreen also sends this callback, so only a live PiP source asks the core to reveal its tab.
    @objc(_webViewFullscreenMayReturnToInline:)
    func webViewFullscreenMayReturnToInline(_ webView: WKWebView) {
        guard webView === self.webKitView, pictureInPicture?.canRestoreSource == true else { return }
        corePage.report(PictureInPictureReturned(pageID: corePage.id))
    }

    // MARK: - Actions - Popups and Lifecycle

    /// Builds a popup from WebKit's configuration to keep `window.opener` and
    /// `about:blank` writable; the core decides where it shows and keeps it on WebKit.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        recordAcceptedPopup()
        let externalSchemeCoordinator = externalSchemeCoordinator
        let popups = BrowserPopupCoordinator {
            externalSchemeCoordinator.handOff(destinationURL: $0, trigger: $1, origin: $2)
        }
        let input = (webView as? BrowserDesktopWebView)?.personInput
        let reported = navigationAction.linkGesture
        let foreground = corePage.selectsOpenedWindow(gesture: input?.gesture(for: reported) ?? reported)
        let popup = WebKitPopup(configuration: configuration, features: windowFeatures.popupWindowFeatures)
        return popups.resolveOpen(for: navigationAction, currentURL: webView.url) { _ in
            webKitAdapter?.webKitPage.offer(
                popup, for: navigationAction.request, foreground: foreground, isPersons: input != nil)?.webView
        }
    }

    func webViewDidClose(_ webView: WKWebView) {
        // A close Ohm prepared reports its approval here, not a script close.
        if webKitEngine?.webViewDidClose() == true { return }
        corePage.report(PageCloseRequested(pageID: corePage.id))
    }

    // MARK: - Actions - Dialogs and Panels

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable () -> Void
    ) {
        askScriptDialog(.alert, message: message, defaultText: nil, frame: frame) { _, _ in completionHandler() }
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        askScriptDialog(.confirm, message: message, defaultText: nil, frame: frame) { accepted, _ in
            completionHandler(accepted)
        }
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable (String?) -> Void
    ) {
        askScriptDialog(.prompt, message: prompt, defaultText: defaultText, frame: frame) { accepted, text in
            completionHandler(accepted ? text ?? "" : nil)
        }
    }

    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void
    ) {
        if let files = agentDesk?.files() {
            let readable = files.isEmpty ? nil : files
            if let readable { try? fileUploadAccess.prepare(readable) }
            return completionHandler(readable)
        }
        let options = BrowserFileInputOptions(
            allowsDirectories: parameters.allowsDirectories,
            allowsMultipleSelection: parameters.allowsMultipleSelection
        )
        dialogPresenter.presentFileInput(options: options, request: frame.request) { [weak self] urls in
            guard let self, let urls else { return completionHandler(nil) }
            do {
                try self.fileUploadAccess.prepare(urls)
                completionHandler(urls)
            } catch {
                self.dialogPresenter.presentFileAccessFailure(error, request: frame.request) { completionHandler(nil) }
            }
        }
    }

    // MARK: - Actions - Permissions

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void
    ) {
        answerMediaCapture(type, origin: origin, in: webView, decisionHandler: decisionHandler)
    }

    @available(macOS 27.0, *)
    func webView(
        _ webView: WKWebView,
        requestGeolocationPermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void
    ) {
        answerLocation(origin: origin, frame: frame, in: webView, decisionHandler: decisionHandler)
    }
}
