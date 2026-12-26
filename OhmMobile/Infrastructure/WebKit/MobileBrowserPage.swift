import Observation
import SwiftUI
import UIKit
import WebKit

@Observable
@MainActor
final class MobileBrowserPage: NSObject, BrowserMediaSessionCommandEndpoint {
    // MARK: - Variables

    @ObservationIgnored let corePage: CorePage
    private(set) var tabID: UUID
    let spaceID: UUID
    let profileID: UUID
    @ObservationIgnored let webKitPage: WebKitEnginePage
    @ObservationIgnored let enginePage: EnginePage
    let webView: WKWebView
    var webKitView: WKWebView? { webView }
    @ObservationIgnored let pageEngine: BrowserWebKitPageEngine
    weak var host: MobileBrowserPageStore? {
        didSet { translation.isPrivateBrowsing = isPrivateBrowsing }
    }
    var wasOpenedAsPopup = false
    /// True from adoption until WebKit starts the popup's own navigation.
    var isAwaitingPopupNavigation = false

    var live: PageLiveStateModel { corePage.live }
    private(set) var estimatedProgress = 0.0
    private(set) var faviconData: Data?
    private(set) var themeColor: UIColor?
    private(set) var underPageColor: UIColor?
    var committedNavigationCount = 0
    @ObservationIgnored var mainFrameFollowsLinkTap = false
    private(set) var completedNavigationCount = 0
    var blockedPopupState = BrowserBlockedPopupPageState()
    var pendingServerTrustIdentity: BrowserServerTrustIdentity?
    @ObservationIgnored private var documentURL: URL?
    @ObservationIgnored private var lastObservedTitle: String?
    var navigationHistory: BrowserPageNavigationHistory {
        get { pageEngine.history }
        set { pageEngine.history = newValue }
    }
    var pageZoom: CGFloat { zoomSession.factor }
    let zoomSession: BrowserPageZoomSession
    let translation = BrowserPageTranslation()
    var translationDocument: BrowserTranslationDocument? { BrowserTranslationDocument(webView: webView) }
    var readerModeState: BrowserReaderModeState { readerModeSession.state }

    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private let pullToRefreshControl = UIRefreshControl()
    @ObservationIgnored let linkDestinationHost: BrowserLinkDestinationHost
    @ObservationIgnored let downloadCenter: BrowserDownloadCenter
    let sitePermissionRequests = BrowserPagePermissionController()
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
    /// Only an app-initiated load may reach a `file:` URL.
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
    @ObservationIgnored lazy var reporter = EnginePageReporter(
        page: corePage,
        snapshot: { [weak self] pendingURL in
            self?.snapshot(pendingURL: pendingURL)
                ?? PageSnapshot(
                    url: nil, pendingURL: pendingURL, title: "", isLoading: false, security: .unknown, media: [])
        },
        history: { [weak self] in self?.pageEngine.reportedHistory })
    var navigationReporter: EnginePageReporter? { reporter }
    @ObservationIgnored let credentialSession: BrowserCredentialSession
    var credentialState: BrowserCredentialPageState<BrowserCredentialSession.FillTarget> { credentialSession.state }
    var credentialEvaluator: BrowserCredentialSession.Evaluate? { BrowserCredentialSession.evaluator(in: webView) }
    var credentialMainFrameEvaluator: BrowserCredentialSession.EvaluateInMainFrame? {
        BrowserCredentialSession.mainFrameEvaluator(in: webView)
    }
    var pressesThroughEngine: Bool { false }
    func press(at point: CGPoint) async -> Bool { false }
    @ObservationIgnored private(set) lazy var autofill = MobilePageAutofill(page: self)
    @ObservationIgnored var isWebAuthnRequestInFlight = false
    @ObservationIgnored var explainedPasskeyDocument: Int?
    @ObservationIgnored var cosmeticFilters: BrowserCosmeticFilterSession?
    @ObservationIgnored let elementPicker = BrowserElementPicker()
    @ObservationIgnored private(set) lazy var blockedRequests = BrowserBlockedRequests(page: corePage)
    @ObservationIgnored private(set) lazy var scriptlets = BrowserPageScriptletSession(
        core: downloadCenter.core, spaceID: spaceID)
    @ObservationIgnored let linkPeekPressCoordinator = MobileLinkPeekPressCoordinator()
    @ObservationIgnored private lazy var peekFeedback = UIImpactFeedbackGenerator(style: .soft)
    @ObservationIgnored var downloadSourceStore = BrowserDownloadSourceStore()
    @ObservationIgnored private var monitorsUserActivity = false
    @ObservationIgnored var mediaSessionCoordinator: BrowserMediaSessionPageCoordinator?
    @ObservationIgnored var geolocationCoordinator: BrowserGeolocationCoordinator?
    @ObservationIgnored lazy var systemConsent: any BrowserSystemConsenting = BrowserRecoveringConsent(
        BrowserSystemConsent(
            location: { [weak self] in await self?.geolocationCoordinator?.systemAuthorizes() ?? false },
            notifications: { false })
    ) { [weak self] device in
        guard self?.webView.window != nil else { return }
        await MobileBrowserDialogPresenter.recoverCapture(device)
    }
    @ObservationIgnored private var userActivityHandler: (() -> Void)?
    @ObservationIgnored let httpAuthenticationSession: BrowserHTTPAuthenticationSession
    @ObservationIgnored private let contentRuleSession: BrowserPageContentRuleSession
    /// False for popups, which share the opener's `WKUserContentController`.
    @ObservationIgnored private let ownsUserContentController: Bool

