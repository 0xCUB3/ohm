import Observation
import SwiftUI
import UIKit
import WebKit

@Observable
@MainActor
final class MobileBrowserPage: NSObject, BrowserMediaSessionCommandEndpoint {
    // MARK: - Variables

    /// The core's page, which `release(keepingState:)` ends.
    @ObservationIgnored let corePage: CorePage
    private(set) var tabID: UUID
    let spaceID: UUID
    let profileID: UUID
    /// What WebKit's binding built for the page, which it keeps while it
    /// lives.
    @ObservationIgnored let webKitPage: WebKitEnginePage
    /// The page's direct path to WebKit: going back, reloading, zooming,
    /// finding text and keeping its history.
    @ObservationIgnored let enginePage: EnginePage
    let webView: WKWebView
    var webKitView: WKWebView? { webView }
    // iOS composes one engine. Naming its type here keeps the page port in
    // play everywhere it is used while removing the force-cast the history
    // accessor needed to reach a WebKit-only service.
    @ObservationIgnored let pageEngine: BrowserWebKitPageEngine

    /// The store that owns this page. Weak because the store owns the page.
    weak var host: MobileBrowserPageStore?

    /// True when web content opened this page through `window.open()`. WebKit
    /// drives such a page's history, so it neither restores nor archives any.
    var wasOpenedAsPopup = false

    /// True from adoption until WebKit starts the popup's own navigation. WebKit
    /// drives an adopted popup, so nothing else may load it in that window —
    /// loading it here is what breaks `window.opener` and `document.write`.
    var isAwaitingPopupNavigation = false

