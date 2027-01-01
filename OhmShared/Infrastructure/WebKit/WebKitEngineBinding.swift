import Foundation
import WebKit

/// WebKit engine binding for Mac, iPhone, and iPad: builds pages, manages
/// per-profile data stores and session cookies, relays popups/prompts/downloads.
@MainActor
final class WebKitEngineBinding: EngineBinding {
    // MARK: - Static Variables

    nonisolated static let version =
        (Bundle(for: WKWebView.self).infoDictionary?["CFBundleShortVersionString"] as? String)
        .map { "WebKit \($0)" }

    private static let stagedLinkLifetime: TimeInterval = 300
    private static let stagedLinkLimit = 16
    private static let minimumSweepInterval = 64

    // MARK: - Types

    struct WeakPage {
        weak var value: WebKitEnginePage?
        let webViewID: ObjectIdentifier

        @MainActor init(value: WebKitEnginePage) {
            self.value = value
            webViewID = ObjectIdentifier(value.webView)
        }
    }

    struct Offer {
        let popup: WebKitPopup
        let space: SpaceModel?
        let sourcePageID: UUID
        let request: URLRequest
    }

    struct StagedLink {
        let request: URLRequest
        let sourcePageID: UUID
        weak var dataStore: WKWebsiteDataStore?
        let stagedAt: Date
    }

    // MARK: - Variables

    let integration: BrowserAdapterRegistration
    var extensions: (any WebKitExtensionHosting)?
    private(set) weak var engines: Engines?
    let profileStores: any BrowserEngineProfileRemoving
    private let keepsProfilesInMemory: Bool
    var memoryStores: [UUID: WKWebsiteDataStore] = [:]
    /// Held strongly per Space so closing the last web tab keeps in-memory session cookies alive.
    var persistentStores: [UUID: WKWebsiteDataStore] = [:]
    var cookieFlushers: [UUID: WebKitCookieFlusher] = [:]
    let sessionCookies: WebKitSessionCookieArchive
    var pendingSessionRestores: [UUID: Task<Void, Never>] = [:]
    let contentRules: WebKitContentRules
    private(set) lazy var downloads = WebKitDownloads(binding: self)
    private(set) lazy var enginePages = WebKitEnginePages(binding: self)
    var pages: [UUID: WeakPage] = [:]
    private var pageIDsByView: [ObjectIdentifier: UUID] = [:]
    private var hiddenPageIDs: Set<UUID> = []
    private var registrationsUntilSweep = minimumSweepInterval
    var prompts: [UUID: any WebKitPendingPrompt] = [:]
    private var dismissals: [UUID: BrowserPromptDismissal] = [:]
    var stagedLinks: [UUID: StagedLink] = [:]
    var offers: [UUID: Offer] = [:]
    var adoptedOffers: [UUID: WebKitEnginePage] = [:]

    // MARK: - Initializers

    init(
        profileStores: any BrowserEngineProfileRemoving = WebKitBrowserWebsiteDataStoreRemover(),
        keepsProfilesInMemory: Bool = BrowserLaunchEnvironment.current.usesEphemeralProfileStorage,
        sessionCookies: WebKitSessionCookieArchive? = nil,
        contentRuleLists: (any BrowserContentRuleListProviding)? = nil,
        runsExtensions: Bool = false
    ) {
        integration =
            runsExtensions ? BrowserEngineRegistration.webKitWithExtensions : BrowserEngineRegistration.webKit
        self.profileStores = profileStores
        self.keepsProfilesInMemory = keepsProfilesInMemory
        self.sessionCookies = sessionCookies ?? WebKitSessionCookieArchive(keepsProfilesInMemory: keepsProfilesInMemory)
        contentRules = WebKitContentRules(provider: contentRuleLists)
    }

    // MARK: - Actions - Binding

    func attach(to engines: Engines) {
        self.engines = engines
        if contentRules.provider == nil {
            contentRules.provider = BrowserContentRuleListProvider.forLaunch(core: engines.core)
        }
        engines.core.followPrompts(self)
    }

