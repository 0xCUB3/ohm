#if OHM_CHROMIUM_HOST
    import AppKit
    import Observation

    /// The desktop Chromium adapter for one page. The engine presents its page
    /// through `ChromiumNativePage` as the page's engine-neutral events; this
    /// connects them, the page's context menu rows and its link drags to the
    /// page.
    @MainActor
    final class ChromiumPageAdapter: BrowserPageEngineAdapter {
        // MARK: - Variables

        let native: ChromiumNativePage
        private weak var page: BrowserPage?
        var engine: any BrowserPageEngine { native }
        let enginePage: EnginePage

        /// The engine reports hovered links itself.
        private(set) lazy var linkHover: BrowserLinkHoverController? =
            BrowserLinkHoverController(contentView: native.nativeView)
        private(set) lazy var linkDrag: BrowserLinkDragController? = BrowserLinkDragController(
            nativeView: native.nativeView,
            context: { [weak self] in self?.page?.linkNavigationContext },
            dragsLinksToPeek: { [weak self] in self?.page?.corePage.linkPreferences?.dragsLinksToPeek == true },
            handle: { [weak self] event in self?.page?.handleLinkDrag(event) })
        private(set) var pictureInPicture: (any BrowserPagePictureInPictureController)?
        /// Reader Mode runs through the engine's content scripting, sharing the
        /// exact same core-owned script and session as WebKit.
        private(set) lazy var readerModeSession: BrowserReaderModeSession? = page.map {
            BrowserReaderModeSession(
                document: BrowserContentReaderModeDocument(
                    mainFrameOf: native,
                    url: { [weak self] in self?.native.currentURL },
                    translation: $0.translation))
        }
        var canDraw: Bool { native.canDraw }
        // Chromium presents favicons and its error pages itself.
        var faviconSession: BrowserFaviconSession? { nil }
        /// The engine's request filter blocks for the document the page shows
        /// when the core says its Space blocks on that site.
        var isContentBlockingActive: Bool {
            guard let page, let url = page.live.documentURL, let origin = SiteOrigin(url: url),
                let core = page.host?.browser.core
            else { return false }
            return (try? core.query(ContentBlockingApplies(spaceID: page.spaceID, origin: origin))) == true
        }
        /// Chromium's binding reports the page's navigations to the core itself.
        var reporter: EnginePageReporter? { nil }
        /// Fills go through the engine's content scripting.
        var credentialEvaluator: BrowserCredentialSession.Evaluate? { nil }
        var credentialMainFrameEvaluator: BrowserCredentialSession.EvaluateInMainFrame? { nil }
        /// Translation runs through the engine's content scripting, in the
        /// page's main document.
        var translationDocument: BrowserTranslationDocument? { BrowserTranslationDocument(mainFrameOf: native) }

        // MARK: - Initializers

        init(_ native: ChromiumNativePage) {
            self.native = native
            enginePage = native.makeEnginePage()
        }

        // MARK: - Actions - Lifecycle

        /// Chromium reports the page's Media Session and runs its commands
        /// itself.
        func makeMediaSessionCoordinator(
            for page: BrowserPage,
            store: BrowserMediaSessionStore
        ) -> BrowserMediaSessionPageCoordinator? {
            BrowserMediaSessionPageCoordinator(
                transport: native, endpoint: page, store: store,
                owner: page.mediaSessionOwner, fallbackTitle: page.mediaSessionFallbackTitle)
        }

        func attach(to page: BrowserPage, allowsCredentialAccess: Bool) {
            self.page = page
            pictureInPicture = ChromiumPictureInPicturePageController(page: enginePage, source: page.corePage)
            native.profileID = page.profileID
            native.observer = { [weak page] event in page?.receive(event) }
            native.promptPresenter = page
            native.menuHost = page
            native.linkDrag = linkDrag
            linkDrag?.observeNativeMouseDown()
        }

        func detach(from page: BrowserPage) {
            pictureInPicture?.invalidate()
            enginePage.close()
            native.dispose()
        }

        func setPrivateBrowsing(_ isPrivate: Bool) { native.isPrivateBrowsing = isPrivate }

        // MARK: - Actions - Engine-owned services

        /// Chromium's page view takes focus through its own responder chain.
        func install(_ focusRestoration: BrowserWebFocusRestorationController) {}
        /// The engine presents a person's input as `PageInteracted`.
        func monitorUserActivity(for page: BrowserPage) {}
        /// Chromium styles visited links from its own history.
        func styleVisitedLinks(history: [HistoryEntryState]) async {}
        /// The engine enforces site permissions itself; the page's permission
        /// session has already carried the change to it.
        func sitePermissionDidChange(_ permission: SitePermission, on page: BrowserPage) {}
    }

    extension BrowserPage {
        /// The Chromium page behind this page, or nil when another engine hosts it.
        var chromiumPage: ChromiumNativePage? { (engineAdapter as? ChromiumPageAdapter)?.native }
    }

    /// Chromium's browser Media Session can ask the active video player to enter
    /// PiP without page JavaScript or a synthetic click. The floating surface is
    /// still Chromium-owned; this controller only follows Ohm's tab lifecycle.
    /// The engine decides which video floats: never a paused one, nor one the
    /// site keeps out of Picture in Picture.
    @MainActor
    private final class ChromiumPictureInPicturePageController:
        BrowserPagePictureInPictureController, BrowserAutomaticPictureInPictureClient
    {
        // MARK: - Static Variables

        private static let entryTimeout: Duration = .seconds(2)

        // MARK: - Variables

        private let page: EnginePage
        private let source: CorePage
        private let coordinator: BrowserAutomaticPictureInPictureCoordinator
        private var completion: (@MainActor (Bool) -> Void)?
        private var reconcileLateEntry: (@MainActor () -> Void)?
        private var timeout: Task<Void, Never>?

        var isPictureInPictureActive: Bool { page.mediaActivity.contains(.pictureInPicture) }
        var protectsPageResidency: Bool { isPictureInPictureActive || completion != nil }
        func canAutomaticallyEnterPictureInPicture(includesMuted: Bool) -> Bool {
            let activity = page.mediaActivity
            return activity.contains(.playing) && !activity.contains(.pictureInPicture)
        }

        // MARK: - Initializers

        init(
            page: EnginePage, source: CorePage, coordinator: BrowserAutomaticPictureInPictureCoordinator = .shared
        ) {
            self.page = page
            self.source = source
            self.coordinator = coordinator
            coordinator.register(self)
            followPresentation()
        }

        // MARK: - Actions - Picture in Picture

        func exitPictureInPicture() {
            guard isPictureInPictureActive else { return }
            coordinator.hide(self)
            source.returnPictureInPictureToSource(explicit: true)
        }

        func requestAutomaticEntry(
            for trigger: BrowserAutomaticPictureInPictureCoordinator.Trigger,
            authorize: @escaping @MainActor () -> Bool
        ) {
            coordinator.request(from: self, for: trigger, authorize: authorize)
        }
        func returnToTab(reconcileLateEntry: @escaping @MainActor () -> Void) {
            coordinator.returnToSource(self)
            // An entry already sent to Chromium's renderer cannot be withdrawn.
            if completion != nil { self.reconcileLateEntry = reconcileLateEntry }
        }

        /// Chromium reports native entry and dismissal in its page snapshot,
        /// including presentations started by the site.
        private func followPresentation() {
            let active = withObservationTracking {
                source.live.media.contains(.pictureInPicture)
            } onChange: { [weak self] in
                Task { @MainActor in self?.followPresentation() }
            }
            nativePresentationDidChange(isActive: active)
        }

        func nativePresentationDidChange(isActive: Bool) {
            if isActive {
                if completion != nil { finishAutomaticEntry(true) }
            } else {
                coordinator.presentationEnded(for: self)
            }
        }

        func beginAutomaticPictureInPicture(includesMuted: Bool, completion: @escaping @MainActor (Bool) -> Void) {
            guard page.enterPictureInPicture(includesMuted: includesMuted) else {
                DiagnosticLog.pages.notice("Chromium page \(page.id) plays no video to float in Picture in Picture")
                completion(false)
                return
            }
            self.completion = completion
            timeout = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: Self.entryTimeout) } catch { return }
                guard let self else { return }
                finishAutomaticEntry(isPictureInPictureActive)
            }
        }

        private func finishAutomaticEntry(_ entered: Bool) {
            DiagnosticLog.pages.notice("Chromium page \(page.id) floats in Picture in Picture: \(entered)")
            let reconcile = reconcileLateEntry
            reconcileLateEntry = nil
            let complete = completion
            completion = nil
            timeout?.cancel()
            timeout = nil
            complete?(entered)
            if entered { reconcile?() }
        }

        func cancelAutomaticPictureInPicture() {
            timeout?.cancel()
            timeout = nil
            reconcileLateEntry = nil
            let complete = completion
            completion = nil
            complete?(false)
        }

        func invalidate() {
            coordinator.cancel(self)
        }
    }
#endif