    /// What the page shows as the core holds it: its address, title,
    /// loading, history, security, failure and media. Presentation that
    /// changes constantly, such as progress, find and zoom, stays here.
    var live: PageLiveStateModel { corePage.live }
    private(set) var estimatedProgress = 0.0
    private(set) var faviconData: Data?
    private(set) var themeColor: UIColor?
    /// The color WebKit draws behind the page, kept as it changes so the
    /// chrome around the page can take it up.
    private(set) var underPageColor: UIColor?
    /// Documents the page committed and finished, which reveal its surface.
    var committedNavigationCount = 0
    /// Whether the top-level navigation under way follows a link the person
    /// tapped, which downloads a file instead of showing it.
    @ObservationIgnored var mainFrameFollowsLinkTap = false
    private(set) var completedNavigationCount = 0
    var blockedPopupState = BrowserBlockedPopupPageState()
    var pendingServerTrustIdentity: BrowserServerTrustIdentity?
    /// The document's address as WebKit last published it.
    @ObservationIgnored private var documentURL: URL?
    var navigationHistory: BrowserPageNavigationHistory {
        get { pageEngine.history }
        set { pageEngine.history = newValue }
    }
    var pageZoom: CGFloat { zoomSession.factor }
    /// The page's zoom: its site's in the page's profile, or the default.
    let zoomSession: BrowserPageZoomSession
    let translation = BrowserPageTranslation()
    /// The document whole-page translation rewrites.
    var translationDocument: BrowserTranslationDocument? { BrowserTranslationDocument(webView: webView) }
    var readerModeState: BrowserReaderModeState { readerModeSession.state }

    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private let pullToRefreshControl = UIRefreshControl()
    @ObservationIgnored let linkDestinationHost: BrowserLinkDestinationHost
    @ObservationIgnored let downloadCenter: BrowserDownloadCenter
    let sitePermissionRequests = BrowserPagePermissionController()
    /// Carries Ohm's site permission decisions to the page as they change.
    @ObservationIgnored lazy var sitePermissionSession: BrowserPageSitePermissionSession = {
        let session = BrowserPageSitePermissionSession(
            page: enginePage, permissionCenter: permissionCenter, spaceID: spaceID)
        session.siteURL = { [weak self] in self?.pageEngine.currentURL ?? self?.live.documentURL }
        session.siteDecisionDidChange = { [weak self] permission in
            if permission == .popups { self?.synchronizePopupPermission() }
        }
        return session
    }()
    @ObservationIgnored let permissionCenter: BrowserSitePermissionCenter
    @ObservationIgnored let serverTrustOverrides: BrowserServerTrustOverrideStore
    @ObservationIgnored let navigationDecider: BrowserNavigationDecider
    @ObservationIgnored let popupCoordinator: BrowserPopupCoordinator
    @ObservationIgnored let externalSchemeCoordinator: BrowserExternalSchemeCoordinator
    /// The URL Ohm asked this page to load, as opposed to one web content
    /// asked for. Only an app-initiated load may reach a `file:` URL.
    @ObservationIgnored var appInitiatedURL: URL?
    @ObservationIgnored var contextMenuPreviewCommit: (() -> Void)?
    @ObservationIgnored var navigationContext: BrowserPageNavigationContext?
    @ObservationIgnored var activeNavigation: WKNavigation?
    @ObservationIgnored let spaceName: String
    @ObservationIgnored private(set) lazy var find = MobilePageFind(webView: webView)
    @ObservationIgnored lazy var readerModeSession = BrowserReaderModeSession(
        document: BrowserContentReaderModeDocument(webView: webView, translation: translation)
    )
    @ObservationIgnored lazy var faviconSession = BrowserFaviconSession(
        document: BrowserWebKitFaviconDocument(webView: webView, profileID: profileID),
        policy: .immediate,
        receive: { [weak self] data in
            self?.faviconData = data
            self?.reporter.foundIcon(data, at: self?.webView.url)
        }
    )
    /// Tells the core what the page shows and what its navigations and icon do.
    @ObservationIgnored lazy var reporter = EnginePageReporter(
        page: corePage,
        snapshot: { [weak self] pendingURL in
            self?.snapshot(pendingURL: pendingURL)
                ?? PageSnapshot(
                    url: nil, pendingURL: pendingURL, title: "", isLoading: false, security: .unknown,
                    media: [])
        },
        history: { [weak self] in self?.pageEngine.reportedHistory })
    /// The reporter that tells the core what the page's engine shows.
    var navigationReporter: EnginePageReporter? { reporter }
    @ObservationIgnored let credentialSession: BrowserCredentialSession
    var credentialState: BrowserCredentialPageState<BrowserCredentialSession.FillTarget> {
        credentialSession.state
    }
    var credentialEvaluator: BrowserCredentialSession.Evaluate? {
        BrowserCredentialSession.evaluator(in: webView)
    }
    var credentialMainFrameEvaluator: BrowserCredentialSession.EvaluateInMainFrame? {
        BrowserCredentialSession.mainFrameEvaluator(in: webView)
    }
    /// WebKit presses from a script as the person's own press would.
    var pressesThroughEngine: Bool { false }
    func press(at point: CGPoint) async -> Bool { false }
    /// Offers the Space's logins in the page's sign-in fields, on a page that
    /// may use passwords.
    @ObservationIgnored private(set) lazy var autofill = MobilePageAutofill(page: self)
    @ObservationIgnored var isWebAuthnRequestInFlight = false
    /// The document whose unanswered passkey request was explained.
    @ObservationIgnored var explainedPasskeyDocument: Int?
    /// Answers the page's cosmetic bridge, once it first posts.
    @ObservationIgnored var cosmeticFilters: BrowserCosmeticFilterSession?
    /// The element picker the page's bar shows while the person picks
    /// something to block.
    @ObservationIgnored let elementPicker = BrowserElementPicker()
    @ObservationIgnored private(set) lazy var blockedRequests = BrowserBlockedRequests(page: corePage)
    /// Runs the content filter's scriptlets in the page's documents.
    @ObservationIgnored private(set) lazy var scriptlets = BrowserPageScriptletSession(
        core: downloadCenter.core, spaceID: spaceID)
    @ObservationIgnored let linkPeekPressCoordinator = MobileLinkPeekPressCoordinator()
    @ObservationIgnored var downloadSourceStore = BrowserDownloadSourceStore()
    /// The bridges this page installed, by the name and world each answers in.
    @ObservationIgnored private var bridges: [(name: String, world: WKContentWorld)] = []
    @ObservationIgnored var mediaSessionCoordinator: BrowserMediaSessionPageCoordinator?
    @ObservationIgnored var geolocationCoordinator: BrowserGeolocationCoordinator?
    /// The system's consent the page asks before it sends the person's Allow
    /// to the core. The page shows no web notifications.
    @ObservationIgnored lazy var systemConsent: any BrowserSystemConsenting = BrowserSystemConsent(
        location: { [weak self] in await self?.geolocationCoordinator?.systemAuthorizes() ?? false },
        notifications: { false })
    @ObservationIgnored private var userActivityHandler: (() -> Void)?
    @ObservationIgnored let httpAuthenticationSession: BrowserHTTPAuthenticationSession
    @ObservationIgnored private let contentRuleSession: BrowserPageContentRuleSession

    /// False when this page shares the opener's `WKUserContentController`, which
    /// every popup does. Installing the same script message handler twice on it
    /// throws, and removing one would strip it from the opener.
    @ObservationIgnored private let ownsUserContentController: Bool

    // MARK: - Initializers