    func run(_ command: EngineCommand) {
        guard engines != nil else { return }
        command.perform(on: self)
    }

    var core: OhmKernel? { engines?.core }
    func report(_ event: some EngineEvent) { engines?.report(event, from: self) }

    func ask<Question: EngineQuestion>(_ question: Question) -> Question.Answer? {
        engines?.ask(question, from: self)
    }

    // MARK: - Actions - Staged links

    /// Stages a plain GET so the Peek replays its referrer; forms and streams are skipped.
    func stageLink(_ request: URLRequest, from page: WebKitEnginePage) -> BrowserEngineNavigation? {
        guard let url = request.url, url.webScheme != nil,
            (request.httpMethod ?? "GET").uppercased() == "GET",
            request.httpBody == nil, request.httpBodyStream == nil
        else { return nil }
        let now = Date()
        stagedLinks = stagedLinks.filter {
            $0.value.dataStore != nil && now.timeIntervalSince($0.value.stagedAt) < Self.stagedLinkLifetime
        }
        if stagedLinks.count >= Self.stagedLinkLimit,
            let oldest = stagedLinks.min(by: { $0.value.stagedAt < $1.value.stagedAt })?.key
        {
            stagedLinks[oldest] = nil
        }
        var replay = URLRequest(url: url, cachePolicy: request.cachePolicy)
        if let referrer = request.value(forHTTPHeaderField: "Referer") {
            replay.setValue(referrer, forHTTPHeaderField: "Referer")
        }
        let linkID = UUID()
        stagedLinks[linkID] = StagedLink(
            request: replay, sourcePageID: page.id, dataStore: page.webView.configuration.websiteDataStore,
            stagedAt: now)
        return BrowserEngineNavigation(
            implementation: integration.implementationId, linkID: linkID, sourcePageID: page.id)
    }

    func stage(_ navigation: BrowserEngineNavigation, into page: WebKitEnginePage, expecting url: URL) -> Bool {
        guard navigation.implementation == integration.implementationId else { return false }
        let linkID = navigation.linkID
        guard let link = stagedLinks[linkID], link.request.url == url,
            link.dataStore === page.webView.configuration.websiteDataStore, page.webView.url == nil, let core
        else {
            stagedLinks[linkID] = nil
            return false
        }
        do {
            try core.send(
                StageLink(
                    pageID: page.id, sourcePageID: link.sourcePageID, stagedLinkID: linkID, url: url.absoluteString))
            return true
        } catch {
            stagedLinks[linkID] = nil
            return false
        }
    }

    // MARK: - Actions - Offered pages

    /// Offers a popup synchronously so the core adopts and drains changes before WebKit navigates.
    func offer(
        _ popup: WebKitPopup, from opener: WebKitEnginePage, for request: URLRequest, foreground: Bool,
        isPersons: Bool
    ) -> WebKitEnginePage? {
        guard let engines else { return nil }
        let offerID = UUID()
        let source = engines.core.state.pages[opener.id]
        let space = source.flatMap { engines.core.state.workspaces[$0.workspaceID]?.spaces.model($0.spaceID) }
        let url = request.url.map(\.absoluteString).flatMap { $0.isEmpty ? nil : $0 } ?? "about:blank"
        offers[offerID] = Offer(popup: popup, space: space, sourcePageID: opener.id, request: request)
        defer { offers[offerID] = nil }
        var foreground = foreground
        #if os(macOS)
            // Agent-triggered popups never steal focus or open as Quick Windows. Ohm's own reads of a page count as
            // acting too, so a popup the person asked for stays theirs.
            let isAgents = !isPersons && enginePages.agents.isActing(in: opener.id)
            if isAgents { foreground = false }
            let window = popup.geometry != nil && !isAgents ? source?.spaceID : nil
        #else
            let window: UUID? = nil
        #endif
        report(
            PageOffered(
                offerID: offerID, profileID: opener.profileID, sourcePageID: opener.id, windowID: nil, spaceID: window,
                url: url, foreground: foreground))
        guard let page = adoptedOffers.removeValue(forKey: offerID) else {
            DiagnosticLog.popups.notice(
                "The core gave the window page \(opener.id) asked for no page of its own "
                    + "(window: \(popup.geometry != nil))")
            return nil
        }
        engines.core.drain()
        if !popup.hasOpener { _ = try? engines.core.send(DetachPageFromOpener(pageID: page.id)) }
        return page
    }

