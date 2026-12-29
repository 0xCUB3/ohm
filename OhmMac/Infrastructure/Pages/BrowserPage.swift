import AppKit
import Dispatch
import Foundation
import Observation
import OhmCore
import OhmPageProbe
import PDFKit
import UniformTypeIdentifiers
import WebKit
import os

/// The Find pasteboard, where every app on the Mac keeps the last query.
@MainActor
final class BrowserFindPasteboard: BrowserSharedFindQuery {
    // MARK: - Variables

    private let pasteboard: NSPasteboard
    /// The pasteboard as this last read or wrote it, or nil before it did either.
    private var seenChange: Int?

    var incoming: String? {
        guard pasteboard.changeCount != seenChange else { return nil }
        return pasteboard.string(forType: .string)?.nilIfEmpty
    }

    // MARK: - Initializers

    init(_ pasteboard: NSPasteboard = NSPasteboard(name: .find)) {
        self.pasteboard = pasteboard
    }

    // MARK: - Actions - Sharing

    func share(_ query: String) {
        pasteboard.clearContents()
        pasteboard.setString(query, forType: .string)
        markSeen()
    }

    func markSeen() { seenChange = pasteboard.changeCount }
}

@Observable
@MainActor
final class BrowserPage: NSObject, BrowserMediaSessionCommandEndpoint {
    // MARK: - Types

    /// The person pointing at elements for Ask, and the session their picker answers to.
    private struct ElementPicking {
        let task: Task<Void, Never>
        let session: UUID
    }

    /// A place in the console messages and requests the engine page keeps.
    struct DevActivityPlace {
        var message: Int64 = 0
        var request: Int64 = 0
    }

    /// What the person did with an element they reached from the page's menu, for the window to hand to Ask.
    enum ElementForAsk: Equatable {
        case picked(BrowserAskElement)
        /// They took back the picked element with this ID.
        case takenBack(UUID)
    }

    /// The distinct errors a local dev page's document met, oldest first, read as far as the last messages and
    /// requests here.
    struct DevErrors {
        // MARK: - Types

        private struct Found {
            /// What tells it from another, without any credential.
            let text: String
            let headline: String
            let sourceLine: String?
            let detail: String
            /// The request that failed, or nil for a console error.
            let request: Int64?
            var at: Date
        }

        // MARK: - Static Variables

        private static let maximumBytes = 512
        private static let maximumDetails = 8

        // MARK: - Variables

        private var read: DevActivityPlace
        private var found: [Found] = []
        private var oldest = 0
        private var ordered: [Found] {
            oldest == 0 ? found : Array(found[oldest...] + found[..<oldest])
        }
        /// The errors the person wants to hear no more of, on this document and those after it.
        private var dismissed: [String]

        /// What is left to fix, or nil when nothing is.
        var summary: PageDevToolsErrorSummary? {
            let hidden = Set(dismissed)
            let left = ordered.filter { !hidden.contains($0.text) }
            guard let first = left.first else { return nil }
            let console = left.filter { $0.request == nil }
            return PageDevToolsErrorSummary(
                consoleErrors: console.count,
                hydrationErrors: console.count { PageDevToolsScript.isHydrationError($0.text) },
                failedRequests: left.count - console.count, headline: first.headline, sourceLine: first.sourceLine,
                details: left.prefix(Self.maximumDetails).map(\.detail))
        }

        // MARK: - Initializers

        init(read: DevActivityPlace = .init(), after earlier: DevErrors? = nil) {
            (self.read, dismissed) = (read, earlier?.dismissed ?? [])
        }

        // MARK: - Actions

        mutating func dismiss() {
            let recent = ordered.map(\.text)
            let current = Set(recent)
            dismissed.removeAll(where: current.contains)
            dismissed.append(contentsOf: recent)
            dismissed = Array(dismissed.suffix(PageDevToolsScript.maxTelemetryEntries))
        }