    /// The page hosting what WebKit's binding built as `webKitPage`, for
    /// `tab` in `space`.
    init(
        corePage: CorePage,
        webKitPage: WebKitEnginePage,
        tab: BrowserPageTab,
        space: SpaceModel,
        downloadCenter: BrowserDownloadCenter = BrowserDownloadCenter(),
        permissionCenter: BrowserSitePermissionCenter = BrowserSitePermissionCenter(),
        serverTrustOverrides: BrowserServerTrustOverrideStore = BrowserServerTrustOverrideStore(),
        mediaSessionStore: BrowserMediaSessionStore? = nil,
        allowsCredentialAccess: Bool = true,
        isCredentialAccessEnabled: Bool = true,
        defaultPageZoom: CGFloat = BrowserDefaultPageZoomStore.defaultLevel,
        loadsInitialURL: Bool = true,
        loadHTTPAuthenticationCredential:
            @escaping BrowserHTTPAuthenticationSession.LoadCredential = { _ in nil },
        saveHTTPAuthenticationCredential:
            @escaping BrowserHTTPAuthenticationSession.SaveCredential = { _ in },
        linkDestinationHost: BrowserLinkDestinationHost = .unavailable
    ) {
        self.corePage = corePage
        tabID = tab.id
        spaceID = space.id
        profileID = space.profileID
        faviconData = tab.displayFaviconData
        self.downloadCenter = downloadCenter
        self.permissionCenter = permissionCenter
        self.serverTrustOverrides = serverTrustOverrides
        self.linkDestinationHost = linkDestinationHost
        contentRuleSession = BrowserPageContentRuleSession(
            ruleLists: webKitPage.contentRuleLists,
            additionalRuleList: nil,
            blocksSite: webKitPage.blocksSite
        )
        spaceName = space.settings.name
        navigationContext = BrowserPageNavigationContext(
            tab: tab.state,
            spaceID: space.id,
            profileID: space.profileID
        )
        navigationDecider = BrowserNavigationDecider()
        // Built before the popup coordinator so a popup whose destination belongs
        // to another application can be routed into the same consent path an
        // ordinary external-scheme navigation takes.
        let externalSchemeCoordinator = BrowserExternalSchemeCoordinator(
            spaceID: space.id,
            spaceName: space.settings.name,
            permissionCenter: permissionCenter,
            prompt: { origin, destinationURL, requestedSpaceName in
                await MobileBrowserDialogPresenter.presentExternalApplicationPermission(
                    origin: origin,
                    destinationURL: destinationURL,
                    spaceName: requestedSpaceName
                )
            },
            opensExternalURL: { UIApplication.shared.open($0) }
        )
        self.externalSchemeCoordinator = externalSchemeCoordinator
        popupCoordinator = BrowserPopupCoordinator(
            handOffExternalScheme: { destinationURL, trigger, origin in
                externalSchemeCoordinator.handOff(
                    destinationURL: destinationURL,
                    trigger: trigger,
                    origin: origin
                )
            }
        )
        zoomSession = BrowserPageZoomSession(
            page: corePage, profileID: space.profileID, defaultZoom: defaultPageZoom, url: tab.url)
        let httpAuthenticationSession = BrowserHTTPAuthenticationSession(
            spaceID: space.id,
            allowsCredentialSaving: allowsCredentialAccess
                && isCredentialAccessEnabled,
            loadCredential: loadHTTPAuthenticationCredential,
            saveCredential: saveHTTPAuthenticationCredential
        )
        self.httpAuthenticationSession = httpAuthenticationSession
        credentialSession = BrowserCredentialSession(
            spaceID: space.id,
            core: downloadCenter.core,
            supportsAccess: allowsCredentialAccess,
            isEnabled: isCredentialAccessEnabled,
            httpAuthentication: httpAuthenticationSession
        )

        // A popup's configuration is the one WebKit derived from its opener's,
        // which shares the opener's user content controller, so its scripts,
        // rule lists, and message handlers are already installed: adding them
        // again throws.
        ownsUserContentController = webKitPage.ownsUserContentController
        self.webKitPage = webKitPage
        enginePage = webKitPage.makeEnginePage()
        webView = webKitPage.webView
        pageEngine = webKitPage.engine

        super.init()
        zoomSession.apply = { [weak self] zoom in self?.enginePage.zoom(to: zoom) }
        if pageZoom != BrowserDefaultPageZoomStore.defaultLevel {
            webView.pageScale = pageZoom
        }
        #if DEBUG
            // iOS ships no developer tooling of its own, so an inspectable
            // release web view would be attack surface and nothing else: any
            // trusted Mac could attach a Web Inspector to a session.
            webView.isInspectable = true
        #endif
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = true
        if let mediaSessionStore {
            let coordinator = BrowserMediaSessionPageCoordinator(
                webView: webView,
                endpoint: self,
                store: mediaSessionStore,
                owner: { [weak self] in
                    guard let self else { return nil }
                    return BrowserTabRuntimeAssignment(
                        tabID: tabID,
                        spaceID: spaceID,
                        profileID: profileID
                    )
                },
                fallbackTitle: { [weak self] in
                    guard let self else { return nil }
                    return self.navigationContext?.mediaSessionOwnerTitle(
                        observedPageTitle: self.live.title
                    ) ?? BrowserShownTitle.resolve(self.live.title)
                }
            )
            mediaSessionCoordinator = coordinator
        }
        geolocationCoordinator = BrowserGeolocationCoordinator(
            webView: webView,
            permissionCenter: permissionCenter,
            service: BrowserGeolocationSystemService(),
            spaceID: space.id,
            askSite: { [webKitPage] origin, topLevelOrigin in
                await webKitPage.ask(
                    PermissionQuestion(permission: .location, origin: origin, topLevelOrigin: topLevelOrigin))
            },
            recoverSystemAuthorization: {
                await MobileBrowserDialogPresenter.recoverGeolocationSystemAuthorization()
            }
        )
        installObservations()
        if allowsCredentialAccess { autofill.start() }
        installBridges(allowsCredentialAccess: allowsCredentialAccess)
        pullToRefreshControl.addTarget(
            self,
            action: #selector(refreshFromPull),
            for: .valueChanged
        )
        webView.scrollView.refreshControl = pullToRefreshControl
        // Observe permission changes from the start, not from the first grant.
        _ = sitePermissionSession

        // Last, so a page the core brings back restores into a page that
        // hears its navigations.
        webKitPage.attach(self)
        if loadsInitialURL, webView.url == nil, let url = tab.url {
            load(url)
        }
    }