    // MARK: - Actions - Pages

    func keep(_ page: WebKitEnginePage) -> WebKitEnginePage {
        let isHidden = hiddenPageIDs.contains(page.id) || isHiddenTransientRequest(page.id)
        if let previous = page.binding, previous !== self, previous.page(page.id) === page {
            previous.removePage(page.id)
        }
        page.binding = self
        removePage(page.id)
        if isHidden { hiddenPageIDs.insert(page.id) }
        let entry = WeakPage(value: page)
        pages[page.id] = entry
        pageIDsByView[entry.webViewID] = page.id
        sweepReleasedPagesIfNeeded()
        if !isHidden { extensions?.opened(page) }
        return page
    }

    private func isHiddenTransientRequest(_ pageID: UUID) -> Bool {
        engines?.request(pageID)?.intent.transient == .hidden
    }

    @discardableResult
    func removePage(_ pageID: UUID) -> WebKitEnginePage? {
        hiddenPageIDs.remove(pageID)
        guard let entry = pages.removeValue(forKey: pageID) else { return nil }
        // The same address may already belong to a newer web view.
        if pageIDsByView[entry.webViewID] == pageID { pageIDsByView[entry.webViewID] = nil }
        return entry.value
    }

    /// Close normally removes both entries. Sweep weak pages lost without a close
    /// only after enough registrations to pay for visiting the live pages.
    private func sweepReleasedPagesIfNeeded() {
        registrationsUntilSweep -= 1
        guard registrationsUntilSweep == 0 else { return }
        let released = pages.compactMap { $0.value.value == nil ? $0.key : nil }
        for pageID in released { removePage(pageID) }
        registrationsUntilSweep = max(Self.minimumSweepInterval, pages.count)
    }

    func page(_ pageID: UUID) -> WebKitEnginePage? {
        guard let entry = pages[pageID] else { return nil }
        guard let page = entry.value else {
            removePage(pageID)
            return nil
        }
        return page
    }

    func build(_ creation: CreatePage, in space: SpaceModel?, popup: WebKitPopup?) -> WebKitEnginePage {
        let contentRuleLists =
            space == nil ? [] : contentRules.ruleLists(for: core?.state.contentBlockingPolicy ?? .off)
        let store = store(for: creation.profileID, isPrivate: creation.isPrivate)
        let configuration =
            popup?.configuration
            ?? BrowserPageConfiguration.make(
                forProfile: creation.profileID, websiteDataStore: store, contentRuleLists: contentRuleLists,
                preferredContentMode: BrowserPlatformWebKit.preferredContentMode,
                decorate: BrowserPlatformWebKit.decorate)
        if popup != nil {
            // WebKit hands a popup its opener's controller. One of its own keeps `window.opener`, and neither page's
            // rules, scripts or bridges reach the other.
            configuration.userContentController = WKUserContentController()
            contentRuleLists.forEach(configuration.userContentController.add)
            BrowserPlatformWebKit.decorate(configuration)
        }
        _ = WebKitMediaActivityBridge.install(in: configuration.userContentController) { [weak self] message in
            self?.mediaActivityMayHaveChanged(in: message.webView)
        }
        let isHiddenCopy = isHiddenTransientRequest(creation.pageID)
        if isHiddenCopy { hiddenPageIDs.insert(creation.pageID) }
        if !creation.isPrivate {
            // A popup runs extensions only where its opener, whose configuration it has, does.
            if popup == nil ? !isHiddenCopy : configuration.runsWebExtensions {
                extensions?.prepare(configuration, for: creation.profileID, store: store)
            }
            #if os(macOS)
                if popup == nil, let space { BrowserVisitedLinkStyler.share(in: space.id, configuration) }
            #endif
        }
        let hasSpace = space != nil
        return WebKitEnginePage(
            id: creation.pageID, profileID: creation.profileID,
            webView: BrowserPlatformWebKit.makeWebView(configuration: configuration),
            contentRuleLists: contentRuleLists,
            blocksSite: { [weak self] url in
                guard hasSpace, let core = self?.core else { return true }
                return core.state.blocksContent(on: url.flatMap(SiteOrigin.init(url:)))
            },
            isPopup: popup != nil, isPrivate: creation.isPrivate, restoring: creation.restoreState,
            popupWindowGeometry: popup?.geometry)
    }

