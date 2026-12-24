import AppKit
import Foundation
import WebKit

/// The page's WebKit-only state, read by its WebKit delegate conformances and
/// bridges. Each is empty when another engine hosts the page.
extension BrowserPage {
    var webKitAdapter: BrowserWebKitPageAdapter? { engineAdapter as? BrowserWebKitPageAdapter }
    /// The page WebKit's binding built for this page, or nil when another
    /// engine hosts it.
    var webKitEnginePage: WebKitEnginePage? { webKitAdapter?.webKitPage }
    var contentRules: BrowserPageContentRuleSession? { webKitAdapter?.contentRuleSession }
    var webKitView: WKWebView? { webKitAdapter?.webView }
    /// Pictures what the page shows, for a moment's use. WebKit hands over the image itself, which is
    /// quicker than the encoded capture any engine makes.
    func takePicture(_ completion: @escaping @MainActor (NSImage?) -> Void) {
        takePicture(area: nil, completion)
    }

    /// Pictures `area` of what the page shows, or the whole view when nil,
    /// optionally scaled to `width` points.
    func takePicture(
        area: CGRect?,
        width: CGFloat? = nil,
        _ completion: @escaping @MainActor (NSImage?) -> Void
    ) {
        guard let webKitView else {
            let size = area?.size ?? nativeView.bounds.size
            let capture: (@escaping @MainActor (Data?) -> Void) -> Void = { done in
                if let area {
                    self.enginePage.capture(area: area, completion: done)
                } else {
                    self.enginePage.capture(completion: done)
                }
            }
            capture { data in
                let picture = data.flatMap(NSImage.init(data:))
                picture?.size = size
                completion(picture)
            }
            return
        }
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = false
        if let area { configuration.rect = area }
        if let width, width > 0 { configuration.snapshotWidth = NSNumber(value: Double(width)) }
        webKitView.takeSnapshot(with: configuration) { image, _ in MainActor.assumeIsolated { completion(image) } }
    }

    /// Runs `completion` once the page has drawn what it was last laid out for. An engine that can't tell runs it now.
    func whenDrawn(_ completion: @escaping @MainActor () -> Void) {
        guard let webKitView else { return completion() }
        webKitView.callAsyncJavaScript(
            "await new Promise(drawn => requestAnimationFrame(() => setTimeout(drawn)))", in: nil, in: .defaultClient
        ) { _ in completion() }
    }

    /// Runs `script` in the agents' world of every document the page starts from now on. An engine that takes no such
    /// script leaves its caller to run it once a document is there.
    func runAtDocumentStart(_ script: String) {
        guard let webKitView, webKitAdapter?.ownsUserContentController == true else { return }
        webKitView.configuration.userContentController.addUserScript(
            WKUserScript(
                source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false,
                in: WebKitPageAgents.agentWorld))
    }

    /// Where the page's own content starts in its view.
    var contentOrigin: CGPoint {
        guard #available(macOS 26.0, *), let insets = webKitView?.obscuredContentInsets else { return .zero }
        return CGPoint(x: insets.left, y: insets.top)
    }

    var activeNavigation: WKNavigation? {
        get { webKitAdapter?.activeNavigation }
        set { webKitAdapter?.activeNavigation = newValue }
    }

    /// Supplemental history for link entries WebKit leaves out of its lists.
    var navigationHistory: BrowserPageNavigationHistory {
        get { webKitAdapter?.webKit.history ?? BrowserPageNavigationHistory() }
        set { webKitAdapter?.webKit.history = newValue }
    }

    var geolocationCoordinator: BrowserGeolocationCoordinator? { webKitAdapter?.geolocationCoordinator }

    func applyContentBlocking(
        policy: ContentBlockingPolicy,
        balancedRuleLists: [WKContentRuleList],
        activation: BrowserContentRuleListActivation = .onNextNavigation
    ) {
        let reloadsImmediately = activation == .immediately && pageEngine.currentURL != nil
        guard let webKitAdapter else {
            // Another engine asks the core about each request, and only has to
            // load the page again.
            if reloadsImmediately { performReload(.standard) }
            return
        }
        webKitAdapter.applyContentBlocking(
            policy: policy,
            balancedRuleLists: balancedRuleLists,
            reloadsImmediately: reloadsImmediately
        )
    }

    func updateUnderPageBackground() {
        webKitView?.underPageBackgroundColor =
            completedNavigationCount == 0 ? .clear : nil
    }