    // MARK: - Actions - Bridges

    /// Installs what the page's scripts post to. A popup posts to its
    /// opener's, whose controller it shares.
    private func installBridges(allowsCredentialAccess: Bool) {
        guard ownsUserContentController else { return }
        let controller = webView.configuration.userContentController
        _ = MobileLinkActivationContentBridge.install(in: controller) { [weak self] in
            self?.receiveLinkActivationMessage($0)
        }
        _ = BrowserBlockedPopupContentBridge.install(in: controller) { [weak self] in
            self?.receiveBlockedPopupMessage($0)
        }
        _ = BrowserGeolocationContentBridge.install(in: controller) { [weak self] in
            self?.receiveGeolocationMessage($0)
        }
        _ = BrowserCosmeticFilterContentBridge.install(in: controller) { [weak self] in
            self?.receiveCosmeticFilterMessage($0)
        }
        bridges = [
            (MobileLinkActivationContentBridge.messageHandlerName, MobileLinkActivationContentBridge.contentWorld),
            (BrowserBlockedPopupContentBridge.messageHandlerName, BrowserBlockedPopupContentBridge.contentWorld),
            (BrowserGeolocationContentBridge.messageHandlerName, BrowserGeolocationContentBridge.contentWorld),
            (BrowserCosmeticFilterContentBridge.messageHandlerName, BrowserCosmeticFilterContentBridge.contentWorld),
        ]
        if mediaSessionCoordinator != nil {
            _ = BrowserMediaSessionContentBridge.install(in: controller) { [weak self] in
                self?.receiveMediaSessionMessage($0)
            }
            bridges.append(
                (BrowserMediaSessionContentBridge.messageHandlerName, BrowserMediaSessionContentBridge.contentWorld))
        }
        if allowsCredentialAccess {
            _ = BrowserCredentialContentBridge.install(in: controller) { [weak self] in
                self?.receiveCredentialMessage($0)
            }
            bridges.append(
                (BrowserCredentialContentBridge.messageHandlerName, BrowserCredentialContentBridge.contentWorld))
            if !Self.systemAnswersPasskeys() {
                _ = Self.installPasskeyBridge(in: controller) { [weak self] in self?.receiveWebAuthnScriptMessage($0) }
                bridges.append((Self.passkeyMessageHandlerName, .page))
            }
        }
    }

    // MARK: - Actions - Navigation

    /// Loads `request` in the page as the app's own load, which only the app
    /// may make: the core's `LoadPage`, or a request web content made that
    /// the app replays. An address the person asked for goes through the
    /// core's `Navigate`, never here.
    func load(_ request: URLRequest) {
        if let url = request.url {
            prepareToLoad(url)
        } else {
            appInitiatedURL = nil
            prepareForNavigation(to: nil)
        }
        pageEngine.load(request)
    }

