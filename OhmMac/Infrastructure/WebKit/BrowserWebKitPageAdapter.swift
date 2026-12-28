import AppKit
import Foundation
import OhmPageProbe
import WebKit

/// The desktop WebKit adapter for one page: the `BrowserDesktopWebView`, its
/// delegates and user content controller bridges, and the page controllers
/// built on the web view. The page's WebKit delegate conformances read their
/// per-page WebKit state from here.
@MainActor
final class BrowserWebKitPageAdapter: BrowserPageEngineAdapter {
    // MARK: - Variables

    /// What WebKit's binding built for the page, which this adapter keeps
    /// while the page lives.
    let webKitPage: WebKitEnginePage
    let webKit: BrowserWebKitPageEngine
    let webView: BrowserDesktopWebView
    var engine: any BrowserPageEngine { webKit }
    let enginePage: EnginePage

    /// False when this page shares the opener's `WKUserContentController`, which
    /// every popup does: WebKit copies the opener's configuration and the copy
    /// keeps the same controller. Installing the same script message handler
    /// twice on it throws, and removing one would strip it from the opener.
    let ownsUserContentController: Bool
    var activeNavigation: WKNavigation?
    /// Tells the core what the page shows and what its navigations and icon
    /// do, once the page is attached.
    private(set) var reporter: EnginePageReporter?
    /// The document's address as WebKit last published it.
    private var documentURL: URL?
    private var lastObservedTitle: String?
    let contentRuleSession: BrowserPageContentRuleSession
    var geolocationCoordinator: BrowserGeolocationCoordinator?
    private let geolocationService: any BrowserGeolocationServicing
    private let recoverGeolocationSystemAuthorization: BrowserGeolocationCoordinator.RecoverSystemAuthorization?
    private weak var page: BrowserPage?
    private var observations: [NSKeyValueObservation] = []
    private var monitorsUserActivity = false
    /// Names the document the hosted notification bridge answers; a new one
    /// begins with each navigation.
    var hostedNotificationDocumentIdentifier = UUID().uuidString

    /// Ohm's own Picture in Picture, which reports the page's media again
    /// whenever it starts or stops keeping the page's video on screen.
    private(set) lazy var pictureInPicture: (any BrowserPagePictureInPictureController)? = {
        let controller = BrowserPictureInPicturePageController(webView: webView)
        controller.residencyProtectionChanged = { [weak self] in self?.reporter?.stateChanged() }
        return controller
    }()
    private(set) lazy var linkHover: BrowserLinkHoverController? = BrowserLinkHoverController(webView: webView)
    private(set) lazy var linkDrag: BrowserLinkDragController? = BrowserLinkDragController(
        webView: webView,
        context: { [weak self] in self?.page?.linkNavigationContext },
        dragsLinksToPeek: { [weak self] in self?.page?.corePage.linkPreferences?.dragsLinksToPeek == true },
        handle: { [weak self] event in self?.page?.handleLinkDrag(event) }
    )
    private(set) lazy var readerModeSession: BrowserReaderModeSession? = page.map {
        BrowserReaderModeSession(
            document: BrowserContentReaderModeDocument(webView: webView, translation: $0.translation))
    }
    private(set) lazy var faviconSession: BrowserFaviconSession? = page.map {
        BrowserFaviconSession(
            document: BrowserWebKitFaviconDocument(webView: webView, profileID: $0.profileID),
            policy: .delayedDocumentIcons,
            receive: { [weak self] data in
                self?.page?.receive(BrowserPageFaviconFetched(data: data, source: nil))
                self?.reporter?.foundIcon(data, at: self?.webView.url)
            }
        )
    }

    var isContentBlockingActive: Bool { contentRuleSession.isActive }
    var credentialEvaluator: BrowserCredentialSession.Evaluate? {
        BrowserCredentialSession.evaluator(in: webView)
    }
    var credentialMainFrameEvaluator: BrowserCredentialSession.EvaluateInMainFrame? {
        BrowserCredentialSession.mainFrameEvaluator(in: webView)
    }
    var translationDocument: BrowserTranslationDocument? { BrowserTranslationDocument(webView: webView) }