    // MARK: - Initializers

    init(
        corePage: CorePage, webKitPage: WebKitEnginePage, tab: BrowserPageTab, space: SpaceModel,
        downloadCenter: BrowserDownloadCenter = BrowserDownloadCenter(),
        permissionCenter: BrowserSitePermissionCenter = BrowserSitePermissionCenter(),
        serverTrustOverrides: BrowserServerTrustOverrideStore = BrowserServerTrustOverrideStore(),
        mediaSessionStore: BrowserMediaSessionStore? = nil, allowsCredentialAccess: Bool = true,
        isCredentialAccessEnabled: Bool = true,
        defaultPageZoom: CGFloat = BrowserDefaultPageZoomStore.defaultLevel, loadsInitialURL: Bool = true,
        loadHTTPAuthenticationCredential: @escaping BrowserHTTPAuthenticationSession.LoadCredential = { _ in nil },
        saveHTTPAuthenticationCredential: @escaping BrowserHTTPAuthenticationSession.SaveCredential = { _ in },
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
            ruleLists: webKitPage.contentRuleLists, additionalRuleList: nil, blocksSite: webKitPage.blocksSite)
        spaceName = space.settings.name
        navigationContext = BrowserPageNavigationContext(tab: tab.state, spaceID: space.id, profileID: space.profileID)
        navigationDecider = BrowserNavigationDecider()
        let externalSchemeCoordinator = BrowserExternalSchemeCoordinator(
            spaceID: space.id, spaceName: space.settings.name, permissionCenter: permissionCenter,
            prompt: { origin, destinationURL, requestedSpaceName in
                await MobileBrowserDialogPresenter.presentExternalApplicationPermission(
                    origin: origin, destinationURL: destinationURL, spaceName: requestedSpaceName)
            }, opensExternalURL: { UIApplication.shared.open($0) })
        self.externalSchemeCoordinator = externalSchemeCoordinator
        popupCoordinator = BrowserPopupCoordinator { destinationURL, trigger, origin in
            externalSchemeCoordinator.handOff(destinationURL: destinationURL, trigger: trigger, origin: origin)
        }
        zoomSession = BrowserPageZoomSession(
            page: corePage, profileID: space.profileID, defaultZoom: defaultPageZoom, url: tab.url)
        let httpAuthenticationSession = BrowserHTTPAuthenticationSession(
            spaceID: space.id, allowsCredentialSaving: allowsCredentialAccess && isCredentialAccessEnabled,
            loadCredential: loadHTTPAuthenticationCredential, saveCredential: saveHTTPAuthenticationCredential)
        self.httpAuthenticationSession = httpAuthenticationSession
        credentialSession = BrowserCredentialSession(
            spaceID: space.id, core: downloadCenter.core, supportsAccess: allowsCredentialAccess,
            isEnabled: isCredentialAccessEnabled, httpAuthentication: httpAuthenticationSession)
        ownsUserContentController = webKitPage.ownsUserContentController
        self.webKitPage = webKitPage
        enginePage = webKitPage.makeEnginePage()
        webView = webKitPage.webView
        pageEngine = webKitPage.engine
        super.init()
        translation.noticeSpaceID = spaceID
        translation.isPrivateBrowsing = isPrivateBrowsing
        externalSchemeCoordinator.handedOff = { [weak self] in self?.discardEmptySurfaceIfNeeded() }
        zoomSession.apply = { [weak self] zoom in self?.enginePage.zoom(to: zoom) }
        if pageZoom != BrowserDefaultPageZoomStore.defaultLevel { webView.pageScale = pageZoom }
        #if DEBUG
            webView.isInspectable = true
        #endif
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = true
        if let mediaSessionStore {
            mediaSessionCoordinator = BrowserMediaSessionPageCoordinator(
                webView: webView, endpoint: self, store: mediaSessionStore,
                owner: { [weak self] in
                    guard let self else { return nil }
                    return BrowserTabRuntimeAssignment(tabID: tabID, spaceID: spaceID, profileID: profileID)
                },
                fallbackTitle: { [weak self] in
                    guard let self else { return nil }
                    return self.navigationContext?.mediaSessionOwnerTitle(observedPageTitle: self.live.title)
                        ?? BrowserShownTitle.resolve(self.live.title)
                })
        }
        geolocationCoordinator = BrowserGeolocationCoordinator(
            webView: webView, permissionCenter: permissionCenter, service: BrowserGeolocationSystemService(),
            spaceID: space.id,
            askSite: { [webKitPage] origin, topLevelOrigin in
                await webKitPage.ask(
                    PermissionQuestion(permission: .location, origin: origin, topLevelOrigin: topLevelOrigin))
            },
            recoverSystemAuthorization: { await MobileBrowserDialogPresenter.recoverGeolocationSystemAuthorization() })
        installObservations()
        if allowsCredentialAccess { autofill.start() }
        installBridges(allowsCredentialAccess: allowsCredentialAccess)
        pullToRefreshControl.addTarget(self, action: #selector(refreshFromPull), for: .valueChanged)
        webView.scrollView.refreshControl = pullToRefreshControl
        _ = sitePermissionSession
        // Attach last so restored pages already report navigations.
        webKitPage.attach(self)
        if loadsInitialURL, webView.url == nil, let url = tab.url { load(url) }
    }