    private func mediaActivityMayHaveChanged(in webView: WKWebView?) {
        guard let webView, let page = page(showing: webView) else { return }
        page.host?.mediaActivityMayHaveChanged()
    }

    func page(showing webView: WKWebView) -> WebKitEnginePage? {
        let viewID = ObjectIdentifier(webView)
        guard let pageID = pageIDsByView[viewID] else { return nil }
        guard let page = page(pageID), page.webView === webView, page.binding === self else {
            pageIDsByView[viewID] = nil
            return nil
        }
        return page
    }

    func store(for profileID: UUID, isPrivate: Bool = false) -> WKWebsiteDataStore {
        if isPrivate || keepsProfilesInMemory {
            if let store = memoryStores[profileID] { return store }
            let store = WKWebsiteDataStore.nonPersistent()
            memoryStores[profileID] = store
            return store
        }
        if let store = persistentStores[profileID] {
            cookieFlushers[profileID]?.resume()
            return store
        }
        let store = BrowserWebsiteDataStore.persistent(forProfile: profileID)
        persistentStores[profileID] = store
        cookieFlushers[profileID] = WebKitCookieFlusher(store: store)
        let saved = sessionCookies.load(for: profileID)
        if !saved.isEmpty {
            pendingSessionRestores[profileID] = Task { [weak self] in
                await BrowserWebsiteDataStore.restoreSessionCookies(saved, into: store)
                guard let self, self.persistentStores[profileID] === store else { return }
                self.pendingSessionRestores[profileID] = nil
            }
        }
        return store
    }

    func flushPersistentData() async {
        guard !keepsProfilesInMemory else { return }
        for (profileID, store) in persistentStores {
            cookieFlushers[profileID]?.resume()
            await BrowserWebsiteDataStore.flushCookies(in: store)
            // Saving before the restore ends would drop the cookies it has yet to bring back.
            await pendingSessionRestores[profileID]?.value
            let cookies = await BrowserWebsiteDataStore.sessionCookies(in: store)
            // An erased profile keeps nothing.
            guard persistentStores[profileID] === store else { continue }
            sessionCookies.save(cookies, for: profileID)
        }
    }

    // MARK: - Actions - Data

    func existingStore(for profileID: UUID, ephemeral: Bool) -> () async -> WKWebsiteDataStore? {
        let live = memoryStores[profileID] ?? persistentStores[profileID]
        let looksOnDisk = live == nil && !ephemeral && !keepsProfilesInMemory
        return {
            if let live { return live }
            return looksOnDisk ? await Self.storeOnDisk(for: profileID) : nil
        }
    }

    /// The store a regular profile has, once it holds the session cookies the
    /// last run kept. The store its pages use may still be taking them back,
    /// and one only on disk never does.
    func signedInStore(for profileID: UUID) -> () async -> WKWebsiteDataStore? {
        let existing = existingStore(for: profileID, ephemeral: false)
        let isOpen = (memoryStores[profileID] ?? persistentStores[profileID]) != nil
        let restore = pendingSessionRestores[profileID]
        return { [sessionCookies] in
            guard let store = await existing() else { return nil }
            if isOpen {
                await restore?.value
            } else {
                await BrowserWebsiteDataStore.restoreSessionCookies(sessionCookies.load(for: profileID), into: store)
            }
            return store
        }
    }