    // MARK: - Initializers

    /// The adapter over the page WebKit's binding built. `contentRuleList` is
    /// a rule list the page applies beside its Space's.
    init(
        page webKitPage: WebKitEnginePage,
        contentRuleList: WKContentRuleList? = nil,
        geolocationService: any BrowserGeolocationServicing = BrowserGeolocationSystemService(),
        recoverGeolocationSystemAuthorization: BrowserGeolocationCoordinator.RecoverSystemAuthorization? = nil
    ) {
        guard let webView = webKitPage.webView as? BrowserDesktopWebView else {
            preconditionFailure("WebKit's binding built a web view other than the desktop one.")
        }
        self.webKitPage = webKitPage
        enginePage = webKitPage.makeEnginePage()
        self.webView = webView
        webKit = webKitPage.engine
        contentRuleSession = BrowserPageContentRuleSession(
            ruleLists: webKitPage.contentRuleLists,
            additionalRuleList: contentRuleList,
            blocksSite: webKitPage.blocksSite
        )
        ownsUserContentController = webKitPage.ownsUserContentController
        self.geolocationService = geolocationService
        self.recoverGeolocationSystemAuthorization = recoverGeolocationSystemAuthorization
    }

    // MARK: - Actions - Lifecycle

    func makeMediaSessionCoordinator(
        for page: BrowserPage,
        store: BrowserMediaSessionStore
    ) -> BrowserMediaSessionPageCoordinator? {
        if ownsUserContentController {
            _ = BrowserMediaSessionContentBridge.install(
                in: webView.configuration.userContentController
            ) { [weak page] message in
                page?.receiveMediaSessionMessage(message)
            }
        }
        return BrowserMediaSessionPageCoordinator(
            webView: webView, endpoint: page, store: store,
            owner: page.mediaSessionOwner, fallbackTitle: page.mediaSessionFallbackTitle)
    }