    /// Tells the core the page's current navigation failed with `error`,
    /// which `replacedDocument` when it came after the new document took the
    /// page's place. A navigation that became a download or was cancelled is
    /// no failure, and only ends.
    func recordNavigationFailure(
        _ error: any Error,
        replacedDocument: Bool,
        navigation: WKNavigation?
    ) {
        guard isCurrentNavigation(navigation), let reporter = webKitAdapter?.reporter else { return }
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

    /// Whether this page's own web view sent `scriptMessage`.
    ///
    /// A popup shares its opener's `WKUserContentController`, so the opener's
    /// user scripts run inside the popup's document and post to the opener's
    /// handlers. Without this check a popup's form would be read against the
    /// opener's top-level origin, and an accepted fill would be evaluated in the
    /// opener's web view against a frame belonging to the popup's.
    private func isOwnScriptMessage(_ scriptMessage: WKScriptMessage) -> Bool {
        scriptMessage.webView === webKitView
    }

    /// Reads what the credential bridge posted from this page's web view. A
    /// popup shares this page's controller, so its bridge posts here too: a
    /// message another page's web view sent goes to that page, whose own
    /// credential session reads it and fills its own frames.
    func receiveCredentialMessage(_ scriptMessage: WKScriptMessage) {
        guard let webView = webKitView else { return }
        if let source = scriptMessage.webView, source !== webView {
            webKitEnginePage?.binding?.page(showing: source)?.host?.receiveCredentialMessage(scriptMessage)
            return
        }
        credentialSession.receive(scriptMessage, in: webView)
    }

    /// Answers the cosmetic bridge of this page's web view, or hands a
    /// popup's message, which arrives through its opener's controller, to the
    /// popup's own page.
    func receiveCosmeticFilterMessage(_ scriptMessage: WKScriptMessage) {
        guard let webView = webKitView else { return }
        if let source = scriptMessage.webView, source !== webView {
            webKitEnginePage?.binding?.page(showing: source)?.host?
                .receiveCosmeticFilterMessage(scriptMessage)
            return
        }
        let session =
            cosmeticFilters
            ?? BrowserCosmeticFilterSession(
                webView: webView, core: downloadCenter.core, spaceID: spaceID, picker: elementPicker)
        cosmeticFilters = session
        session.receive(scriptMessage)
    }

    private static let noteWorld = WKContentWorld.ohm
    private static let noteInstalled = NSHashTable<WKUserContentController>.weakObjects()
    private static let noteUserScript = WKUserScript(
        source: noteScript.source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: noteWorld)

    /// Installs the note bridge in every main document `controller` serves. A popup shares its opener's controller, so
    /// each message goes to the page that owns the web view it came from.
    static func installNoteBridge(in controller: WKUserContentController) {
        guard !noteInstalled.contains(controller) else { return }
        noteInstalled.add(controller)
        controller.add(
            BrowserScriptMessageProxy { message in
                guard message.frameInfo.isMainFrame, let webView = message.webView as? BrowserDesktopWebView else {
                    return
                }
                (webView.menuHost as? BrowserPage)?.receiveNoteMessage(message.body) { [weak webView] body, arguments in
                    try await webView?.callAsyncJavaScript(
                        body, arguments: arguments, in: message.frameInfo, contentWorld: noteWorld)
                }
            },
            contentWorld: noteWorld, name: noteScript.handlerName)
        controller.addUserScript(noteUserScript)
    }

    /// Records the link the person just right-clicked, moments before WebKit
    /// hands AppKit the menu that right-click opens.
    func receiveLinkContextMessage(_ scriptMessage: WKScriptMessage) {
        guard isOwnScriptMessage(scriptMessage),
            scriptMessage.name
                == BrowserLinkContextContentBridge.messageHandlerName
        else { return }
        if scriptMessage.frameInfo.isMainFrame,
            let activation = BrowserDownloadSourceCapture(
                messageBody: scriptMessage.body
            )
        {
            downloadSourceStore.record(activation)
            return
        }
        linkContextCapture.record(
            body: scriptMessage.body,
            documentURL: scriptMessage.frameInfo.request.url,
            isMainFrame: scriptMessage.frameInfo.isMainFrame
        )
    }
}

// MARK: - WebKit hosting

extension BrowserPage: WebKitPageHosting {
    /// The page shows itself heading to `url`, which only an app-initiated
    /// load may reach when it is a local file.
    func prepareToLoad(_ url: URL) {
        if url.isFileURL, let webKitView, webKitAdapter?.ownsUserContentController == true {
            Self.installNoteBridge(in: webKitView.configuration.userContentController)
        }
        appInitiatedURL = url
        prepareForNavigation(to: url)
    }

    func mediaActivityMayHaveChanged() {
        refreshMediaActivity()
    }

    func historyMayHaveChanged() {
        navigationReporter?.reportHistoryAgain()
    }
}