    // MARK: - Actions - Bridges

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
        if mediaSessionCoordinator != nil {
            _ = BrowserMediaSessionContentBridge.install(in: controller) { [weak self] in
                self?.receiveMediaSessionMessage($0)
            }
        }
        if allowsCredentialAccess {
            _ = BrowserCredentialContentBridge.install(in: controller) { [weak self] in
                self?.receiveCredentialMessage($0)
            }
            if !Self.systemAnswersPasskeys() {
                _ = Self.installPasskeyBridge(in: controller) { [weak self] in self?.receiveWebAuthnScriptMessage($0) }
            }
        }
    }

    // MARK: - Actions - Navigation

    func load(_ request: URLRequest) {
        if let url = request.url {
            prepareToLoad(url)
        } else {
            appInitiatedURL = nil
            prepareForNavigation(to: nil)
        }
        pageEngine.load(request)
    }
    func prepareToLoad(_ url: URL) {
        appInitiatedURL = url
        prepareForNavigation(to: url)
    }
    func mediaActivityMayHaveChanged() { refreshMediaActivity() }
    func historyMayHaveChanged() { reporter.reportHistoryAgain() }
    var webKitEnginePage: WebKitEnginePage? { webKitPage }
    var contentRules: BrowserPageContentRuleSession? { contentRuleSession }

    func routeModifiedLink(_ request: URLRequest, in spaceID: UUID, selecting: Bool) {
        guard let url = request.url, let host,
            let registration = host.browser.openModifiedLink(url, in: spaceID, selecting: selecting)
        else { return }
        host.loadOpenedLink(registration, request: request, selecting: selecting, opener: corePage.id)
    }

    var interactionState: Data? { enginePage.savedHistory() }

    @discardableResult
    func restoreInteractionState(_ state: Data, expecting url: URL) -> Bool {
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
        guard ownsUserContentController, !monitorsUserActivity else { return }
        monitorsUserActivity = true
        _ = BrowserUserActivityBridge.install(in: webView.configuration.userContentController) { [weak self] in
            self?.userActivityHandler?()
        }
    }
    func stopMonitoringUserActivity() { userActivityHandler = nil }
    func styleVisitedLinks(history: [HistoryEntryState]) async {
        await BrowserVisitedLinkStyler.apply(history: history, to: webView)
    }

    // MARK: - Actions - Lifecycle

    func adopt(tabID: UUID, tab: BrowserPageTab) {
        self.tabID = tabID
        updateNavigationContext(tab: tab)
    }
    func updateNavigationContext(tab: BrowserPageTab) {
        let previousTitle = navigationContext?.title
        let shouldRefreshAutomaticIcon =
            tab.state.iconMode.followsPage && !tab.hasCurrentAutomaticFavicon
            && webView.url != nil && !webView.isLoading
        if faviconData != tab.displayFaviconData || navigationContext?.iconMode != tab.state.iconMode
            || navigationContext?.tabID != tab.id
        {
            faviconSession.invalidate()
            faviconData = tab.displayFaviconData
        }
        navigationContext = BrowserPageNavigationContext(tab: tab.state, spaceID: spaceID, profileID: profileID)
        if previousTitle != navigationContext?.title { mediaSessionCoordinator?.ownerTitleDidChange() }
        if shouldRefreshAutomaticIcon { refreshFavicon() }
    }
    func release(keepingState: Bool) {
        tearDownWebView()
        corePage.release(keepingState: keepingState)
    }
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
        MobileEndedPageNavigationDelegate.takeOver(webView)
        webView.uiDelegate = nil
        for observation in observations { observation.invalidate() }
        observations.removeAll()
        lastObservedTitle = nil
        removeGeolocationRequests()
        mediaSessionCoordinator = nil
        geolocationCoordinator = nil
        userActivityHandler = nil
    }

    // MARK: - Actions - Content & display

    func reloadOrStop() { performReload(.standard) }

    func applyContentBlocking(
        policy: ContentBlockingPolicy, balancedRuleLists: [WKContentRuleList],
        activation: BrowserContentRuleListActivation = .onNextNavigation
    ) {
        contentRuleSession.apply(
            policy: policy, balancedRuleLists: balancedRuleLists, to: webView,
            reloadsImmediately: activation == .immediately && webView.url != nil)
    }

    // MARK: - Actions - Find & Reader Mode

    func presentFind() { find.present() }
    func refreshReaderModeAvailability() async { await readerModeSession.refreshAvailability() }
    func toggleReaderMode() { readerModeSession.toggle() }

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
            let presented: Bool
            if UIDevice.current.userInterfaceIdiom == .pad {
                presented = controller.present(
                    from: CGRect(x: self.webView.bounds.maxX - 1, y: 1, width: 1, height: 1),
                    in: self.webView, animated: true, completionHandler: Self.printFinished)
            } else {
                presented = controller.present(animated: true, completionHandler: Self.printFinished)
            }
            if !presented {
                Self.reportPrintFailure()
            }
        }
    }

    static func printFinished(_ controller: UIPrintInteractionController, completed: Bool, error: Error?) {
        if error != nil { reportPrintFailure() }
    }

    static func reportPrintFailure() {
        BrowserNoticeCenter.shared.post(
            BrowserNotice(message: String(localized: "The document couldn’t be printed."), systemImage: "printer"))
    }

    // MARK: - Actions - Observation & navigation state

    private func observe<Value>(
        _ keyPath: KeyPath<WKWebView, Value>,
        options: NSKeyValueObservingOptions = [.new],
        _ action: @escaping @MainActor (MobileBrowserPage, WKWebView) -> Void
    ) -> NSKeyValueObservation {
        webView.observe(keyPath, options: options) { [weak self] webView, _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    action(self, webView)
                }
            } else {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    action(self, webView)
                }
            }
        }
    }

    private func installObservations() {
        observations = [
            observe(\.url, options: [.initial, .new]) { page, webView in
                if let url = webView.url {
                    page.translation.documentURLDidChange(from: page.documentURL, to: url)
                    page.documentURL = url
                    page.refreshNavigationState()
                    page.reportMoveWithinDocument(to: url)
                }
                page.credentialState.didChangeTopLevelURL(to: webView.url ?? page.documentURL)
            },
            observe(\.title, options: [.initial, .new]) { page, webView in
                guard webView.title != page.lastObservedTitle else { return }
                page.lastObservedTitle = webView.title
                page.mediaSessionCoordinator?.ownerTitleDidChange()
                page.refreshNavigationState()
                page.reporter.titleChanged()
            },
            observe(\.estimatedProgress, options: [.initial, .new]) { page, webView in
                let progress = webView.estimatedProgress
                let isEndpoint = progress <= 0 || progress >= 1
                if isEndpoint {
                    guard page.estimatedProgress != progress else { return }
                } else if abs(progress - page.estimatedProgress) < 0.01 {
                    return
                }
                page.estimatedProgress = progress
            },
            observe(\.isLoading, options: [.initial, .new]) { page, webView in
                page.refreshNavigationState()
                page.refreshMediaActivity()
                if !webView.isLoading { page.pullToRefreshControl.endRefreshing() }
            },
            observe(\.hasOnlySecureContent) { page, _ in page.reporter.stateChanged() },
            observe(\.serverTrust) { page, _ in page.reporter.stateChanged() },
            observe(\.cameraCaptureState) { page, _ in page.refreshMediaActivity() },
            observe(\.microphoneCaptureState) { page, _ in page.refreshMediaActivity() },
            observe(\.themeColor, options: [.initial, .new]) { page, webView in
                page.themeColor = webView.themeColor
                page.reporter.themeChanged(page.siteThemeIconAccent)
            },
            observe(\.underPageBackgroundColor, options: [.initial, .new]) {
                $0.underPageColor = $1.underPageBackgroundColor
            },
            observe(\.canGoBack, options: [.initial, .new]) { page, _ in page.refreshNavigationState() },
            observe(\.canGoForward, options: [.initial, .new]) { page, _ in page.refreshNavigationState() },
        ]
    }

    private func reportMoveWithinDocument(to url: URL) {
        guard activeNavigation == nil, !webView.isLoading else { return }
        reporter.movedWithinDocument(to: url)
    }
    @objc private func refreshFromPull() { if webView.reload() == nil { pullToRefreshControl.endRefreshing() } }
    func completeNavigation() {
        activeNavigation = nil
        refreshNavigationState()
        refreshFavicon()
        publishCompletedNavigation()
    }
    private func publishCompletedNavigation() {
        let committedNavigation = committedNavigationCount
        let finish: @MainActor (String?) -> Void = { [weak self, weak webView] title in
            guard let self, let webView, self.activeNavigation == nil,
                self.committedNavigationCount == committedNavigation, let finishedURL = webView.url
            else { return }
            self.completedNavigationCount &+= 1
            self.reporter.finished(finishedURL, title: title)
            self.updateUnderPageBackground()
        }
        if let cachedTitle = webView.title, !cachedTitle.isEmpty {
            finish(cachedTitle)
            return
        }
        Task { @MainActor [weak self, weak webView] in
            guard let self, let webView else { return }
            let documentTitle = try? await webView.evaluateJavaScript("document.title") as? String
            guard self.activeNavigation == nil, self.committedNavigationCount == committedNavigation
            else { return }
            finish(documentTitle?.isEmpty == false ? documentTitle : webView.title)
        }
    }

    private func refreshFavicon() {
        guard navigationContext?.iconMode.followsPage == true, webView.url != nil else { return }
        faviconSession.refresh()
    }
    var siteThemeIconAccent: BrowserTabIconAccent? {
        guard let themeColor else { return nil }
        var (red, green, blue, alpha): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        guard themeColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha), alpha > 0 else { return nil }
        return BrowserTabIconAccent(red: Double(red), green: Double(green), blue: Double(blue))
    }

    func recordWebContentTermination() {
        credentialState.webContentProcessDidTerminate()
        reportWebContentProcessStopped()
    }
    func prepareForNavigation(to url: URL?) {
        zoomSession.prepareForNavigation(to: url)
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
        elementPicker.finish()
        beginBlockedPopupNavigation()
        synchronizePopupPermission(for: url)
        faviconSession.invalidate()
        reporter.heading(to: url)
    }
    func updateUnderPageBackground() { webView.underPageBackgroundColor = completedNavigationCount == 0 ? .clear : nil }
    func recordNavigationFailure(_ error: any Error, replacedDocument: Bool, navigation: WKNavigation?) {
        guard isCurrentNavigation(navigation) else { return }
        activeNavigation = nil
        navigationHistory.expectEntry(nil)
        if let failure = PageFailure(
            error: error, replacedDocument: replacedDocument, fallbackURL: reporter.pendingURL ?? webView.url)
        {
            reporter.failed(failure)
        } else {
            reporter.interrupted()
        }
    }
    func refreshNavigationState() {
        synchronizeNavigationHistory()
        reporter.stateChanged()
    }

    private func snapshot(pendingURL: String?) -> PageSnapshot {
        let overrides = serverTrustOverrides
        let profileID = profileID
        return PageSnapshot(
            url: webView.url?.absoluteString, pendingURL: pendingURL, title: webView.title ?? "",
            isLoading: webView.isLoading,
            security: PageSecurityFacts(
                webKitURL: webView.url, hasOnlySecureContent: webView.hasOnlySecureContent,
                serverTrust: webView.serverTrust, isApprovedOverride: { overrides.isApproved($0, for: profileID) }),
            media: pageEngine.knownMediaActivity)
    }

    // MARK: - Actions - Script messages

    private func forwardIfForeign(
        _ scriptMessage: WKScriptMessage, _ handler: (any WebKitPageHosting) -> Void
    ) -> Bool {
        guard let source = scriptMessage.webView, source !== webView else { return false }
        if let target = webKitPage.binding?.page(showing: source)?.host { handler(target) }
        return true
    }
    func receiveCredentialMessage(_ scriptMessage: WKScriptMessage) {
        if forwardIfForeign(scriptMessage, { $0.receiveCredentialMessage(scriptMessage) }) { return }
        credentialSession.receive(scriptMessage, in: webView)
    }
    func receiveCosmeticFilterMessage(_ scriptMessage: WKScriptMessage) {
        if forwardIfForeign(scriptMessage, { $0.receiveCosmeticFilterMessage(scriptMessage) }) { return }
        let session =
            cosmeticFilters
            ?? BrowserCosmeticFilterSession(
                webView: webView, core: downloadCenter.core, spaceID: spaceID, picker: elementPicker)
        cosmeticFilters = session
        session.receive(scriptMessage)
    }
    /// Popups share the opener's user content controller, so filter to own view.
    private func isOwnScriptMessage(_ scriptMessage: WKScriptMessage) -> Bool { scriptMessage.webView === webView }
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
                    destinationURL: destinationURL, normalizedSourceRect: sourceRect,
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
        guard let request = event.peekRequest(context: linkNavigationContext),
            let transientBrowsing = host?.transientBrowsing
        else { return }
        let frame = message.frameInfo
        linkPeekPressCoordinator.begin(
            pressID: event.pressID, request: request,
            stage: { [weak transientBrowsing] in if frame.isMainFrame { transientBrowsing?.stagePeek($0) } },
            commit: { [weak self, weak transientBrowsing] request in
                guard let self else { return }
                self.dismissLinkMenu()
                self.peekFeedback.prepare()
                self.peekFeedback.impactOccurred(intensity: 0.82)
                if frame.isMainFrame {
                    transientBrowsing?.commitPeek(request)
                } else {
                    transientBrowsing?.presentPeek(request)
                }
            },
            cancelStaged: { [weak transientBrowsing] in transientBrowsing?.cancelStagedPeek(id: $0) })
        MobileLinkActivationContentBridge.heardPress(event.pressID, in: webView, frame: frame)
    }

    func dismissLinkMenu() { Self.dismissContextMenus(in: webView) }
    private static func dismissContextMenus(in view: UIView) {
        for case let interaction as UIContextMenuInteraction in view.interactions { interaction.dismissMenu() }
        for subview in view.subviews { dismissContextMenus(in: subview) }
    }
}

extension MobileBrowserPage: WebKitPageHosting {
    func openPeek(_ request: BrowserPeekRequest) { host?.transientBrowsing?.presentPeek(request) }
}
