import AppKit
import Combine
import Foundation
import Observation
import OhmPageProbe
import PDFKit
import UniformTypeIdentifiers
import WebKit
import os

@Observable
@MainActor
final class BrowserPage: NSObject, BrowserMediaSessionCommandEndpoint {
    // MARK: - Static Variables

    @ObservationIgnored static let lifecycleSignposter = DiagnosticLog.webKitLifecycle.signposter
    @ObservationIgnored private static let sharePickerDelay: Duration = .milliseconds(100)
    @ObservationIgnored private static let firstPaintWaitLimit: Duration = .milliseconds(800)
    @ObservationIgnored private static let loadingPatience: Duration = .milliseconds(150)
    @ObservationIgnored private static var spacesToldOfPasswordExtension: Set<UUID> = []
    @ObservationIgnored private static let maximumShownPDFDocumentBytes = 256 * 1024 * 1024
    /// Fetches a main-frame PDF from cache (or returns `{ isPDF: true }` without data for files/oversized docs).
    @ObservationIgnored private static let shownPDFDocumentScript = """
        if (document.contentType !== "application/pdf") return { isPDF: false };
        try {
          const response = await fetch(location.href, { cache: "force-cache", credentials: "include" });
          if (!response.ok) return { isPDF: true };
          const bytes = new Uint8Array(await response.arrayBuffer());
          if (bytes.length > limit) return { isPDF: true };
          let binary = "";
          for (let start = 0; start < bytes.length; start += 0x8000) {
            binary += String.fromCharCode.apply(null, bytes.subarray(start, start + 0x8000));
          }
          return { isPDF: true, data: btoa(binary) };
        } catch {
          return { isPDF: true };
        }
        """

    // MARK: - Variables

    @ObservationIgnored let corePage: CorePage
    private(set) var engineAdapter: any BrowserPageEngineAdapter
    var pageEngine: any BrowserPageEngine { engineAdapter.engine }
    var enginePage: EnginePage { engineAdapter.enginePage }
    var pictureInPicture: (any BrowserPagePictureInPictureController)? { engineAdapter.pictureInPicture }
    var linkHover: BrowserLinkHoverController? { engineAdapter.linkHover }
    var linkDrag: BrowserLinkDragController? { engineAdapter.linkDrag }
    var focusRestoration: BrowserWebFocusRestorationController {
        if let focusRestorationStorage { return focusRestorationStorage }
        let controller = BrowserWebFocusRestorationController(webView: nativeView)
        engineAdapter.install(controller)
        focusRestorationStorage = controller
        return controller
    }
    @ObservationIgnored private var focusRestorationStorage: BrowserWebFocusRestorationController?
    @ObservationIgnored private let mediaSessionStore: BrowserMediaSessionStore?
    @ObservationIgnored private let allowsCredentialAccess: Bool
    @ObservationIgnored private(set) var isPrivateBrowsing = false
    var live: PageLiveStateModel { corePage.live }

    var canUseBackSwipeFallback: Bool {
        let view = nativeView
        guard live.canGoBack, live.failure == nil,
            let surface = view.superview as? BrowserWebHostView,
            surface.presentation == .presented, surface.window?.isVisible == true,
            !view.isHiddenOrHasHiddenAncestor
        else { return false }
        return corePage.history.back.isEmpty
    }