    func attach(to page: BrowserPage, allowsCredentialAccess: Bool) {
        self.page = page
        reporter = EnginePageReporter(
            page: page.corePage,
            snapshot: { [weak self] pendingURL in
                self?.snapshot(pendingURL: pendingURL)
                    ?? PageSnapshot(
                        url: nil, pendingURL: pendingURL, title: "", isLoading: false, security: .unknown,
                        media: [])
            },
            history: { [weak self] in self?.webKit.reportedHistory })
        webView.menuHost = page
        webView.linkHover = linkHover
        webView.linkDrag = linkDrag
        webView.isInspectable = true
        webView.navigationDelegate = page
        webView.uiDelegate = page
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.allowsLinkPreview = true
        observeWebViewState()
        let controller = webView.configuration.userContentController
        if ownsUserContentController {
            controller.addUserScript(
                WKUserScript(
                    source: ProbeScript.stealthMainWorldScript(channelNonce: page.webAuthnRelayNonce),
                    injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        }
        if allowsCredentialAccess, ownsUserContentController {
            _ = BrowserCredentialContentBridge.install(in: controller) { [weak page] message in
                page?.receiveCredentialMessage(message)
            }
            _ = BrowserPage.installPasskeyBridge(in: controller, channelNonce: page.webAuthnRelayNonce) {
                [weak page] message in
                page?.receiveWebAuthnScriptMessage(message)
            }
        }
        // Private and isolated launches split exactly like a standard one, and
        // the bridge reports a destination rather than storing anything, so the
        // only gate is the shared-controller one every bridge has: a popup runs
        // its opener's scripts against its opener's handlers.
        if ownsUserContentController {
            _ = BrowserChallengeContentBridge.install(in: controller) { [weak page] message in
                page?.receiveChallengeMessage(message)
            }
            BrowserLinkHoverContentBridge.install(in: controller)
            BrowserLinkDragContentBridge.install(in: controller)
            BrowserFirstPaintContentBridge.install(in: controller)
            _ = BrowserLinkContextContentBridge.install(in: controller) { [weak page] message in
                page?.receiveLinkContextMessage(message)
            }
            _ = BrowserBlockedPopupContentBridge.install(in: controller) { [weak page] message in
                page?.receiveBlockedPopupMessage(message)
            }
            _ = BrowserCosmeticFilterContentBridge.install(in: controller) {
                [weak page] message in
                page?.receiveCosmeticFilterMessage(message)
            }
        }
        let dialogPresenter = page.dialogPresenter
        geolocationCoordinator = BrowserGeolocationCoordinator(
            webView: webView,
            permissionCenter: page.permissionCenter,
            service: geolocationService,
            spaceID: page.spaceID,
            askSite: { [webKitPage] origin, topLevelOrigin in
                await webKitPage.ask(
                    PermissionQuestion(permission: .location, origin: origin, topLevelOrigin: topLevelOrigin))
            },
            recoverSystemAuthorization:
                recoverGeolocationSystemAuthorization
                ?? { await dialogPresenter.recoverGeolocationSystemAuthorization() }
        )
        if ownsUserContentController {
            _ = BrowserGeolocationContentBridge.install(in: controller) { [weak page] message in
                page?.receiveGeolocationMessage(message)
            }
        }
        if page.hostedNotificationCenter != nil, ownsUserContentController {
            _ = BrowserHostedWebNotificationContentBridge.install(
                in: controller
            ) { [weak page] message in
                page?.receiveHostedWebNotificationMessage(message)
            }
        }
        // Last, so a page the core brings back restores into a page that
        // hears its navigations.
        webKitPage.attach(page)
    }

    var leavesViewBehind: Bool { true }

    /// The web view draws until WebKit closes its page, which waits for the
    /// picture.
    func leaveView(in cover: BrowserPageEngineCover) {
        cover.hold(webView)
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = false
        webView.pauseAllMediaPlayback()
        webKit.finalPicture = Task { [webView, weak cover] in
            // A page too busy to draw a picture closes without one.
            let picture: NSImage? = await Duration.seconds(1).awaitAnswer { finish in
                webView.takeSnapshot(with: configuration) { picture, _ in finish(picture) }
            }
            if let picture { cover?.show(picture) }
        }
    }

    func detach(from page: BrowserPage) {
        webKitPage.binding?.enginePages.agents.leave(webKitPage)
        enginePage.close()
        webView.linkHover = nil
        webView.linkDrag = nil
        webView.stopLoading()
        if !(webView.superview is BrowserPageEngineCover) { webView.removeFromSuperview() }
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.menuHost = nil
        // WebKit's page closes too, once the core has kept its history.
        webKit.retire()
        for observation in observations { observation.invalidate() }
        observations.removeAll()
        activeNavigation = nil
        documentURL = nil
        lastObservedTitle = nil
        page.removeGeolocationRequests()
        geolocationCoordinator = nil
        reporter = nil
        self.page = nil
    }

    // MARK: - Actions - Page services

    func install(_ focusRestoration: BrowserWebFocusRestorationController) {
        webView.focusRestoration = focusRestoration
    }

    func monitorUserActivity(for page: BrowserPage) {
        guard ownsUserContentController, !monitorsUserActivity else { return }
        monitorsUserActivity = true
        _ = BrowserUserActivityBridge.install(
            in: webView.configuration.userContentController
        ) { [weak page] in
            page?.receive(BrowserPageInteracted())
        }
    }

    func styleVisitedLinks(history: [HistoryEntryState]) async {
        await BrowserVisitedLinkStyler.apply(history: history, to: webView)
    }

    /// WebKit geolocation observes the permission centre itself; the hosted
    /// notification bridge is told so the document sees the new permission.
    func sitePermissionDidChange(_ permission: SitePermission, on page: BrowserPage) {
        guard permission == .notifications else { return }
        page.refreshHostedWebNotificationPermission()
    }

    /// A private WebKit page is private through its website data store.
    func setPrivateBrowsing(_ isPrivate: Bool) {}

    func applyContentBlocking(
        policy: ContentBlockingPolicy,
        balancedRuleLists: [WKContentRuleList],
        reloadsImmediately: Bool
    ) {
        contentRuleSession.apply(
            policy: policy,
            balancedRuleLists: balancedRuleLists,
            to: webView,
            reloadsImmediately: reloadsImmediately
        )
    }

    // MARK: - Actions - Observation

    private func observeWebViewState() {
        observations.reserveCapacity(10)
        observations.append(
            webView.observe(\.url, options: [.initial, .new]) { [weak self] _, _ in
                // Keep URL updates synchronous on the main actor so documentURL
                // leads canGoBack, canGoForward, and isLoading notifications.
                if Thread.isMainThread {
                    MainActor.assumeIsolated { self?.handleURLChange() }
                } else {
                    Task { @MainActor [weak self] in self?.handleURLChange() }
                }
            }
        )
        observations.append(
            webView.observe(\.title, options: [.initial, .new]) { [weak self] webView, _ in
                let title = webView.title
                MainActor.assumeIsolated {
                    guard let self, title != self.lastObservedTitle else { return }
                    self.lastObservedTitle = title
                    self.page?.receive(BrowserPageTitleChanged())
                    self.reporter?.titleChanged()
                }
            }
        )
        observations.append(
            webView.observe(\.estimatedProgress, options: [.initial, .new]) { [weak self] webView, _ in
                let value = webView.estimatedProgress
                MainActor.assumeIsolated { self?.page?.receive(BrowserPageProgressChanged(progress: value)) }
            }
        )
        observations.append(
            webView.observe(\.isLoading, options: [.initial, .new]) { [weak self] webView, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.page?.receive(BrowserPageHistoryChanged())
                    self.page?.refreshMediaActivity()
                    if !webView.isLoading, webView.url != nil {
                        self.page?.topColor.settled()
                    }
                }
            }
        )
        observations.append(
            webView.observe(\.hasOnlySecureContent, options: [.initial, .new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.reporter?.stateChanged() }
            }
        )
        observations.append(
            webView.observe(\.serverTrust, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.reporter?.stateChanged() }
            }
        )
        observations.append(
            webView.observe(\.cameraCaptureState, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.page?.refreshMediaActivity() }
            }
        )
        observations.append(
            webView.observe(\.microphoneCaptureState, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.page?.refreshMediaActivity() }
            }
        )
        observations.append(
            webView.observe(\.themeColor, options: [.initial, .new]) { [weak self] webView, _ in
                let value = webView.themeColor
                MainActor.assumeIsolated {
                    self?.page?.receive(BrowserPageThemeColorChanged(color: value))
                    self?.reporter?.themeChanged(self?.page?.siteThemeIconAccent)
                }
            }
        )
        observations.append(
            webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.page?.receive(BrowserPageHistoryChanged()) }
            }
        )
        observations.append(
            webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.page?.receive(BrowserPageHistoryChanged()) }
            }
        )
    }

    private func handleURLChange() {
        let previous = documentURL
        let current = webView.url
        documentURL = current
        page?.receive(BrowserPageURLChanged(previous: previous, current: current))
        reporter?.stateChanged()
        reportMoveWithinDocument()
        if !webView.isLoading, current != nil {
            page?.topColor.settled()
        }
    }

    /// WebKit tells its delegate nothing about a move within the document,
    /// such as `history.pushState` or a fragment. The address changing while
    /// nothing loads, neither a request Ohm made nor a navigation WebKit
    /// started, is that move.
    private func reportMoveWithinDocument() {
        guard activeNavigation == nil, !webView.isLoading, let url = webView.url else { return }
        reporter?.movedWithinDocument(to: url)
    }

    /// What WebKit shows for the page now: the document and its title,
    /// whether it loads, what it knows of the connection from its
    /// secure-content flag and the trust it kept, and the
    /// media WebKit last said it runs, with Picture in Picture while Ohm's
    /// own controller holds or is entering it, so memory pressure never
    /// unloads that video.
    private func snapshot(pendingURL: String?) -> PageSnapshot? {
        guard let page else { return nil }
        let overrides = page.serverTrustOverrides
        let profileID = page.profileID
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
            media: pictureInPicture?.protectsPageResidency == true
                ? webKit.knownMediaActivity.union(.pictureInPicture) : webKit.knownMediaActivity)
    }
}