    /// The page shows itself heading to `url`, which only an app-initiated
    /// load may reach when it is a local file.
    func prepareToLoad(_ url: URL) {
        appInitiatedURL = url
        prepareForNavigation(to: url)
    }

    func mediaActivityMayHaveChanged() {
        refreshMediaActivity()
    }

    func historyMayHaveChanged() {
        reporter.reportHistoryAgain()
    }

    /// The page WebKit's binding built for this page, which hosts every page
    /// on iPhone and iPad.
    var webKitEnginePage: WebKitEnginePage? { webKitPage }
    var contentRules: BrowserPageContentRuleSession? { contentRuleSession }

    func routeModifiedLink(_ request: URLRequest, selecting: Bool) {
        guard let url = request.url, let host,
            let registration = host.browser.openModifiedLink(
                url, in: linkNavigationContext?.spaceID ?? spaceID, selecting: selecting)
        else { return }
        host.loadOpenedLink(registration, request: request, selecting: selecting, opener: corePage.id)
    }

    /// WebKit's own opaque per-view session state: the back/forward list and the
    /// scroll position of every entry in it.
    ///
    /// Nil until a document has committed. A web view that never loaded still
    /// answers `interactionState` with an empty session, and archiving that would
    /// replace a real state with one that restores nothing.
    var interactionState: Data? {
        enginePage.savedHistory()
    }

    /// Restores a previously archived `interactionState` instead of starting `url`
    /// afresh, and reports whether WebKit took it.
    ///
    /// WebKit performs the navigation itself once the state is installed, so this
    /// replaces `load(_:)` rather than preceding it. Invalid state is discarded
    /// silently by WebKit — no exception, nothing loaded — which is exactly the
    /// signal used here: a web view left without a current back/forward item did
    /// not restore, and the caller falls back to an ordinary load.
    @discardableResult
    func restoreInteractionState(_ state: Data, expecting url: URL) -> Bool {
        // WebKit owns an adopted popup's first navigation, and an adopted popup
        // has no archived state of its own to restore in the first place.
        guard !isAwaitingPopupNavigation, !wasOpenedAsPopup else { return false }
        appInitiatedURL = url
        prepareForNavigation(to: url)
        guard enginePage.restoreHistory(state, expecting: url) else {
            reporter.interrupted()
            return false
        }
        return true
    }

    func monitorUserActivity(_ handler: @escaping () -> Void) {
        userActivityHandler = handler
        let name = BrowserUserActivityBridge.messageHandlerName
        guard ownsUserContentController, !bridges.contains(where: { $0.name == name }) else { return }
        _ = BrowserUserActivityBridge.install(in: webView.configuration.userContentController) { [weak self] in
            self?.userActivityHandler?()
        }
        bridges.append((name, BrowserUserActivityBridge.contentWorld))
    }

    func stopMonitoringUserActivity() {
        userActivityHandler = nil
    }

    func styleVisitedLinks(history: [HistoryEntryState]) async {
        await BrowserVisitedLinkStyler.apply(history: history, to: webView)
    }

    // MARK: - Actions - Lifecycle

    func adopt(tabID: UUID, tab: BrowserPageTab) {
        self.tabID = tabID
        updateNavigationContext(tab: tab)
    }

    /// Takes the tab's current context: its title, placement and icon.
    func updateNavigationContext(tab: BrowserPageTab) {
        let previousTitle = navigationContext?.title
        let shouldRefreshAutomaticIcon =
            tab.state.iconMode.followsPage
            && !tab.hasCurrentAutomaticFavicon
            && webView.url != nil
            && !webView.isLoading
        if faviconData != tab.displayFaviconData
            || navigationContext?.iconMode != tab.state.iconMode
            || navigationContext?.tabID != tab.id
        {
            faviconSession.invalidate()
            faviconData = tab.displayFaviconData
        }
        navigationContext = BrowserPageNavigationContext(
            tab: tab.state,
            spaceID: spaceID,
            profileID: profileID
        )
        if previousTitle != navigationContext?.title {
            mediaSessionCoordinator?.ownerTitleDidChange()
        }
        if shouldRefreshAutomaticIcon {
            refreshFavicon()
        }
    }

    /// Ends the page: every page ends here, whether its tab closed, it was
    /// unloaded, its Space went, or a transient request let it go. The web view
    /// comes down first, then the core hears the page is gone. `keepingState`
    /// says the owner kept what it needs to bring the page back.
    func release(keepingState: Bool) {
        tearDownWebView()
        corePage.release(keepingState: keepingState)
    }

    /// Ends a page the core unloaded under memory pressure: its web view comes
    /// down as on any release, but the core already closed what its engine
    /// held, so it hears nothing more.
    func unloaded() {
        tearDownWebView()
        corePage.unloaded()
    }