    var estimatedProgress = 0.0
    private(set) var showsLoading = false
    @ObservationIgnored private var showingLoading: Task<Void, Never>?
    var isContentFullscreen: Bool {
        get { observed(\.isContentFullscreenStorage, as: \.isContentFullscreen) }
        set { publish(newValue, into: \.isContentFullscreenStorage, as: \.isContentFullscreen) }
    }
    @ObservationIgnored private var isContentFullscreenStorage = false
    var faviconData: Data?
    var themeColor: NSColor?
    @ObservationIgnored private(set) lazy var blockedRequests = BrowserBlockedRequests(page: corePage)
    var sampledTopColor: NSColor?
    var hasSampledTop = false
    @ObservationIgnored private(set) lazy var topColor = BrowserTopColorSampler(page: self)
    var committedNavigationCount = 0 {
        didSet {
            guard committedNavigationCount > oldValue else { return }
            if !hasPaintedContent { awaitFirstPaint() }
            placeAfterMove()
        }
    }
    var completedNavigationCount = 0
    /// False until the first commit paints (or times out), keeping `engineCover` over bare blank backgrounds.
    var hasPaintedContent: Bool {
        get { observed(\.hasPaintedContentStorage, as: \.hasPaintedContent) }
        set {
            publish(newValue, into: \.hasPaintedContentStorage, as: \.hasPaintedContent)
            if newValue { liftEngineCover() }
        }
    }
    @ObservationIgnored private var hasPaintedContentStorage = false
    var engineCover: BrowserPageEngineCover?
    var engineChoiceRevision = 0
    @ObservationIgnored var engineDeparture: BrowserPageEngineDeparture?
    @ObservationIgnored private(set) var engineMoveDocument: Int?
    @ObservationIgnored var enginePlacement: Task<Void, Never>?
    @ObservationIgnored var hasCommittedNavigationAwaitingCompletion = false
    var blockedPopupState = BrowserBlockedPopupPageState()
    var engineInfoBars: [BrowserEngineInfoBar] = []
    var minimizedInfoBarIDs: Set<Int> = []
    var pendingServerTrustIdentity: BrowserServerTrustIdentity?
    var webContentFailureMessage: String?
    var isFindPresented: Bool { findSession.isPresented }
    var findQuery: String { findSession.query }
    var findMatchState: FindBarStatus { findSession.matchState }
    var findMatches: FindBarCount? { findSession.matches }
    var findFocusRequest: Int { findSession.focusRequest }
    var findFocusesQueryField: Bool { findSession.focusesQueryField }
    var canFindAgain: Bool { findSession.canFindAgain }
    var pageZoom: CGFloat { zoomSession.factor }
    let zoomSession: BrowserPageZoomSession
    let translation = BrowserPageTranslation()
    @ObservationIgnored var noteFollowing: Task<Void, Never>?
    var readerModeState: BrowserReaderModeState { readerModeSession?.state ?? .unavailable }
    var isContentBlockingActive: Bool { engineAdapter.isContentBlockingActive }
    private(set) var isRegionCapturePresented = false
    @ObservationIgnored private var failureCapture: NSImage?
    var showsFailure: Bool { live.failure != nil || webContentFailureMessage != nil }
    var canCapture: Bool { showsFailure || (live.url != nil && pageEngine.registration.supports(.viewportCapture)) }
    @ObservationIgnored weak var host: BrowserPagePool?
    @ObservationIgnored var windowRouting: BrowserPageWindowRouting?
    /// True when web content opened this page via `window.open()` (never restores or archives history).
    @ObservationIgnored var wasOpenedAsPopup = false
    /// True from adoption until WebKit starts the popup's own navigation (preserves `window.opener`).
    @ObservationIgnored var isAwaitingPopupNavigation = false
    @ObservationIgnored let dialogPresenter: BrowserDialogPresenter
    @ObservationIgnored let fileUploadAccess = BrowserFileUploadAccess()
    @ObservationIgnored var downloadCenter: BrowserDownloadCenter
    @ObservationIgnored var startedDownloadSource: BrowserDownloadFeedbackSource?
    let sitePermissionRequests = BrowserPagePermissionController()
    @ObservationIgnored let permissionCenter: BrowserSitePermissionCenter
    @ObservationIgnored private(set) var sitePermissionSession: BrowserPageSitePermissionSession
    @ObservationIgnored let hostedNotificationCenter: (any BrowserHostedWebNotificationCentering)?
    @ObservationIgnored var webNotificationIdentifiers: Set<String> = []
    @ObservationIgnored var webNotificationGeneration = 0
    @ObservationIgnored let recoverNotificationSystemAuthorization: @MainActor () async -> Void
    @ObservationIgnored lazy var systemConsent: any BrowserSystemConsenting = BrowserSystemConsent(
        location: { [weak self] in await self?.systemAuthorizesLocation() ?? false },
        notifications: { [weak self] in await self?.authorizedForSystemNotifications(requestIfNeeded: true) ?? false })
    @ObservationIgnored let serverTrustOverrides: BrowserServerTrustOverrideStore
    @ObservationIgnored let spaceID: UUID
    @ObservationIgnored var cosmeticFilters: BrowserCosmeticFilterSession?
    @ObservationIgnored var challengeSession: BrowserChallengeSession?
    @ObservationIgnored let elementPicker = BrowserElementPicker()
    @ObservationIgnored private(set) lazy var scriptlets = BrowserPageScriptletSession(
        core: downloadCenter.core, spaceID: spaceID)
    @ObservationIgnored let profileID: UUID
    @ObservationIgnored let spaceName: String
    @ObservationIgnored let navigationDecider: BrowserNavigationDecider
    @ObservationIgnored let externalSchemeCoordinator: BrowserExternalSchemeCoordinator
    /// App-initiated URL; only app-initiated loads may reach `file:` URLs.
    @ObservationIgnored var appInitiatedURL: URL?
    @ObservationIgnored let openModifiedLink: (URLRequest, UUID, Bool) -> Void
    @ObservationIgnored let openPeek: (BrowserPeekRequest) -> Void
    @ObservationIgnored let handleLinkDrag: (BrowserPeekInteractionEvent) -> Void
    @ObservationIgnored var navigationContext: BrowserPageNavigationContext?
    @ObservationIgnored private let findSession = BrowserFindSession()
    var readerModeSession: BrowserReaderModeSession? { engineAdapter.readerModeSession }
    var faviconSession: BrowserFaviconSession? { engineAdapter.faviconSession }
    @ObservationIgnored var sharingPicker: NSSharingServicePicker?
    @ObservationIgnored private var printOperation: NSPrintOperation?
    @ObservationIgnored private var preparingPrint = false
    @ObservationIgnored var linkContextCapture = BrowserLinkContextCapture()
    @ObservationIgnored var downloadSourceStore = BrowserDownloadSourceStore()
    @ObservationIgnored var splitLinkHost: BrowserSplitLinkHost
    @ObservationIgnored var linkDestinationHost: BrowserLinkDestinationHost
    @ObservationIgnored var mediaSessionCoordinator: BrowserMediaSessionPageCoordinator?
    @ObservationIgnored private(set) var userActivityHandler: (() -> Void)?
    @ObservationIgnored var awaitsInputSincePresented = false
    @ObservationIgnored let credentialSession: BrowserCredentialSession
    @ObservationIgnored let webAuthnRelayNonce = UUID().uuidString.replacingOccurrences(of: "-", with: "")
    @ObservationIgnored var isWebAuthnRequestInFlight = false
    @ObservationIgnored var explainedPasskeyDocument: Int?
    @ObservationIgnored private(set) var agentDocument: Int?
    var credentialState: BrowserCredentialPageState<BrowserCredentialSession.FillTarget> { credentialSession.state }
    @ObservationIgnored let httpAuthenticationSession: BrowserHTTPAuthenticationSession

