import Dispatch
import UIKit
import WebKit

extension MobileBrowserPage: WKUIDelegate {
    // MARK: - Static Variables

    // Identifiers WebKit assigns in `_WKElementAction.mm` (`elementActionTypeToUIActionIdentifier`).
    static let webKitCopyActionIdentifier = UIAction.Identifier("WKElementActionTypeCopy")
    static let webKitShareActionIdentifier = UIAction.Identifier("WKElementActionTypeShare")
    static let webKitAddToReadingListActionIdentifier = UIAction.Identifier("WKElementActionTypeAddToReadingList")

    // MARK: - Actions - Link Context Menu

    /// Filters WebKit's link menu so every address leaving Ohm goes through
    /// Super Copy (fail-closed when the core yields no URL), drops Reading List,
    /// and prunes empty submenus.
    static func superCopyLinkActions(
        _ suggested: [UIMenuElement],
        link: BrowserCopiedLink?,
        onCopy: @escaping (BrowserCopiedLink) -> Void,
        onShare: @escaping (URL) -> Void
    ) -> [UIMenuElement] {
        suggested.compactMap { element in
            if let menu = element as? UIMenu {
                let children = superCopyLinkActions(menu.children, link: link, onCopy: onCopy, onShare: onShare)
                return children.isEmpty ? nil : menu.replacingChildren(children)
            }
            guard let action = element as? UIAction else { return element }
            switch action.identifier {
            case webKitCopyActionIdentifier:
                guard let link, link.url != nil else { return nil }
                return UIAction(
                    title: String(localized: "Copy Link"), image: UIImage(systemName: "doc.on.doc"),
                    identifier: action.identifier
                ) { _ in onCopy(link) }
            case webKitShareActionIdentifier:
                guard let cleanedURL = link?.url else { return nil }
                return UIAction(
                    title: String(localized: "Share…"), image: UIImage(systemName: "square.and.arrow.up"),
                    identifier: action.identifier
                ) { _ in onShare(cleanedURL) }
            case webKitAddToReadingListActionIdentifier:
                return nil
            default:
                return action
            }
        }
    }

    func webView(
        _ webView: WKWebView,
        contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
        completionHandler: @escaping @MainActor (UIContextMenuConfiguration?) -> Void
    ) {
        contextMenuPreviewCommit = nil
        guard elementInfo.linkURL != nil, linkPeekPressCoordinator.phase.holdsLink else {
            return answerContextMenu(for: elementInfo, in: webView, completionHandler: completionHandler)
        }
        // A held link opens Peek rather than WebKit's menu; wait until the press decides.
        linkPeekPressCoordinator.whenSettled { [weak self] opensPeek in
            guard let self else { return completionHandler(nil) }
            guard opensPeek else {
                return self.answerContextMenu(for: elementInfo, in: webView, completionHandler: completionHandler)
            }
            completionHandler(UIContextMenuConfiguration(identifier: nil, previewProvider: nil, actionProvider: nil))
            DispatchQueue.main.async { [weak self] in self?.dismissLinkMenu() }
        }
    }

    private func sanitizedLinkActions(
        _ suggested: [UIMenuElement],
        url: URL,
        link: BrowserCopiedLink?,
        isCurrent: @escaping () -> Bool
    ) -> [UIMenuElement] {
        Self.superCopyLinkActions(
            suggested,
            link: link,
            onCopy: { [weak self] _ in
                guard let self, isCurrent() else { return }
                let fresh = self.downloadCenter.core.linkToCopy(url)
                if BrowserPageLinkClipboard.copy(fresh) { self.host?.notices.show(.urlCopied) }
            },
            onShare: { [weak self] _ in
                guard let self, isCurrent(), let cleanedURL = self.downloadCenter.core.linkToCopy(url).url else {
                    return
                }
                MobileBrowserDialogPresenter.present(
                    UIActivityViewController(activityItems: [cleanedURL], applicationActivities: nil))
            }
        )
    }