    static func storeOnDisk(for profileID: UUID) async -> WKWebsiteDataStore? {
        let identifier = BrowserLaunchEnvironment.current.websiteDataStoreIdentifier(forProfileID: profileID)
        guard await WKWebsiteDataStore.allDataStoreIdentifiers.contains(identifier) else { return nil }
        return WKWebsiteDataStore(forIdentifier: identifier)
    }

    // MARK: - Actions - Prompts

    func raise(_ question: ScriptDialogQuestion, for pageID: UUID, answer: @escaping @MainActor (Bool, String?) -> Void)
    {
        guard engines != nil else { return answer(false, nil) }
        let promptID = UUID()
        registerPrompt(
            promptID, WebKitPendingScriptDialog(pageID: pageID, answer: answer),
            ScriptDialogOpened(promptID: promptID, pageID: pageID, question: question))
    }

    func raise(
        _ question: AuthenticationQuestion, for pageID: UUID,
        answer: @escaping @MainActor (AuthenticationCredential?) -> Void
    ) {
        guard engines != nil else { return answer(nil) }
        let promptID = UUID()
        registerPrompt(
            promptID, WebKitPendingAuthentication(pageID: pageID, answer: answer),
            AuthenticationChallenged(promptID: promptID, pageID: pageID, question: question))
    }

    func raise(
        _ question: PermissionQuestion, for pageID: UUID, promptID: UUID = UUID(),
        answer: @escaping @MainActor (Bool) -> Void
    ) {
        guard engines != nil else { return answer(false) }
        registerPrompt(
            promptID, WebKitPendingPermission(pageID: pageID, answer: answer),
            PermissionRequested(promptID: promptID, pageID: pageID, question: question))
    }

    private func registerPrompt(_ promptID: UUID, _ prompt: any WebKitPendingPrompt, _ event: some EngineEvent) {
        prompts[promptID] = prompt
        report(event)
    }

    func withdraw(_ promptID: UUID) {
        guard let prompt = prompts.removeValue(forKey: promptID) else { return }
        prompt.decline()
        report(PromptWithdrawn(promptID: promptID))
    }

    private func present(
        _ promptID: UUID, on pageID: UUID, _ show: (any BrowserPromptPresenting, BrowserPromptDismissal) -> Void
    ) {
        guard let prompt = prompts[promptID] else { return }
        guard let presenter = pages[pageID]?.value?.host else {
            _ = try? engines?.core.send(prompt.declining(promptID))
            return
        }
        let dismissal = BrowserPromptDismissal()
        dismissals[promptID] = dismissal
        show(presenter, dismissal)
    }

    func declinePrompts(of pageID: UUID) {
        for (promptID, prompt) in prompts where prompt.pageID == pageID {
            prompts[promptID] = nil
            prompt.decline()
        }
    }
}

extension WebKitEngineBinding: CorePromptHost {
    func ask(_ asked: ScriptDialogAsked) {
        present(asked.promptID, on: asked.pageID) { $0.ask(asked, dismissal: $1) }
    }
    func ask(_ asked: AuthenticationAsked) {
        present(asked.promptID, on: asked.pageID) { $0.ask(asked, dismissal: $1) }
    }
    func ask(_ asked: PermissionAsked) { present(asked.promptID, on: asked.pageID) { $0.ask(asked, dismissal: $1) } }
    func ask(_ asked: ExtensionInstallAsked) { engines?.extensions?.ask(asked) }
    func ask(_ asked: DownloadDestinationAsked) {}
    func ask(_ asked: DownloadApprovalAsked) {}
    func ask(_ asked: QuitWithDownloadsAsked) {}
    func dismiss(_ settled: PromptSettled) { dismissals.removeValue(forKey: settled.promptID)?.dismiss() }
}

extension WKWebViewConfiguration {
    fileprivate var runsWebExtensions: Bool {
        guard #available(macOS 15.4, *) else { return false }
        return webExtensionController != nil
    }
}

extension Engines {
    var webKit: WebKitEngineBinding? { bindings[.webKit] as? WebKitEngineBinding }
}