    var mediaSessionOwner: @MainActor () -> BrowserTabRuntimeAssignment? {
        { [weak self] in
            self?.navigationContext.map {
                BrowserTabRuntimeAssignment(
                    tabID: $0.tabID, spaceID: $0.spaceID, profileID: $0.spaceAssignment.profileID)
            }
        }
    }

    var mediaSessionFallbackTitle: @MainActor () -> String? {
        { [weak self] in
            guard let self else { return nil }
            let title = self.live.title
            return self.navigationContext?.mediaSessionOwnerTitle(observedPageTitle: title)
                ?? BrowserShownTitle.resolve(title)
        }
    }

    var siteThemeIconAccent: BrowserTabIconAccent? { Self.accent(themeColor) }

    var toolbarAccent: BrowserTabIconAccent? {
        if let engineCover { return engineCover.toolbarAccent }
        guard !showsFailure else { return nil }
        return hasSampledTop ? Self.accent(sampledTopColor) : siteThemeIconAccent
    }

    private static func accent(_ color: NSColor?) -> BrowserTabIconAccent? {
        guard let color = color?.usingColorSpace(.sRGB), color.alphaComponent > 0 else { return nil }
        return BrowserTabIconAccent(
            red: Double(color.redComponent), green: Double(color.greenComponent), blue: Double(color.blueComponent))
    }

    // MARK: - Initializers