        /// Takes what `console` and `network` hold since the last time, of a page at `origin`. Requests of other
        /// origins and those the page canceled are no errors of its own.
        mutating func take(_ console: PageConsoleLog, _ network: PageNetworkLog, origin: String?, secrets: [String]) {
            let (updated, repeats) = (console.lastHotUpdate ?? .distantPast, network.repeats)
            // What the new code fixed is gone, and so is a request its own hook told of since.
            if updated != .distantPast || !repeats.isEmpty {
                found = ordered.filter { $0.at >= updated && $0.request.map(repeats.contains) != true }
                oldest = 0
            }
            for message in console.messages where message.sequence > read.message && message.level == .error {
                let line = message.line > 0 ? ":\(message.line)" : ""
                let place = message.source.map { "(\(PageDevToolsScript.sanitizeAddress($0))\(line))" }
                add(
                    message.text, detailed: place,
                    sourceLine: PageDevToolsScript.sourceLine(of: message.source, line: message.line),
                    at: message.at, since: updated, secrets: secrets)
            }
            for request in network.requests
            where request.sequence > read.request && !repeats.contains(request.sequence)
                && (request.failure != nil || request.status >= 500)
            {
                let failure = request.failure?.lowercased() ?? ""
                guard !failure.contains("abort"), !failure.contains("cancel"), let url = URL(string: request.url),
                    ProbeScript.originString(for: url)?.lowercased() == origin
                else { continue }
                let method = request.method.isEmpty ? "GET" : request.method.uppercased()
                let answer = request.status > 0 ? "\(request.status)" : "failed"
                add(
                    "\(method) \(answer) \(PageDevToolsScript.sanitizeAddress(request.url))",
                    headline: "\(method) \(url.path) → \(answer)",
                    detailed: request.failure.map { "(\($0))" }, request: request.sequence,
                    at: request.started.addingTimeInterval(request.duration / 1000), since: updated, secrets: secrets)
            }
            read.message = console.messages.last?.sequence ?? read.message
            read.request = network.requests.last?.sequence ?? read.request
        }

        private mutating func add(
            _ error: String, headline: String? = nil, detailed place: String?, sourceLine: String? = nil,
            request: Int64? = nil, at date: Date, since updated: Date, secrets: [String]
        ) {
            func clean(_ text: String) -> String {
                var safe = SecretRedactor.redact(text, knownSecrets: secrets)
                if !secrets.isEmpty, let decoded = safe.removingPercentEncoding, decoded != safe {
                    let redacted = SecretRedactor.redact(decoded, knownSecrets: secrets)
                    if redacted != decoded { safe = redacted }
                }
                return PageDevToolsScript.truncateUTF8(
                    safe.trimmingCharacters(in: .whitespacesAndNewlines), maxBytes: Self.maximumBytes)
            }
            let text = clean(error)
            guard !text.isEmpty, date >= updated else { return }
            if let known = found.firstIndex(where: { $0.text == text }) {
                found[known].at = date
                return
            }
            let entry = Found(
                text: text, headline: PageDevToolsScript.headline(of: headline.map(clean) ?? text),
                sourceLine: sourceLine.map(clean),
                detail: (text.split(whereSeparator: \.isWhitespace).map(String.init)
                    + [place.map(clean)].compactMap(\.self)).joined(separator: " "),
                request: request, at: date)
            if found.count < PageDevToolsScript.maxTelemetryEntries {
                found.append(entry)
            } else {
                found[oldest] = entry
                oldest = (oldest + 1) % found.count
            }
        }
    }

    // MARK: - Static Variables