    private func answerContextMenu(
        for elementInfo: WKContextMenuElementInfo,
        in webView: WKWebView,
        completionHandler: @escaping @MainActor (UIContextMenuConfiguration?) -> Void
    ) {
        guard let url = elementInfo.linkURL, ExternalWebLink.accepts(url) else { return completionHandler(nil) }
        let copiedLink = downloadCenter.core.linkToCopy(url)
        let generation = committedNavigationCount
        weak var originWindow = webView.window
        let isDocumentCurrent: () -> Bool = { [weak self, weak webView, weak originWindow] in
            guard let self, let webView else { return false }
            return self.webView === webView
                && self.webView.window === originWindow
                && self.committedNavigationCount == generation
        }
        guard webView === self.webView, let context = linkNavigationContext, let window = webView.window else {
            return completionHandler(
                UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] suggested in
                    guard let self, isDocumentCurrent() else {
                        return UIMenu(
                            children: Self.superCopyLinkActions(
                                suggested, link: nil, onCopy: { _ in }, onShare: { _ in }))
                    }
                    return UIMenu(
                        children: self.sanitizedLinkActions(
                            suggested, url: url, link: copiedLink, isCurrent: isDocumentCurrent))
                }
            )
        }
        let source = BrowserTabRuntimeAssignment(
            tabID: context.tabID, spaceID: context.spaceID, profileID: context.assignment.profileID
        )
        let currentSpace = BrowserSpaceRuntimeAssignment(spaceID: source.spaceID, profileID: source.profileID)
        let isCurrent: () -> Bool = { [weak self, weak window] in
            guard let self, let window else { return false }
            return self.webView.window === window
                && self.committedNavigationCount == generation
                && self.linkNavigationContext?.tabID == source.tabID
                && self.linkNavigationContext?.assignment == currentSpace
                && self.linkDestinationHost.browser?.shownTab?.id == source.tabID
                && self.linkDestinationHost.canOpenLink(from: source)
        }
        let open: (BrowserSpaceRuntimeAssignment) -> Void = { [weak self] destination in
            if isCurrent() { self?.linkDestinationHost.openLink(url, from: source, in: destination) }
        }
        contextMenuPreviewCommit = { open(currentSpace) }
        completionHandler(
            UIContextMenuConfiguration(
                identifier: nil,
                previewProvider: { [weak self] in
                    guard isCurrent(), let self, linkPeekPressCoordinator.phase != .committed else { return nil }
                    return MobileBrowserLinkPreviewController(url: url, source: self.webView, isCurrent: isCurrent)
                }
            ) { [weak self] suggested in
                if self?.linkPeekPressCoordinator.phase == .committed { return UIMenu(children: []) }
                guard let self, isCurrent(), let space = linkDestinationHost.browser?.spaceModel(source.spaceID) else {
                    return UIMenu(
                        children: Self.superCopyLinkActions(
                            suggested, link: nil, onCopy: { _ in }, onShare: { _ in }))
                }
                var actions: [UIMenuElement] = [
                    UIAction(
                        title: String(localized: "Open in Current Space"),
                        image: UIImage(systemName: space.settings.symbol)
                    ) { _ in open(currentSpace) },
                    UIAction(
                        title: String(localized: "Open in Background Tab"),
                        image: UIImage(systemName: "plus.square.on.square")
                    ) { [weak self] _ in
                        guard let self, isCurrent(), let browser = self.linkDestinationHost.browser else { return }
                        if browser.openBackgroundTab(url: url, in: currentSpace.spaceID) != nil {
                            self.host?.notices.show(
                                BrowserNotice(
                                    message: String(localized: "Opened in Background Tab"),
                                    systemImage: "plus.square.on.square"))
                        }
                    },
                ]
                if UIDevice.current.userInterfaceIdiom == .pad {
                    if host?.transientBrowsing != nil {
                        actions.append(
                            UIAction(
                                title: String(localized: "Open Link in Peek"),
                                image: UIImage(systemName: "rectangle.on.rectangle")
                            ) { [weak self] _ in
                                guard let self, isCurrent() else { return }
                                self.openPeek(
                                    BrowserPeekRequest(
                                        url: url, sourceTabID: source.tabID, sourceTitle: context.title,
                                        spaceAssignment: currentSpace, trigger: .contextMenu))
                            })
                    }
                    if let browser = linkDestinationHost.browser,
                        browser.canOpenLinkInSplit(joining: source.tabID, matching: currentSpace)
                    {
                        actions.append(
                            UIAction(
                                title: String(localized: "Open Link in Split View"),
                                image: UIImage(systemName: "rectangle.split.2x1")
                            ) { [weak self] _ in
                                guard let self, isCurrent(), let browser = self.linkDestinationHost.browser else {
                                    return
                                }
                                _ = browser.openLinkInSplit(url: url, joining: source.tabID, matching: currentSpace)
                            })
                    }
                }
                let spaces = linkDestinationHost.otherSpaces(from: source)
                if !spaces.isEmpty {
                    actions.append(
                        UIMenu(
                            title: String(localized: "Open in Other Space"),
                            image: UIImage(systemName: "square.stack"),
                            children: spaces.map { target in
                                UIAction(
                                    title: target.settings.name, image: UIImage(systemName: target.settings.symbol)
                                ) { _ in open(BrowserSpaceRuntimeAssignment(space: target)) }
                            }
                        ))
                }
                return UIMenu(
                    children: [UIMenu(options: .displayInline, children: actions)]
                        + self.sanitizedLinkActions(suggested, url: url, link: copiedLink, isCurrent: isCurrent))
            })
    }

    func webView(_ webView: WKWebView, contextMenuWillPresentForElement elementInfo: WKContextMenuElementInfo) {
        guard elementInfo.linkURL != nil, linkPeekPressCoordinator.phase == .committed else { return }
        DispatchQueue.main.async { [weak self] in self?.dismissLinkMenu() }
    }

    func webView(
        _ webView: WKWebView,
        contextMenuForElement elementInfo: WKContextMenuElementInfo,
        willCommitWithAnimator animator: any UIContextMenuInteractionCommitAnimating
    ) {
        guard webView === self.webView, let commit = contextMenuPreviewCommit else { return }
        animator.addCompletion(commit)
    }

    func webView(_ webView: WKWebView, contextMenuDidEndForElement elementInfo: WKContextMenuElementInfo) {
        contextMenuPreviewCommit = nil
    }

    // MARK: - Actions - Popups and Lifecycle

    /// Builds a popup from WebKit's configuration to keep `window.opener` and
    /// `about:blank` writable; the core decides where it shows.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        recordAcceptedPopup()
        let foreground = corePage.selectsOpenedWindow(gesture: navigationAction.linkGesture)
        return popupCoordinator.resolveOpen(for: navigationAction, currentURL: webView.url) { _ in
            webKitPage.offer(
                WebKitPopup(configuration: configuration), for: navigationAction.request, foreground: foreground
            )?.webView
        }
    }

    @objc(_webView:hasVideoInPictureInPictureDidChange:)
    func webView(_ webView: WKWebView, hasVideoInPictureInPictureDidChange isActive: Bool) {
        webKitEngine?.hasVideoInPictureInPicture = isActive
        refreshMediaActivity()
    }

    func webViewDidClose(_ webView: WKWebView) {
        corePage.report(PageCloseRequested(pageID: corePage.id))
    }

    // MARK: - Actions - Dialogs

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

    // Leave runOpenPanelWith unimplemented on iOS so WebKit keeps its native Photos, camera, and Files flow.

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

    @available(iOS 27.0, *)
    func webView(
        _ webView: WKWebView,
        requestGeolocationPermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void
    ) {
        answerLocation(origin: origin, frame: frame, in: webView, decisionHandler: decisionHandler)
    }
}