    init(
        corePage: CorePage,
        engine engineAdapter: any BrowserPageEngineAdapter,
        dialogPresenter: BrowserDialogPresenter,
        downloadCenter: BrowserDownloadCenter,
        permissionCenter: BrowserSitePermissionCenter,
        hostedNotificationCenter: (any BrowserHostedWebNotificationCentering)? = nil,
        recoverNotificationSystemAuthorization: (@MainActor () async -> Void)? = nil,
        serverTrustOverrides: BrowserServerTrustOverrideStore = BrowserServerTrustOverrideStore(),
        mediaSessionStore: BrowserMediaSessionStore? = nil,
        spaceID: UUID,
        profileID: UUID,
        spaceName: String,
        allowsCredentialAccess: Bool = true,
        isCredentialAccessEnabled: Bool = true,
        defaultPageZoom: CGFloat = BrowserDefaultPageZoomStore.defaultLevel,
        loadHTTPAuthenticationCredential: @escaping BrowserHTTPAuthenticationSession.LoadCredential = { _ in nil },
        saveHTTPAuthenticationCredential: @escaping BrowserHTTPAuthenticationSession.SaveCredential = { _ in },
        openModifiedLink: @escaping (URLRequest, UUID, Bool) -> Void = { _, _, _ in },
        openPeek: @escaping (BrowserPeekRequest) -> Void = { _ in },
        handleLinkDrag: @escaping (BrowserPeekInteractionEvent) -> Void = { _ in },
        splitLinkHost: BrowserSplitLinkHost = .unavailable,
        linkDestinationHost: BrowserLinkDestinationHost = .unavailable,
        opensExternalURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }
    ) {
        let interval = Self.lifecycleSignposter.beginInterval("Initialize Browser Page")
        defer { Self.lifecycleSignposter.endInterval("Initialize Browser Page", interval) }
        self.dialogPresenter = dialogPresenter
        self.downloadCenter = downloadCenter
        self.permissionCenter = permissionCenter
        self.hostedNotificationCenter = hostedNotificationCenter
        self.recoverNotificationSystemAuthorization =
            recoverNotificationSystemAuthorization ?? { await dialogPresenter.recoverNotificationSystemAuthorization() }
        self.serverTrustOverrides = serverTrustOverrides
        self.spaceID = spaceID
        self.profileID = profileID
        self.spaceName = spaceName
        self.corePage = corePage
        self.engineAdapter = engineAdapter
        self.mediaSessionStore = mediaSessionStore
        self.allowsCredentialAccess = allowsCredentialAccess
        sitePermissionSession = BrowserPageSitePermissionSession(
            page: engineAdapter.enginePage, permissionCenter: permissionCenter, spaceID: spaceID)
        zoomSession = BrowserPageZoomSession(
            page: corePage, profileID: profileID, defaultZoom: defaultPageZoom, url: corePage.live.documentURL)
        self.openModifiedLink = openModifiedLink
        self.openPeek = openPeek
        self.handleLinkDrag = handleLinkDrag
        self.splitLinkHost = splitLinkHost
        self.linkDestinationHost = linkDestinationHost
        let httpAuth = BrowserHTTPAuthenticationSession(
            spaceID: spaceID, allowsCredentialSaving: allowsCredentialAccess && isCredentialAccessEnabled,
            loadCredential: loadHTTPAuthenticationCredential, saveCredential: saveHTTPAuthenticationCredential)
        httpAuthenticationSession = httpAuth
        credentialSession = BrowserCredentialSession(
            spaceID: spaceID, core: downloadCenter.core, supportsAccess: allowsCredentialAccess,
            isEnabled: isCredentialAccessEnabled, httpAuthentication: httpAuth)
        navigationDecider = BrowserNavigationDecider()
        externalSchemeCoordinator = BrowserExternalSchemeCoordinator(
            spaceID: spaceID, spaceName: spaceName, permissionCenter: permissionCenter,
            prompt: { origin, destinationURL, requestedSpaceName in
                await dialogPresenter.presentExternalApplicationPermission(
                    origin: origin, destinationURL: destinationURL, spaceName: requestedSpaceName)
            },
            opensExternalURL: opensExternalURL)
        super.init()
        externalSchemeCoordinator.handedOff = { [weak self] in self?.discardEmptySurfaceIfNeeded() }
        zoomSession.apply = { [weak self] _ in
            guard let self else { return }
            self.enginePage.zoom(to: self.pageZoom)
        }
        corePage.engineMoved = { [weak self] in self?.moveToNewEngine() }
        installEngine()
        followLoading()
        autofill?.start()
    }

    private func followLoading() {
        let isLoading = withObservationTracking {
            live.isLoading
        } onChange: { [weak self] in
            Task { @MainActor in self?.followLoading() }
        }
        guard isLoading else {
            showingLoading?.cancel()
            showingLoading = nil
            if showsLoading { showsLoading = false }
            return
        }
        guard showingLoading == nil else { return }
        showingLoading = Task { [weak self] in
            guard (try? await Task.sleep(for: Self.loadingPatience)) != nil else { return }
            self?.showsLoading = true
        }
    }

    private func installEngine() {
        sitePermissionSession.siteURL = { [weak self] in self?.pageEngine.currentURL ?? self?.live.documentURL }
        sitePermissionSession.siteDecisionDidChange = { [weak self] in self?.sitePermissionDidChange($0) }
        enginePage.zoom(to: pageZoom)
        challengeSession = BrowserChallengeSession(
            evaluate: { [weak self] body, arguments, frame in
                guard let self else { return nil }
                if let scripting = self.pageEngine.contentScripting {
                    return try await scripting.callAsyncJavaScript(body, arguments: arguments, in: frame)
                }
                guard let webView = self.webKitView, let frameInfo = frame.handle as? WKFrameInfo else { return nil }
                return try await webView.callAsyncJavaScript(
                    body, arguments: arguments, in: frameInfo,
                    contentWorld: BrowserChallengeContentBridge.contentWorld)
            },
            press: { [weak self] point in await self?.press(at: point) ?? false })
        engineAdapter.attach(to: self, allowsCredentialAccess: allowsCredentialAccess)
        engineAdapter.setPrivateBrowsing(isPrivateBrowsing)
        if let mediaSessionStore {
            mediaSessionCoordinator = engineAdapter.makeMediaSessionCoordinator(for: self, store: mediaSessionStore)
        }
        if userActivityHandler != nil { engineAdapter.monitorUserActivity(for: self) }
        guard let scripting = pageEngine.contentScripting else { return }
        func install(
            _ source: String, name: String, mainFrameOnly: Bool,
            receive: @escaping @MainActor (BrowserContentMessage) -> Void
        ) {
            _ = scripting.install(
                BrowserContentScript(source: source, handlerName: name, mainFrameOnly: mainFrameOnly),
                receive: receive)
        }
        _ = scripting.install(
            BrowserContentScript(
                source: ProbeScript.stealthMainWorldScript(channelNonce: webAuthnRelayNonce),
                handlerName: "", mainFrameOnly: false, world: .page),
            receive: { _ in })
        install(
            BrowserChallengeContentBridge.source, name: BrowserChallengeContentBridge.messageHandlerName,
            mainFrameOnly: false
        ) { [weak self] message in
            self?.challengeSession?.receive(message.body, from: message.frame)
        }
        if allowsCredentialAccess {
            install(
                BrowserCredentialContentBridge.source, name: BrowserCredentialContentBridge.messageHandlerName,
                mainFrameOnly: false
            ) { [weak self] message in
                guard let self else { return }
                self.credentialSession.receive(
                    message.body, from: message.frame, topLevelURL: self.pageEngine.currentURL,
                    evaluate: self.credentialEvaluator)
            }
            install(
                ProbeScript.webAuthnIsolatedRelayScript(channelNonce: webAuthnRelayNonce), name: "ohmWebAuthn",
                mainFrameOnly: true
            ) { [weak self] message in
                let origin = ProbeScript.originString(
                    scheme: message.frame.securityProtocol, host: message.frame.host, port: message.frame.port)
                self?.receiveWebAuthnMessage(message.body, isMainFrame: message.frame.isMainFrame, senderOrigin: origin)
            }
        }
        _ = scripting.install(Self.noteScript) { [weak self] message in
            guard message.frame.isMainFrame else { return }
            self?.receiveNoteMessage(message.body) { body, arguments in
                try await scripting.callAsyncJavaScript(body, arguments: arguments, in: message.frame)
            }
        }
        if !pageEngine.reportsFirstPaint {
            _ = scripting.install(BrowserFirstPaintContentBridge.script) { [weak self] message in
                guard message.frame.isMainFrame else { return }
                self?.receive(BrowserPageContentPainted())
            }
        }
        cosmeticFilters = BrowserCosmeticFilterSession(
            core: downloadCenter.core, spaceID: spaceID, picker: elementPicker,
            siteURL: { [weak self] in self?.pageEngine.currentURL ?? self?.live.documentURL },
            evaluate: { body, arguments, frame in
                try await scripting.callAsyncJavaScript(body, arguments: arguments, in: frame)
            })
        install(
            BrowserCosmeticFilterContentBridge.source, name: BrowserCosmeticFilterContentBridge.messageHandlerName,
            mainFrameOnly: false
        ) { [weak self] message in
            self?.cosmeticFilters?.receive(message.body, from: message.frame)
        }
    }

    // MARK: - Actions - Navigation

    func load(_ request: URLRequest) {
        if pageEngine.reportsNavigationState, request.url != nil {
            zoomSession.prepareForNavigation(to: request.url)
            engineAdapter.reporter?.heading(to: request.url)
            webContentFailureMessage = nil
            pageEngine.load(request)
            return
        }
        appInitiatedURL = request.url
        prepareForNavigation(to: request.url)
        pageEngine.load(request)
    }

    var interactionState: Data? {
        pageEngine.registration.supports(.interactionState) ? enginePage.savedHistory() : nil
    }

    @discardableResult
    func restoreInteractionState(_ state: Data, expecting url: URL) -> Bool {
        guard pageEngine.registration.supports(.interactionState), !isAwaitingPopupNavigation, !wasOpenedAsPopup
        else { return false }
        appInitiatedURL = url
        prepareForNavigation(to: url)
        guard enginePage.restoreHistory(state, expecting: url) else {
            engineAdapter.reporter?.interrupted()
            return false
        }
        return true
    }

    func monitorUserActivity(_ handler: @escaping () -> Void) {
        userActivityHandler = handler
        engineAdapter.monitorUserActivity(for: self)
    }

    func styleVisitedLinks(history: [HistoryEntryState]) async {
        await engineAdapter.styleVisitedLinks(history: history)
    }

    func stopMonitoringUserActivity() { userActivityHandler = nil }
    func awaitInputSincePresented() { awaitsInputSincePresented = true }

    func updateNavigationContext(tab: BrowserPageTab) {
        let previousTitle = navigationContext?.title
        let shouldRefreshIcon =
            tab.state.iconMode.followsPage && !tab.hasCurrentAutomaticFavicon && live.url != nil && !live.isLoading
        let iconChanged =
            faviconData != tab.displayFaviconData || navigationContext?.iconMode != tab.state.iconMode
            || navigationContext?.tabID != tab.id
        if iconChanged {
            faviconSession?.invalidate()
            faviconData = tab.displayFaviconData
        }
        let nextContext = BrowserPageNavigationContext(tab: tab.state, spaceID: spaceID, profileID: profileID)
        let contextChanged = navigationContext != nextContext
        navigationContext = nextContext
        if contextChanged || iconChanged {
            linkDrag?.contextDidChange()
            autofill?.reportFilledSecrets()
        }
        if previousTitle != nextContext.title { mediaSessionCoordinator?.ownerTitleDidChange() }
        if shouldRefreshIcon { refreshFavicon() }
    }

    func release(keepingState: Bool) {
        tearDown()
        corePage.release(keepingState: keepingState)
    }

    /// Ends a page already unloaded by the core under memory pressure.
    func unloaded() {
        tearDown()
        corePage.unloaded()
    }

    private func tearDown() {
        showingLoading?.cancel()
        showingLoading = nil
        noteFollowing?.cancel()
        noteFollowing = nil
        enginePlacement?.cancel()
        enginePlacement = nil
        topColor.cancel()
        failureCapture = nil
        engineCover = nil
        engineDeparture = nil
        faviconData = nil
        sharingPicker = nil
        printOperation = nil
        cosmeticFilters = nil
        sitePermissionRequests.endPresentation()
        translation.reset()
        fileUploadAccess.invalidate()
        userActivityHandler = nil
        linkContextCapture.clear()
        tearDownEngine()
    }

    private func tearDownEngine() {
        autofill?.hide()
        faviconSession?.stop()
        readerModeSession?.invalidate()
        linkHover?.detach()
        linkDrag?.detach()
        focusRestorationStorage?.invalidate()
        focusRestorationStorage = nil
        mediaSessionCoordinator?.prepareForRemoval()
        pictureInPicture?.invalidate()
        sitePermissionSession.resetMediaGrants()
        webKitAdapter?.webKitPage.resetAutomaticDownloads()
        removeWebNotifications()
        engineAdapter.detach(from: self)
        mediaSessionCoordinator = nil
    }

    private func moveToNewEngine() {
        guard let hosted = corePage.movedHost(from: pageEngine.registration.kind) else { return }
        let adapter = hosted.makeDesktopAdapter()
        translation.reset()
        linkContextCapture.clear()
        findSession.dismiss(using: enginePage)
        let cover = coverForMove()
        tearDownEngine()
        engineAdapter = adapter
        sitePermissionSession = BrowserPageSitePermissionSession(
            page: adapter.enginePage, permissionCenter: permissionCenter, spaceID: spaceID)
        engineInfoBars = []
        isRegionCapturePresented = false
        minimizedInfoBarIDs = []
        webContentFailureMessage = nil
        credentialState.passwordsHandledElsewhere = false
        hasPaintedContent = false
        engineMoveDocument = committedNavigationCount
        estimatedProgress = 0
        themeColor = nil
        sampledTopColor = nil
        hasSampledTop = false
        blockedRequests.startDocument()
        arriveOnNewEngine(under: cover)
        installEngine()
    }

    func setPrivateBrowsing(_ isPrivate: Bool) {
        isPrivateBrowsing = isPrivate
        engineAdapter.setPrivateBrowsing(isPrivate)
    }

    func retryAfterProcessFailure() {
        webContentFailureMessage = nil
        enginePage.reload(bypassingCache: false)
    }

    // MARK: - Actions - Find and developer tools

    func presentFind() { findSession.present(hasLoadedPage: live.url != nil) }

    @discardableResult
    func showWebInspector() -> Bool {
        enginePage.isInspected ? enginePage.closeInspector() : enginePage.openInspector()
    }

    func beginRegionCapture() {
        guard canCapture, !isRegionCapturePresented else { return }
        failureCapture = showsFailure ? failureSnapshot() : nil
        isRegionCapturePresented = true
    }

    func cancelRegionCapture() {
        isRegionCapturePresented = false
        failureCapture = nil
    }

    func toggleRegionCapture() {
        if isRegionCapturePresented { cancelRegionCapture() } else { beginRegionCapture() }
    }

    func invalidateFindDocument() { findSession.invalidateDocument() }

    func dismissFind() {
        findSession.dismiss(using: enginePage)
        focusRestoration.requestPageFocus()
    }

    func find(_ query: String, direction: BrowserFindDirection = .forward) {
        findSession.find(query, direction: direction, using: enginePage)
    }

    func findAgain(_ direction: BrowserFindDirection) {
        findSession.findAgain(direction, hasLoadedPage: live.url != nil, using: enginePage)
    }

    // MARK: - Actions - Agents

    @ObservationIgnored weak var agentDesk: OhmPageDesk?

    /// Runs `act` with credential suggestions closed until the engine finishes delivering its input.
    func whileAgentActs<Value, Failure: Error>(
        _ act: () async throws(Failure) -> Value
    ) async throws(Failure) -> Value {
        agentDocument = committedNavigationCount
        let input = await credentialSession.beginAgentInput(
            evaluate: credentialEvaluator, inMainFrame: credentialMainFrameEvaluator)
        let result: Result<Value, Failure>
        do throws(Failure) {
            result = .success(try await act())
        } catch {
            result = .failure(error)
        }
        let enginePage = enginePage
        Task { @MainActor [weak self] in
            await enginePage.inputsDelivered()
            guard let self else { return }
            await credentialSession.endAgentInput(
                input, evaluate: credentialEvaluator, inMainFrame: credentialMainFrameEvaluator)
        }
        return try result.get()
    }

    // MARK: - Actions - Reader and info bars

    func refreshReaderModeAvailability() async { await readerModeSession?.refreshAvailability() }
    func toggleReaderMode() { readerModeSession?.toggle() }
    func restoreMinimizedInfoBars() { minimizedInfoBarIDs = [] }

    // MARK: - Actions - Credentials

    @ObservationIgnored private(set) lazy var autofill: BrowserPageAutofill? =
        allowsCredentialAccess ? BrowserPageAutofill(page: self) : nil

    func setPasswordsHandledByExtension(_ handled: Bool) {
        credentialState.passwordsHandledElsewhere = handled
        guard handled, Self.spacesToldOfPasswordExtension.insert(spaceID).inserted else { return }
        BrowserNoticeCenter.shared.post(.passwordsLeftToExtension)
    }

    /// Installs the main-world WebAuthn relay bridge (idempotent per document, direct `.page` eval bypasses CSP).
    func installWebAuthnPageBridgeIfNeeded() async {
        guard allowsCredentialAccess, !isPrivateBrowsing, pageEngine.contentScripting != nil else { return }
        let script = ProbeScript.webAuthnMainWorldRelayBridgeScript(channelNonce: webAuthnRelayNonce)
        _ = await enginePage.evaluate(script, in: .page, timeout: .seconds(5))
    }

    var credentialEvaluator: BrowserCredentialSession.Evaluate? {
        guard let scripting = pageEngine.contentScripting else { return engineAdapter.credentialEvaluator }
        return { try await scripting.callAsyncJavaScript($0, arguments: $1, in: $2) }
    }

    var credentialMainFrameEvaluator: BrowserCredentialSession.EvaluateInMainFrame? {
        guard let scripting = pageEngine.contentScripting else { return engineAdapter.credentialMainFrameEvaluator }
        return { try await scripting.callAsyncJavaScriptInMainFrame($0, arguments: $1) }
    }

    var pressesThroughEngine: Bool { pageEngine.contentScripting != nil }

    func press(at point: CGPoint) async -> Bool {
        await enginePage.deliver(.click(at: PagePoint(x: point.x, y: point.y)), timeout: .seconds(5))?.delivered == true
    }

    var translationDocument: BrowserTranslationDocument? { engineAdapter.translationDocument }

    // MARK: - Actions - Sharing and export

    private func failureSnapshot() -> NSImage? {
        guard let root = nativeView.window?.contentView else { return nil }
        let frame = nativeView.convert(nativeView.bounds, to: root)
        guard !frame.isEmpty, let bitmap = root.bitmapImageRepForCachingDisplay(in: frame) else { return nil }
        root.cacheDisplay(in: frame, to: bitmap)
        let image = NSImage(size: frame.size)
        image.addRepresentation(bitmap)
        return image
    }

    func sharePage() {
        guard let url = linkToCopy?.url else { return }
        let picker = NSSharingServicePicker(items: [url])
        picker.delegate = self
        sharingPicker = picker
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.sharePickerDelay)
            guard let self, self.nativeView.window != nil, self.sharingPicker === picker else { return }
            let anchor = NSRect(
                x: self.nativeView.bounds.maxX - 1, y: self.nativeView.bounds.maxY - 1, width: 1, height: 1)
            picker.show(relativeTo: anchor, of: self.nativeView, preferredEdge: .minY)
        }
    }

    func printPage() {
        guard !preparingPrint, printOperation == nil, live.url != nil, let window = nativeView.window else { return }
        let printInfo = NSPrintInfo.shared.copy() as? NSPrintInfo ?? NSPrintInfo.shared
        let jobTitle = live.title.isEmpty ? live.documentURL?.host() ?? ProductIdentity.name : live.title
        preparingPrint = true
        Task { [weak self, weak window] in
            guard let self else { return }
            defer { preparingPrint = false }
            guard let window else { return }
            do {
                let operation = try await printOperation(with: printInfo)
                guard nativeView.window === window, window.isVisible else { return }
                operation.jobTitle = jobTitle
                printOperation = operation
                operation.runModal(
                    for: window, delegate: self,
                    didRun: #selector(printOperationDidRun(_:success:contextInfo:)), contextInfo: nil)
            } catch {
                guard window.isVisible else { return }
                Self.postFailureNotice("The page couldn’t be printed.", error: error)
            }
        }
    }

    private func printOperation(with info: NSPrintInfo) async throws -> NSPrintOperation {
        if let operation = (pageEngine as? any BrowserPrintingPageEngine)?.printOperation(with: info) {
            return operation
        }
        guard let document = PDFDocument(data: try await pdfData()),
            let operation = document.printOperation(for: info, scalingMode: .pageScaleToFit, autoRotate: true)
        else { throw BrowserPageExportError.renderingFailed("The page could not be prepared for printing.") }
        return operation
    }

    func pdfData() async throws -> Data {
        guard live.url != nil else { throw BrowserPageExportError.pageUnavailable }
        if let document = try await shownPDFDocument() { return document }
        return try await enginePage.export(.pdf)
    }

    func shownPDFDocument(running run: (@MainActor (String) async throws -> Any?)? = nil) async throws -> Data? {
        let scripting = pageEngine.contentScripting
        guard
            let run = run ?? scripting.map({ s in { try await s.callAsyncJavaScriptInMainFrame($0, arguments: [:]) } })
        else { return nil }
        let documentURL = live.documentURL
        guard
            let answer = try await run(
                "const limit = \(Self.maximumShownPDFDocumentBytes);\n" + Self.shownPDFDocumentScript)
                as? [String: Any],
            answer["isPDF"] as? Bool == true
        else { return nil }
        var document: Data?
        if live.documentURL == documentURL {
            if let encoded = answer["data"] as? String {
                document = Data(base64Encoded: encoded)
            } else if let documentURL, documentURL.isFileURL {
                document = try? await Task.detached(priority: .userInitiated) { try Data(contentsOf: documentURL) }
                    .value
            }
        }
        guard let document, PDFDocument(data: document) != nil else {
            throw BrowserPageExportError.renderingFailed("The PDF couldn’t be read.")
        }
        return document
    }

    func exportPDF() {
        exportDocument(
            allowedContentTypes: [.pdf], suggestedFilename: live.suggestedFilename(pathExtension: "pdf"),
            title: String(localized: "Export Page as PDF"), prompt: String(localized: "Export"),
            errorSummary: "The page couldn’t be exported."
        ) { try await $0.pdfData() }
    }

    func webArchiveData() async throws -> Data {
        guard live.url != nil else { throw BrowserPageExportError.pageUnavailable }
        return try await enginePage.export(pageEngine.registration.archiveFormat.exportFormat)
    }

    func exportWebArchive() {
        let format = pageEngine.registration.archiveFormat
        exportDocument(
            allowedContentTypes: [format.contentType],
            suggestedFilename: live.suggestedFilename(pathExtension: format.pathExtension),
            title: String(localized: "Save Page as Web Archive"), prompt: String(localized: "Save"),
            errorSummary: "The page couldn’t be saved as a web archive."
        ) { try await $0.webArchiveData() }
    }

    private func exportDocument(
        allowedContentTypes: [UTType], suggestedFilename: String, title: String, prompt: String, errorSummary: String,
        load: @escaping @MainActor (BrowserPage) async throws -> Data
    ) {
        guard let window = nativeView.window, live.url != nil else { return }
        Task { [weak self, weak window] in
            guard let self, let window else { return }
            do {
                let data = try await load(self)
                let panel = NSSavePanel()
                panel.allowedContentTypes = allowedContentTypes
                panel.canCreateDirectories = true
                panel.nameFieldStringValue = suggestedFilename
                panel.title = title
                panel.prompt = prompt
                guard await panel.beginSheetModal(for: window) == .OK, let destinationURL = panel.url else { return }
                try await Task.detached(priority: .userInitiated) {
                    try data.write(to: destinationURL, options: .atomic)
                }
                .value
            } catch {
                Self.postFailureNotice(errorSummary, error: error)
            }
        }
    }

    @objc private func printOperationDidRun(
        _ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?
    ) {
        if printOperation === operation { printOperation = nil }
    }

    // MARK: - Actions - Navigation state

    func prepareForNavigation(to url: URL?) {
        zoomSession.prepareForNavigation(to: url)
        linkDrag?.cancel()
        isRegionCapturePresented = false
        elementPicker.finish()
        if let url, let webKit = webKitAdapter {
            webKit.contentRuleSession.navigating(to: url, in: webKit.webView)
            if webKit.ownsUserContentController {
                scriptlets.navigating(to: url, in: webKit.webView.configuration.userContentController)
            }
        }
        sitePermissionSession.resetMediaGrants()
        sitePermissionRequests.cancelAll()
        translation.reset()
        readerModeSession?.invalidate()
        pictureInPicture?.invalidate()
        linkHover?.beginNavigation()
        focusRestoration.invalidate()
        mediaSessionCoordinator?.prepareForNavigation()
        beginBlockedPopupNavigation()
        synchronizePopupPermission(for: url)
        faviconSession?.invalidate()
        topColor.cancel()
        engineAdapter.reporter?.heading(to: url)
        linkContextCapture.clear()
    }

    private func awaitFirstPaint() {
        guard !hasPaintedContent else { return }
        Task { [weak self] in
            try? await Task.sleep(for: Self.firstPaintWaitLimit)
            self?.hasPaintedContent = true
        }
    }

    // MARK: - Actions - Engine observations

    func receive(_ event: any BrowserPageEngineEvent) { event.apply(to: self) }

    // MARK: - Actions - Site permissions

    private func sitePermissionDidChange(_ permission: SitePermission) {
        if permission == .popups { synchronizePopupPermission() }
        if permission == .notifications { removeWebNotificationsNoLongerShown() }
        engineAdapter.sitePermissionDidChange(permission, on: self)
    }

    // MARK: - Actions - History availability

    func completeBackSwipeFallback() {
        guard canUseBackSwipeFallback else { return }
        goBack()
    }

    func refreshNavigationState() {
        guard !pageEngine.reportsNavigationState else { return }
        synchronizeNavigationHistory()
        engineAdapter.reporter?.stateChanged()
    }

    var navigationReporter: EnginePageReporter? { engineAdapter.reporter }

    // MARK: - Actions - Failure notices

    private static func postFailureNotice(_ summary: String, error: Error) {
        BrowserNoticeCenter.shared.post(
            BrowserNotice(message: "\(summary) \(error.localizedDescription)", systemImage: "exclamationmark.triangle"))
    }

    // MARK: - Actions - Title and favicon

    func refreshFavicon() {
        guard navigationContext?.iconMode.followsPage == true, pageEngine.currentURL != nil else { return }
        if let faviconSession { faviconSession.refresh() } else { enginePage.refreshIcon() }
    }
}

extension BrowserPage: BrowserStoreFirstObservable {}