    private func tearDownWebView() {
        enginePage.close()
        faviconSession.stop()
        sitePermissionSession.resetMediaGrants()
        sitePermissionRequests.endPresentation()
        translation.reset()
        readerModeSession.invalidate()
        mediaSessionCoordinator?.prepareForRemoval()
        linkPeekPressCoordinator.end()
        webKitPage.resetAutomaticDownloads()
        autofill.hide()
        webView.stopLoading()
        webView.removeFromSuperview()
        // Whoever still holds the web view, the ended page loads and plays
        // nothing more.
        MobileEndedPageNavigationDelegate.takeOver(webView)
        webView.uiDelegate = nil
        for observation in observations {
            observation.invalidate()
        }
        observations.removeAll()
        removeGeolocationRequests()
        // Only its own: a popup installed none, and removing the ones its
        // opener's controller has would silence them for the opener too.
        for bridge in bridges {
            webView.configuration.userContentController.removeScriptMessageHandler(
                forName: bridge.name, contentWorld: bridge.world)
        }
        bridges = []
        mediaSessionCoordinator = nil
        geolocationCoordinator = nil
        userActivityHandler = nil
    }

    // MARK: - Actions - Content & display

    func reloadOrStop() {
        performReload(.standard)
    }

    func applyContentBlocking(
        policy: ContentBlockingPolicy,
        balancedRuleLists: [WKContentRuleList],
        activation: BrowserContentRuleListActivation = .onNextNavigation
    ) {
        contentRuleSession.apply(
            policy: policy,
            balancedRuleLists: balancedRuleLists,
            to: webView,
            reloadsImmediately: activation == .immediately && webView.url != nil
        )
    }

    // MARK: - Actions - Find & Reader Mode

    func presentFind() {
        find.present()
    }

    func refreshReaderModeAvailability() async {
        await readerModeSession.refreshAvailability()
    }

    func toggleReaderMode() {
        readerModeSession.toggle()
    }

    // MARK: - Actions - Printing