    @ObservationIgnored private static let pickingLimit: Duration = .seconds(600)
    @ObservationIgnored private static let inspectionLimit: Duration = .seconds(5)
    @ObservationIgnored private static let pictureLimit: Duration = .seconds(1)
    /// The folder on this Mac a Space's chat works in, which whoever has the chats sets.
    @ObservationIgnored static var askFolder: @MainActor (_ spaceID: UUID) -> String? = { _ in nil }
    @ObservationIgnored static let lifecycleSignposter = DiagnosticLog.webKitLifecycle.signposter
    @ObservationIgnored private static let sharePickerDelay: Duration = .milliseconds(100)
    @ObservationIgnored private static let firstPaintWaitLimit: Duration = .milliseconds(800)
    @ObservationIgnored private static let loadingPatience: Duration = .milliseconds(150)
    @ObservationIgnored private static var spacesToldOfPasswordExtension: Set<UUID> = []
    @ObservationIgnored private static let pdfMagic = Data("%PDF-".utf8)
    @ObservationIgnored private static let livePages = NSHashTable<BrowserPage>.weakObjects()
    @ObservationIgnored private static var pressureSource: (any DispatchSourceMemoryPressure)?
    /// Fetches a main-frame PDF from cache (or returns `{ isPDF: true, tooLarge: true }` for oversized docs).
    @ObservationIgnored private static let shownPDFDocumentScript = """
        const limit = 25165824;
        if (document.contentType !== "application/pdf") return { isPDF: false };
        try {
          const response = await fetch(location.href, { cache: "force-cache", credentials: "include" });
          if (!response.ok) return { isPDF: true };
          const length = Number(response.headers.get("content-length") || "0");
          if (length > limit) return { isPDF: true, tooLarge: true };
          const bytes = new Uint8Array(await response.arrayBuffer());
          if (bytes.length > limit) return { isPDF: true, tooLarge: true };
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
        guard live.canGoBack, live.failure == nil, let surface = view.superview as? BrowserWebHostView,
            surface.presentation == .presented, surface.window?.isVisible == true, !view.isHiddenOrHasHiddenAncestor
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
    /// What waits on the page's state, each with what it waits for.
    @ObservationIgnored private var navigationWaiters: [UUID: (isMet: () -> Bool, resume: (Bool) -> Void)] = [:]
    var faviconData: Data?
    var themeColor: NSColor?
    @ObservationIgnored private(set) lazy var blockedRequests = BrowserBlockedRequests(page: corePage)
    var sampledTopColor: NSColor?
    var hasSampledTop = false
    @ObservationIgnored private(set) lazy var topColor = BrowserTopColorSampler(page: self)
    var committedNavigationCount = 0 {
        didSet {
            guard committedNavigationCount > oldValue else { return }
            noteNavigationCommitted(to: pageEngine.currentURL ?? live.documentURL)
            if !hasPaintedContent { awaitFirstPaint() }
            placeAfterMove()
            cancelElementPicking()
            devDocumentDidCommit(at: pageEngine.currentURL ?? live.documentURL)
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
    var findUnnumberedTotal: Int? { findSession.unnumberedTotal }
    var findFocusRequest: Int { findSession.focusRequest }
    var findFocusesQueryField: Bool { findSession.focusesQueryField }
    var canFindAgain: Bool { findSession.canFindAgain }
    var pageZoom: CGFloat { zoomSession.factor }
    let zoomSession: BrowserPageZoomSession
    let translation = BrowserPageTranslation()
    @ObservationIgnored var noteFollowing: Task<Void, Never>?
    @ObservationIgnored var noteFollowingPath: String?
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
    @ObservationIgnored lazy var systemConsent: any BrowserSystemConsenting = BrowserRecoveringConsent(
        BrowserSystemConsent(
            location: { [weak self] in await self?.systemAuthorizesLocation() ?? false },
            notifications: { [weak self] in await self?.authorizedForSystemNotifications(requestIfNeeded: true) ?? false
            })
    ) { [weak self] device in
        guard let self, let window = nativeView.window, window.isVisible else { return }
        await dialogPresenter.recoverCapture(device, on: window)
    }
    @ObservationIgnored let serverTrustOverrides: BrowserServerTrustOverrideStore
    @ObservationIgnored let spaceID: UUID
    @ObservationIgnored var cosmeticFilters: BrowserCosmeticFilterSession?
    @ObservationIgnored var challengeSession: BrowserChallengeSession?
    @ObservationIgnored let elementPicker = BrowserElementPicker()
    private var elementPicking: ElementPicking?
    /// Whether the person is pointing at an element for Ask.
    var isPickingElement: Bool { elementPicking != nil }
    /// The element the person asked about from the page's menu, or took back, which the window hands to Ask.
    var elementForAsk: ElementForAsk?
    /// The passage the person asked about from the page's menu, which the window hands to Ask.
    var selectionForAsk: BrowserAskPageContext?
    @ObservationIgnored private var devErrors = DevErrors()
    @ObservationIgnored private var committedURL: URL?
    /// The engine page whose activity is kept for being a local dev page.
    @ObservationIgnored private var devObservedPageID: UUID?
    /// Where the activity of the local dev page's document starts, after all that earlier ones left.
    @ObservationIgnored private(set) var devDocumentStart = DevActivityPlace()
    @ObservationIgnored private var followsAskAccess = false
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
    @ObservationIgnored private let findSession = BrowserFindSession(shared: BrowserFindPasteboard())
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
    @ObservationIgnored private let webAuthnRelayNonce = UUID().uuidString.replacingOccurrences(of: "-", with: "")
    @ObservationIgnored var isWebAuthnRequestInFlight = false
    @ObservationIgnored var explainedPasskeyDocument: Int?
    @ObservationIgnored var agentDocument: Int?
    @ObservationIgnored var isWatchedRemotely = false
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
        corePage: CorePage, engine engineAdapter: any BrowserPageEngineAdapter, dialogPresenter: BrowserDialogPresenter,
        downloadCenter: BrowserDownloadCenter, permissionCenter: BrowserSitePermissionCenter,
        hostedNotificationCenter: (any BrowserHostedWebNotificationCentering)? = nil,
        recoverNotificationSystemAuthorization: (@MainActor () async -> Void)? = nil,
        serverTrustOverrides: BrowserServerTrustOverrideStore = BrowserServerTrustOverrideStore(),
        mediaSessionStore: BrowserMediaSessionStore? = nil, spaceID: UUID, profileID: UUID, spaceName: String,
        allowsCredentialAccess: Bool = true, isCredentialAccessEnabled: Bool = true,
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
            }, opensExternalURL: opensExternalURL)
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
        Self.livePages.add(self)
        Self.startPressureMonitorIfNeeded()
    }

    private static func startPressureMonitorIfNeeded() {
        guard pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                guard let source = Self.pressureSource,
                    source.data.contains(.warning) || source.data.contains(.critical)
                else { return }
                for page in livePages.allObjects {
                    if !page.isRegionCapturePresented || page.nativeView.window?.isVisible != true
                        || page.nativeView.isHiddenOrHasHiddenAncestor
                    {
                        page.failureCapture = nil
                    }
                }
            }
        }
        pressureSource = source
        source.resume()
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
                BrowserContentScript(source: source, handlerName: name, mainFrameOnly: mainFrameOnly), receive: receive)
        }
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
            evaluate: { try await scripting.callAsyncJavaScript($0, arguments: $1, in: $2) })
        install(
            BrowserCosmeticFilterContentBridge.source, name: BrowserCosmeticFilterContentBridge.messageHandlerName,
            mainFrameOnly: false
        ) { [weak self] message in self?.cosmeticFilters?.receive(message.body, from: message.frame) }
    }

    // MARK: - Actions - Navigation

    func load(_ request: URLRequest) {
        if pageEngine.reportsNavigationState, request.url != nil {
            zoomSession.prepareForNavigation(to: request.url)
            engineAdapter.reporter?.heading(to: request.url)
            webContentFailureMessage = nil
        } else {
            appInitiatedURL = request.url
            prepareForNavigation(to: request.url)
        }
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
        cancelNoteFollowing()
        enginePlacement?.cancel()
        enginePlacement = nil
        topColor.cancel()
        failureCapture = nil
        engineCover = nil
        engineDeparture = nil
        faviconData = nil
        sharingPicker = nil
        printOperation = nil
        cancelElementPicking()
        elementForAsk = nil
        selectionForAsk = nil
        sitePermissionRequests.endPresentation()
        translation.reset()
        fileUploadAccess.invalidate()
        userActivityHandler = nil
        linkContextCapture.clear()
        tearDownEngine()
    }
    private func tearDownEngine() {
        // A session sends its answers through the engine that received the
        // request. WebKit creates the next one on its first message.
        cosmeticFilters = nil
        cancelNoteFollowing()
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
        cancelElementPicking()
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
        findSession.sharesQuery = !isPrivate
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
    func toggleRegionCapture() { if isRegionCapturePresented { cancelRegionCapture() } else { beginRegionCapture() } }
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
    /// Makes the text selected on the page the query to find next, and answers whether any was.
    func useSelectionForFind() async -> Bool {
        guard let text = try? await OrbitPageSelection.read(in: self)?.text else { return false }
        findSession.adopt(text, using: enginePage)
        return true
    }

    // MARK: - Actions - Agents

    /// The desk of the agent at work here, gone once its turn ends.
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

    // MARK: - Actions - Local dev pages

    /// Whether Ask may look at the page: AI is on, and the page is neither private nor in a locked Space.
    var isOpenToAsk: Bool {
        guard OhmAIFeatures.shared.isEnabled, !isPrivateBrowsing, let access = linkDestinationHost.spaceAccess,
            let browser = linkDestinationHost.browser, !browser.isPrivateBrowsing,
            let space = browser.spaceModel(spaceID)
        else { return false }
        return !access.isLocked(space)
    }

    /// Keeps the page's console and network activity while it shows a local dev page Ask may look at, and only then.
    /// An agent's own watch goes on wherever the page goes.
    private func observeDevActivity(at url: URL?) {
        let enginePage = enginePage
        let isLocal = !isPrivateBrowsing && PageDevToolsScript.isLoopbackDevOrigin(url)
        if isLocal, followAskAccess() {
            if enginePage.observeActivity(true) { devObservedPageID = enginePage.id }
        } else if devObservedPageID == enginePage.id {
            devObservedPageID = nil
            devErrors = DevErrors()
            devDocumentStart = DevActivityPlace()
            if isLocal || agentDesk == nil { enginePage.observeActivity(false) }
        }
    }

    /// Answers `isOpenToAsk`, and looks again once a lock or the AI setting changes it.
    private func followAskAccess() -> Bool {
        guard !followsAskAccess else { return isOpenToAsk }
        followsAskAccess = true
        return withObservationTracking {
            isOpenToAsk
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.followsAskAccess = false
                self.observeDevActivity(at: self.committedURL)
            }
        }
    }

    /// A navigation to `url` started. A local dev page is watched from its first script, unless a site that must not
    /// see the watch still shows, and a page heading elsewhere is let go before the next document begins.
    func devNavigationDidStart(to url: URL?) {
        guard let url else { return }
        if PageDevToolsScript.isLoopbackDevOrigin(url), committedURL?.webScheme != nil,
            !PageDevToolsScript.isLoopbackDevOrigin(committedURL)
        {
            return
        }
        observeDevActivity(at: url)
    }

    /// The navigation that started came to nothing, so the page still shows the document it had.
    func devNavigationDidFail() { observeDevActivity(at: committedURL) }

    private func devDocumentDidCommit(at url: URL?) {
        committedURL = url
        observeDevActivity(at: url)
        guard PageDevToolsScript.isLoopbackDevOrigin(url) else { return }
        // What the last document met is behind it.
        devDocumentStart = DevActivityPlace(
            message: enginePage.console(after: 0).messages.last?.sequence ?? 0,
            request: enginePage.network(after: 0).requests.last?.sequence ?? 0)
        devErrors = DevErrors(read: devDocumentStart, after: devErrors)
    }

    /// The distinct errors the local dev page's document met and still has: console errors, and requests to its own
    /// origin that failed. A hot update that went through clears the ones before it. Nil when none is left, or the
    /// person dismissed them all.
    func devErrorSummary() -> PageDevToolsErrorSummary? {
        guard devObservedPageID == enginePage.id, isOpenToAsk else { return nil }
        let secrets = navigationContext.flatMap { OhmAgentVaultController.active?.recentSecrets(forTab: $0.tabID) }
        devErrors.take(
            enginePage.console(after: devDocumentStart.message), enginePage.network(after: devDocumentStart.request),
            origin: committedURL.flatMap(ProbeScript.originString(for:))?.lowercased(), secrets: secrets ?? [])
        return devErrors.summary
    }

    /// Keeps the errors found so far out of the summary, until another one comes.
    func dismissDevErrors() { devErrors.dismiss() }

    // MARK: - Actions - Selections for Ask

    /// Asks about the text selected on the page, as the page itself reads it, which leaves out fields and masked text.
    func askAboutSelection() {
        guard isOpenToAsk else { return }
        let document = committedNavigationCount
        Task { [weak self] in
            guard let self else { return }
            let selection = try? await OrbitPageSelection.read(in: self)
            guard committedNavigationCount == document, isOpenToAsk else { return }
            guard let selection else {
                BrowserNoticeCenter.shared.post(.failure(String(localized: "Couldn’t read the selected text.")))
                return
            }
            selectionForAsk = BrowserAskPageContext(
                selection: selection.text, link: linkToCopy, title: live.title, tabID: navigationContext?.tabID,
                spaceID: spaceID)
        }
    }

    // MARK: - Actions - Elements for Ask

    /// Whether the person can point at something on the page for Ask.
    var offersElements: Bool { !showsFailure && live.documentURL?.webScheme != nil && isOpenToAsk }

    /// Whether Vault has put nothing in the page, whose own scripts could read what runs beside a filled secret.
    private var isFreeOfVault: Bool {
        guard let vault = OhmAgentVaultController.active else { return true }
        guard let tabID = navigationContext?.tabID else { return false }
        return !vault.hasTrackedSecrets(forTab: tabID)
            && !vault.isVaultFilledDocument(forTab: tabID, documentToken: committedNavigationCount)
    }

    /// Whether a picture of `inspection`'s element, or its component, may be taken from the page: it still shows
    /// `document`, Ask may look at it, and neither the element nor Vault holds a secret there.
    private func mayLookCloser(at inspection: PageDevToolsInspection, in document: Int) -> Bool {
        committedNavigationCount == document && isOpenToAsk && isFreeOfVault && !inspection.isSensitive
    }

    /// Lets the person point at an element, and hands `onPick` each one they pick: one for a click, and more for as
    /// long as they hold Shift. `isPickingElement` is already false for the last. `onTakeBack` hears of each one they
    /// Shift-click again. ⌘C copies the element under the pointer for another app's agent instead.
    func pickElements(
        _ onPick: @escaping @MainActor (BrowserAskElement) -> Void,
        onTakeBack: @escaping @MainActor (_ id: BrowserAskElement.ID) -> Void
    ) {
        guard offersElements else { return }
        cancelElementPicking()
        elementPicker.finish()
        // The picker's keys go to the page.
        nativeView.window?.makeFirstResponder(nativeView)
        let session = UUID()
        let task = Task { [weak self] in
            var picks = true
            var marked: [Int: BrowserAskElement.ID] = [:]
            while picks, let self {
                let document = self.committedNavigationCount
                let pick = await self.pick(
                    PageDevToolsScript.pickElementScript(session: session), within: Self.pickingLimit)
                guard !Task.isCancelled else { return }
                if pick?.status == .takenBack {
                    if let id = pick?.mark.flatMap({ marked.removeValue(forKey: $0) }) { onTakeBack(id) }
                    continue
                }
                let element = await self.element(of: pick, in: document)
                guard !Task.isCancelled else { return }
                picks = pick?.continuePicking == true
                if !picks { self.elementPicking = nil }
                if pick == nil { self.endPicker(session) }
                guard let element, self.offersElements else { continue }
                if pick?.status == .copied {
                    self.copyForAgent(element)
                } else {
                    if let mark = pick?.mark { marked[mark] = element.id }
                    onPick(element)
                }
            }
        }
        elementPicking = ElementPicking(task: task, session: session)
    }

    /// Copies `element` for an agent outside Ohm, its source by its place in the folder Ask works in here.
    private func copyForAgent(_ element: BrowserAskElement) {
        let copied = element.located(in: Self.askFolder(spaceID)).copied(through: downloadCenter.core)
        OrbitAskMarkdownView.copyString(copied)
        BrowserNoticeCenter.shared.post(.copied)
    }

    func cancelElementPicking() {
        guard let picking = elementPicking else { return }
        elementPicking = nil
        picking.task.cancel()
        endPicker(picking.session)
    }

    /// Asks about the element at `point`, in the page's own points, or lets the person point at one.
    func askAboutElement(at point: CGPoint?) {
        guard offersElements else { return }
        Task { [weak self] in
            guard let self else { return }
            if let point {
                let document = committedNavigationCount
                let script = PageDevToolsScript.pickElementScript(atX: point.x, y: point.y)
                let pick = await pick(script, within: Self.inspectionLimit)
                if let element = await element(of: pick, in: document), offersElements {
                    elementForAsk = .picked(element)
                    element.inspection.selector.map(highlightElement)
                    return
                }
            }
            pickElements { [weak self] in
                self?.elementForAsk = .picked($0)
            } onTakeBack: { [weak self] in
                self?.elementForAsk = .takenBack($0)
            }
        }
    }

    /// Outlines the element `selector` names for a moment.
    func highlightElement(_ selector: String) {
        guard offersElements else { return }
        let enginePage = enginePage
        Task {
            _ = await enginePage.evaluate(
                "return \(PageDevToolsScript.highlightElementScript(selector: selector));", in: .agent,
                timeout: Self.inspectionLimit)
        }
    }

    private func endPicker(_ session: UUID) {
        let enginePage = enginePage
        Task {
            _ = await enginePage.evaluate(
                "return \(PageDevToolsScript.cancelPickingScript(session: session));", in: .agent,
                timeout: Self.inspectionLimit)
        }
    }

    /// What `script` answers in `world`, and the secrets Vault put in the page, to redact from it.
    private func answer(
        to script: String, in world: PageScriptWorld, within limit: Duration
    ) async -> (value: Any?, secrets: [String]) {
        let answer = await enginePage.evaluate("return await (\(script));", in: world, timeout: limit)
        let secrets = navigationContext.map { OhmAgentVaultController.active?.recentSecrets(forTab: $0.tabID) ?? [] }
        return (
            answer?.json.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) }, secrets ?? []
        )
    }

    private func pick(_ script: String, within limit: Duration) async -> PageDevToolsPick? {
        let answer = await answer(to: script, in: .agent, within: limit)
        return PageDevToolsScript.parsePick(from: answer.value, knownSecrets: answer.secrets)
    }

    private func element(of pick: PageDevToolsPick?, in document: Int) async -> BrowserAskElement? {
        guard let pick, var inspection = pick.inspection else { return nil }
        let (tabID, isSameDocument) = (navigationContext?.tabID, committedNavigationCount == document)
        let address = isSameDocument ? linkToCopy?.url?.absoluteString : nil
        // A picture can't be redacted, so none is kept unless it may be taken both before and after.
        var picture: Data?
        if pick.status == .picked, let crop = pick.crop, mayLookCloser(at: inspection, in: document) {
            picture = await self.picture(of: crop)
            if !mayLookCloser(at: inspection, in: document) { picture = nil }
        }
        if let component = await component(of: pick, in: document) { inspection = inspection.joined(with: component) }
        var element = BrowserAskElement(tabID: tabID, spaceID: spaceID, address: address, inspection: inspection)
        if let picture { element.picture = await BrowserAskAttachment(picture: picture, named: element.name) }
        return element
    }

    /// The component behind the picked element, which only the page's own world knows.
    private func component(of pick: PageDevToolsPick, in document: Int) async -> PageDevToolsInspection? {
        guard let inspection = pick.inspection, let path = pick.path, let tag = inspection.tag,
            mayLookCloser(at: inspection, in: document)
        else { return nil }
        let answer = await answer(
            to: PageDevToolsScript.frameworkScript(path: path, tag: tag), in: .page, within: Self.inspectionLimit)
        guard mayLookCloser(at: inspection, in: document) else { return nil }
        return PageDevToolsScript.parseInspection(from: answer.value, knownSecrets: answer.secrets)
    }

    /// Pictures `crop`, in the page's own points, or answers nil once that takes too long.
    private func picture(of crop: PageDevToolsBounds) async -> Data? {
        let area = CGRect(
            x: crop.x * pageZoom + contentOrigin.x, y: crop.y * pageZoom + contentOrigin.y,
            width: crop.width * pageZoom, height: crop.height * pageZoom
        ).intersection(nativeView.bounds)
        guard !area.isEmpty else { return nil }
        return await withCheckedContinuation { continuation in
            var waiting: CheckedContinuation<Data?, Never>? = continuation
            let finish: @MainActor (Data?) -> Void = {
                waiting?.resume(returning: $0)
                waiting = nil
            }
            enginePage.capture(area: area, completion: finish)
            Task {
                try? await Task.sleep(for: Self.pictureLimit)
                finish(nil)
            }
        }
    }

    // MARK: - Actions - Reader and info bars

    func refreshReaderModeAvailability() async { await readerModeSession?.refreshAvailability() }
    func toggleReaderMode() { readerModeSession?.toggle() }
    func answer(_ bar: BrowserEngineInfoBar, with response: BrowserEngineInfoBar.Response) {
        guard engineInfoBars.contains(bar) else { return }
        _ = enginePage.pages.request(
            AnswerInfoBar(pageID: enginePage.id, infoBarID: bar.id, answer: InfoBarAnswer(response)))
    }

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
    /// What `script`, the body of an async function that only reads, answers from the main document, or nil when it
    /// takes longer than `limit`. It runs in the bridges' world, so no popup meanwhile is taken for an agent's.
    func readDocument(_ script: String, within limit: Duration) async -> String? {
        guard !isPrivateBrowsing, let evaluate = credentialMainFrameEvaluator else { return nil }
        let (answers, answer) = AsyncStream.makeStream(of: String?.self)
        Task { @MainActor in
            answer.yield(try? await evaluate(script, [:]) as? String)
            answer.finish()
        }
        let expiry = Task {
            try? await Task.sleep(for: limit)
            answer.finish()
        }
        defer { expiry.cancel() }
        for await answer in answers { return answer }
        return nil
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
            let bounds = self.nativeView.bounds
            picker.show(
                relativeTo: NSRect(x: bounds.maxX - 1, y: bounds.maxY - 1, width: 1, height: 1),
                of: self.nativeView, preferredEdge: .minY)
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
        let original = live.documentURL
        if let document = try? await shownPDFDocument() { return document }
        try Task.checkCancellation()
        guard original == live.documentURL else { throw BrowserPageExportError.pageUnavailable }
        return try await enginePage.export(.pdf)
    }

    func shownPDFDocument(running run: (@MainActor (String) async throws -> Any?)? = nil) async throws -> Data? {
        let scripting = pageEngine.contentScripting
        guard
            let run = run ?? scripting.map({ s in { try await s.callAsyncJavaScriptInMainFrame($0, arguments: [:]) } })
        else { return nil }
        let documentURL = live.documentURL
        guard let answer = try await run(Self.shownPDFDocumentScript) as? [String: Any],
            answer["isPDF"] as? Bool == true
        else { return nil }
        if answer["tooLarge"] as? Bool == true { return nil }
        var document: Data?
        if live.documentURL == documentURL {
            if let encoded = answer["data"] as? String {
                document = Data(base64Encoded: encoded)
            } else if let documentURL, documentURL.isFileURL {
                document = try? await Task.detached(priority: .userInitiated) { try Data(contentsOf: documentURL) }
                    .value
            }
        }
        guard let document, document.count >= Self.pdfMagic.count, document.starts(with: Self.pdfMagic) else {
            throw BrowserPageExportError.renderingFailed("The PDF couldn’t be read.")
        }
        return document
    }

    func exportPDF() {
        exportDocument(
            allowedContentTypes: [.pdf], suggestedFilename: live.suggestedFilename(pathExtension: "pdf"),
            title: String(localized: "Export Page as PDF"), prompt: String(localized: "Export"),
            errorSummary: "The page couldn’t be exported.", load: { try await $0.pdfData() })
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
            errorSummary: "The page couldn’t be saved as a web archive.", load: { try await $0.webArchiveData() })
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
                }.value
            } catch {
                Self.postFailureNotice(errorSummary, error: error)
            }
        }
    }

    @objc private func printOperationDidRun(
        _ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?
    ) {
        guard printOperation === operation else { return }
        printOperation = nil
        if !success, operation.printInfo.jobDisposition != .cancel {
            BrowserNoticeCenter.shared.post(
                BrowserNotice(message: String(localized: "The page couldn’t be printed."), systemImage: "printer"))
        }
    }

    // MARK: - Actions - Navigation state

    func prepareForNavigation(to url: URL?) {
        zoomSession.prepareForNavigation(to: url)
        linkDrag?.cancel()
        isRegionCapturePresented = false
        elementPicker.finish()
        cancelElementPicking()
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

    // MARK: - Actions - Navigation waits

    /// Suspends until `condition` becomes true on observed page state, `timeout` elapses, or the task is cancelled.
    /// Returns whether `condition` holds when the wait ends.
    func waitUntil(timeout: Duration, _ condition: @escaping @MainActor () -> Bool) async -> Bool {
        if condition() { return true }
        guard timeout > .zero else { return false }
        let id = UUID()
        let timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            self?.finishNavigationWait(id)
        }
        defer {
            timer.cancel()
            navigationWaiters.removeValue(forKey: id)
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                navigationWaiters[id] = (condition, { continuation.resume(returning: $0) })
                observeNavigationWait(id)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finishNavigationWait(id)
            }
        }
    }

    func wakeNavigationWaiters() {
        let ids = Array(navigationWaiters.keys)
        for id in ids { finishNavigationWait(id) }
    }

    /// The page keeps what follows its changes until one comes, so that must hold neither the page nor the condition.
    private func observeNavigationWait(_ id: UUID) {
        guard let waiter = navigationWaiters[id] else { return }
        let isMet = withObservationTracking {
            waiter.isMet()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeNavigationWait(id) }
        }
        if isMet { finishNavigationWait(id) }
    }

    private func finishNavigationWait(_ id: UUID) {
        guard let waiter = navigationWaiters.removeValue(forKey: id) else { return }
        waiter.resume(waiter.isMet())
    }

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

// MARK: - Dev Activity

extension PageConsoleLog {
    /// When the last hot update that went through began, or was in place where the dev server says no more. What the
    /// page's old code did wrong is behind it.
    var lastHotUpdate: Date? {
        var (began, last): (Date?, Date?) = (nil, nil)
        for message in messages {
            switch PageDevToolsHotUpdate(message.text) {
            case .began: began = message.at
            case .applied: (last, began) = (began ?? message.at, nil)
            case nil: break
            }
        }
        return last
    }
}

extension PageNetworkLog {
    /// The sequences of the requests that only repeat another, as WebKit's resource timing repeats what a dev page's
    /// own hooks told of.
    var repeats: Set<Int64> {
        let made = requests.map { PageDevToolsRequest(url: $0.url, method: $0.method, started: $0.started) }
        return Set(PageDevToolsRequest.repeats(in: made).map { requests[$0].sequence })
    }
}