    func printPage() {
        guard webView.url != nil else { return }
        let controller = UIPrintInteractionController.shared
        let printInfo = UIPrintInfo(dictionary: nil)
        printInfo.outputType = .general
        printInfo.jobName = live.title.isEmpty ? live.documentURL?.host() ?? ProductIdentity.name : live.title
        controller.printInfo = printInfo
        controller.printFormatter = webView.viewPrintFormatter()

        Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, self.webView.window != nil else { return }
            if UIDevice.current.userInterfaceIdiom == .pad {
                controller.present(
                    from: CGRect(x: self.webView.bounds.maxX - 1, y: 1, width: 1, height: 1),
                    in: self.webView,
                    animated: true,
                    completionHandler: nil
                )
            } else {
                controller.present(animated: true, completionHandler: nil)
            }
        }
    }

    // MARK: - Actions - Observation & navigation state

    private func installObservations() {
        observations = [
            webView.observe(\.url, options: [.initial, .new]) { [weak self] webView, _ in
                Task { @MainActor in
                    guard let self else { return }
                    if let url = webView.url {
                        self.translation.documentURLDidChange(from: self.documentURL, to: url)
                        self.documentURL = url
                        self.refreshNavigationState()
                        self.reportMoveWithinDocument(to: url)
                    }
                    self.credentialState.didChangeTopLevelURL(to: webView.url ?? self.documentURL)
                }
            },
            webView.observe(\.title, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor in
                    self?.mediaSessionCoordinator?.ownerTitleDidChange()
                    self?.refreshNavigationState()
                    self?.reporter.titleChanged()
                }
            },
            webView.observe(\.estimatedProgress, options: [.initial, .new]) { [weak self] webView, _ in
                Task { @MainActor in self?.estimatedProgress = webView.estimatedProgress }
            },
            webView.observe(\.isLoading, options: [.initial, .new]) { [weak self] webView, _ in
                Task { @MainActor in
                    self?.refreshNavigationState()
                    self?.refreshMediaActivity()
                    if !webView.isLoading {
                        self?.pullToRefreshControl.endRefreshing()
                    }
                }
            },
            webView.observe(\.hasOnlySecureContent, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.reporter.stateChanged() }
            },
            webView.observe(\.serverTrust, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.reporter.stateChanged() }
            },
            webView.observe(\.cameraCaptureState, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.refreshMediaActivity() }
            },
            webView.observe(\.microphoneCaptureState, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.refreshMediaActivity() }
            },
            webView.observe(\.themeColor, options: [.initial, .new]) { [weak self] webView, _ in
                Task { @MainActor in
                    let themeColor = webView.themeColor
                    self?.themeColor = themeColor
                    self?.reporter.themeChanged(self?.siteThemeIconAccent)
                }
            },
            webView.observe(\.underPageBackgroundColor, options: [.initial, .new]) { [weak self] webView, _ in
                Task { @MainActor in self?.underPageColor = webView.underPageBackgroundColor }
            },
            webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] webView, _ in
                Task { @MainActor in self?.refreshNavigationState() }
            },
            webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] webView, _ in
                Task { @MainActor in self?.refreshNavigationState() }
            },
        ]
    }

    /// WebKit tells its delegate nothing about a move within the document,
    /// such as `history.pushState` or a fragment. The address changing while
    /// nothing loads, neither a request Ohm made nor a navigation WebKit
    /// started, is that move.
    private func reportMoveWithinDocument(to url: URL) {
        guard activeNavigation == nil, !webView.isLoading else { return }
        reporter.movedWithinDocument(to: url)
    }

    @objc private func refreshFromPull() {
        guard webView.reload() != nil else {
            pullToRefreshControl.endRefreshing()
            return
        }
    }

    func completeNavigation() {
        activeNavigation = nil
        refreshNavigationState()
        refreshFavicon()
        publishCompletedNavigation()
    }

    /// The session keeps only the metadata a completed navigation reports, and
    /// `webView.title` can still be empty when WebKit finishes a new document.
    /// Read the settled document title first, then count the completion unless
    /// another navigation has replaced this document meanwhile. A move within
    /// the document while its title was read, such as a script router's first
    /// `replaceState`, belongs to this load, which finishes where the document
    /// is now.
    private func publishCompletedNavigation() {
        let committedNavigation = committedNavigationCount
        Task { @MainActor [weak self, weak webView] in
            guard let self, let webView else { return }
            let documentTitle = try? await webView.evaluateJavaScript("document.title") as? String
            guard activeNavigation == nil,
                committedNavigationCount == committedNavigation,
                let finishedURL = webView.url
            else { return }
            let title = documentTitle?.isEmpty == false ? documentTitle : webView.title
            completedNavigationCount &+= 1
            reporter.finished(finishedURL, title: title)
            updateUnderPageBackground()
        }
    }

    private func refreshFavicon() {
        guard navigationContext?.iconMode.followsPage == true,
            webView.url != nil
        else { return }
        faviconSession.refresh()
    }

    var siteThemeIconAccent: BrowserTabIconAccent? {
        guard let themeColor else { return nil }
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        guard themeColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha),
            alpha > 0
        else { return nil }
        return BrowserTabIconAccent(
            red: Double(red),
            green: Double(green),
            blue: Double(blue)
        )
    }

    /// Reacts to WebKit losing this page's web-content process, which the
    /// core recovers. On iOS this is most often routine eviction: the system
    /// reclaims a background tab's process to get its memory back, and the
    /// core brings such a page back once a window shows it.
    func recordWebContentTermination() {
        credentialState.webContentProcessDidTerminate()
        reportWebContentProcessStopped()
    }

    func prepareForNavigation(to url: URL?) {
        zoomSession.prepareForNavigation(to: url)
        // The site it goes to may have content blocking turned off, or on.
        if let url {
            contentRuleSession.navigating(to: url, in: webView)
            if ownsUserContentController {
                scriptlets.navigating(to: url, in: webView.configuration.userContentController)
            }
        }
        sitePermissionSession.resetMediaGrants()
        sitePermissionRequests.cancelAll()
        translation.reset()
        readerModeSession.invalidate()
        mediaSessionCoordinator?.prepareForNavigation()
        // The picker belongs to the document the page leaves.
        elementPicker.finish()
        beginBlockedPopupNavigation()
        synchronizePopupPermission(for: url)
        faviconSession.invalidate()
        reporter.heading(to: url)
    }

    /// Around a page is the color of its own background, as in Safari, which
    /// leaves the theme color a site names alone: many name one that suits
    /// neither the page nor what is over it. Nil has WebKit find it.
    func updateUnderPageBackground() {
        webView.underPageBackgroundColor = completedNavigationCount == 0 ? .clear : nil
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
        guard isCurrentNavigation(navigation) else { return }
        activeNavigation = nil
        // A load that ends here commits no entry to take the core's identity.
        navigationHistory.expectEntry(nil)
        if let failure = PageFailure(
            error: error, replacedDocument: replacedDocument, fallbackURL: reporter.pendingURL ?? webView.url)
        {
            reporter.failed(failure)
        } else {
            reporter.interrupted()
        }
    }

    /// Brings WebKit's supplemental history up to date and tells the core what
    /// the page shows.
    func refreshNavigationState() {
        synchronizeNavigationHistory()
        reporter.stateChanged()
    }

    /// What WebKit shows for the page now: the document and its title,
    /// whether it loads, what it knows of the connection from its
    /// secure-content flag and the trust it kept, and the
    /// media WebKit last said it runs.
    private func snapshot(pendingURL: String?) -> PageSnapshot {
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
            media: pageEngine.knownMediaActivity)
    }

    // MARK: - Actions - Script messages

    /// Reads what the credential bridge posted from this page's web view. A
    /// popup shares this page's controller, so its bridge posts here too: a
    /// message another page's web view sent goes to that page, whose own
    /// credential session reads it and fills its own frames.
    func receiveCredentialMessage(_ scriptMessage: WKScriptMessage) {
        if let source = scriptMessage.webView, source !== webView {
            webKitPage.binding?.page(showing: source)?.host?.receiveCredentialMessage(scriptMessage)
            return
        }
        credentialSession.receive(scriptMessage, in: webView)
    }

    /// Answers the cosmetic bridge of this page's web view, or hands a popup's
    /// message, which arrives through this page's controller, to the popup's
    /// own page.
    func receiveCosmeticFilterMessage(_ scriptMessage: WKScriptMessage) {
        if let source = scriptMessage.webView, source !== webView {
            webKitPage.binding?.page(showing: source)?.host?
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

    /// Whether this page's own web view sent `scriptMessage`.
    ///
    /// A popup shares its opener's `WKUserContentController`, so the opener's
    /// user scripts run inside the popup's document and post to the opener's
    /// handlers. Without this check a popup's form would be read against the
    /// opener's top-level origin, and an accepted fill would be evaluated in the
    /// opener's web view against a frame belonging to the popup's.
    private func isOwnScriptMessage(_ scriptMessage: WKScriptMessage) -> Bool {
        scriptMessage.webView === webView
    }

    private func receiveLinkActivationMessage(_ message: WKScriptMessage) {
        guard isOwnScriptMessage(message),
            message.name == MobileLinkActivationContentBridge.messageHandlerName,
            let event = MobileLinkActivationEvent(body: message.body)
        else { return }

        if message.frameInfo.isMainFrame, let destinationURL = event.destinationURL,
            let sourceRect = event.normalizedSourceRect
        {
            downloadSourceStore.record(
                BrowserDownloadSourceCapture(
                    destinationURL: destinationURL,
                    normalizedSourceRect: sourceRect,
                    normalizedTouchPoint: CGPoint(x: sourceRect.midX, y: sourceRect.midY)))
        }
        guard event.phase == .began else {
            if event.phase == .held {
                linkPeekPressCoordinator.hold(pressID: event.pressID)
            } else {
                linkPeekPressCoordinator.end(pressID: event.pressID)
            }
            return
        }
        // A held press on a link opens its Peek.
        guard let request = event.peekRequest(context: linkNavigationContext),
            let transientBrowsing = host?.transientBrowsing
        else { return }
        let frame = message.frameInfo
        linkPeekPressCoordinator.begin(
            pressID: event.pressID,
            request: request,
            stage: { [weak transientBrowsing] in if frame.isMainFrame { transientBrowsing?.stagePeek($0) } },
            commit: { [weak self, weak transientBrowsing] request in
                self?.dismissLinkMenu()
                let feedback = UIImpactFeedbackGenerator(style: .soft)
                feedback.prepare()
                feedback.impactOccurred(intensity: 0.82)
                // A link in a frame staged no Peek to commit, and opens one outright.
                if frame.isMainFrame {
                    transientBrowsing?.commitPeek(request)
                } else {
                    transientBrowsing?.presentPeek(request)
                }
            },
            cancelStaged: { [weak transientBrowsing] in transientBrowsing?.cancelStagedPeek(id: $0) }
        )
        // The page holds only a press Ohm heard.
        MobileLinkActivationContentBridge.heardPress(event.pressID, in: webView, frame: frame)
    }

    /// Closes WebKit's link preview and menu, open or about to open, for a
    /// held link that opened Peek instead. iPadOS shows them even for a link
    /// without its callout.
    func dismissLinkMenu() {
        var views: [UIView] = [webView]
        while let view = views.popLast() {
            for case let interaction as UIContextMenuInteraction in view.interactions {
                interaction.dismissMenu()
            }
            views.append(contentsOf: view.subviews)
        }
    }
}

extension MobileBrowserPage: WebKitPageHosting {
    func openPeek(_ request: BrowserPeekRequest) { host?.transientBrowsing?.presentPeek(request) }
}
