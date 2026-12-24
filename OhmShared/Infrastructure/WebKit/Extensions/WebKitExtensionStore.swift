import WebKit

/// Runs the profiles' extensions in WebKit's pages. Each profile keeps its
/// own, so a Space's extensions never see another profile's pages, and private
/// windows run none. What the person has and chose is the core's; this does
/// what the core asks and says what it then keeps.
@available(macOS 15.4, *)
@MainActor
final class WebKitExtensionStore: NSObject, WebKitExtensionHosting {
    // MARK: - Types

    /// A package being installed, from its download until the core ends it.
    private struct Install {
        let extensionID: String
        var download: Task<Void, Never>?
        var package: String?
    }

    /// A verified extension waiting on the core's answer.
    private struct Question {
        let installID: UUID
        let profileID: UUID
        let extensionID: String
        let web: WKWebExtension
    }

    // MARK: - Static Variables

    private static let packagesName = "Packages"
    /// How often the store is asked for newer versions.
    private static let updateInterval = Duration.seconds(24 * 60 * 60)

    // MARK: - Variables

    let engine = EngineKind.webKit
    private weak var binding: WebKitEngineBinding?
    private let folder: URL
    private let packages: WebKitExtensionPackages
    /// The open browser windows, the front one first.
    private let windows: @MainActor () -> [BrowserPlatformPagePool]
    private let isLocked: @MainActor (SpaceModel) -> Bool
    private var profiles: [UUID: WebKitExtensionProfile] = [:]
    private var installs: [UUID: Install] = [:]
    private var questions: [UUID: Question] = [:]
    /// The artwork of extensions that aren't running, read from their packages.
    private var icons: [String: BrowserExtensionImage] = [:]
    /// Newer versions that ask for more than the person gave, by profile.
    private var held: [UUID: Set<String>] = [:]
    private var updates: Task<Void, Never>?
    private lazy var storefront = WebKitExtensionStorefront(store: self)
    private lazy var pages = WebKitExtensionPages(store: self)
    private let popup = WebKitExtensionPopup()

    var core: OhmKernel? { binding?.core }
    var extensions: BrowserExtensions? { core?.engines.browserExtensions }

    // MARK: - Initializers

    /// A host keeping its extensions in `folder`, or nowhere past this launch without one.
    init(
        binding: WebKitEngineBinding, folder: URL?, windows: @escaping @MainActor () -> [BrowserPlatformPagePool],
        isLocked: @escaping @MainActor (SpaceModel) -> Bool
    ) {
        self.binding = binding
        self.folder =
            folder ?? FileManager.default.temporaryDirectory.appendingPathComponent("Extensions-\(UUID().uuidString)")
        packages = WebKitExtensionPackages(folder: self.folder.appendingPathComponent(Self.packagesName))
        self.windows = windows
        self.isLocked = isLocked
    }

    // MARK: - Actions - Profiles

    private func profile(_ profileID: UUID, store: WKWebsiteDataStore) -> WebKitExtensionProfile {
        if let profile = profiles[profileID] { return profile }
        let profile = WebKitExtensionProfile(
            id: profileID, folder: folder.appendingPathComponent(profileID.uuidString), packages: packages,
            store: store, delegate: self, pools: { [weak self] in self?.pools(showing: profileID) ?? [] })
        profiles[profileID] = profile
        return profile
    }

    /// The profile a command names, opened when no page has yet, without
    /// running its extensions.
    private func opened(_ profileID: UUID) -> WebKitExtensionProfile? {
        profiles[profileID] ?? binding.map { profile(profileID, store: $0.store(for: profileID)) }
    }

    /// The profile a person or a page uses now, whose extensions run.
    @discardableResult
    private func started(_ profile: WebKitExtensionProfile) async -> WebKitExtensionProfile {
        guard !profile.isStarted else { return profile }
        await profile.start()
        report(profile.id)
        checkForUpdates()
        return profile
    }

    private func profile(of context: WKWebExtensionContext) -> WebKitExtensionProfile? {
        profiles.values.first { $0.identifier(of: context) != nil }
    }

    private func pools(showing profileID: UUID) -> [BrowserPlatformPagePool] {
        windows().filter { pool in
            guard let space = pool.browser.shownSpace else { return false }
            return space.profileID == profileID && !isLocked(space)
        }
    }

    private func report(_ profileID: UUID) {
        guard let profile = profiles[profileID] else { return }
        binding?.report(
            ExtensionsListed(
                profileID: profileID,
                extensions: profile.records.map { record in
                    InstalledExtension(
                        id: record.id, name: record.name, version: record.version, description: record.summary,
                        enabled: record.enabled, changeable: true,
                        permissions: WKWebExtension.descriptions(of: record), fromWebStore: true,
                        optionsURL: record.options, pinned: record.pinned, siteAccess: record.siteAccess,
                        unavailableEngines: [])
                }))
    }

    // MARK: - Actions - Pages

    func prepare(_ configuration: WKWebViewConfiguration, for profileID: UUID, store: WKWebsiteDataStore) {
        let profile = profile(profileID, store: store)
        configuration.webExtensionController = profile.controller
        // Only create the extension scripts world and listener on profiles that
        // actually have an enabled extension; WebKitExtensionProfile installs it
        // on live pages as soon as one starts.
        if profile.records.contains(where: \.enabled) {
            WebKitExtensionPageScripts.install(in: configuration.userContentController)
        }
        Task { await started(profile) }
    }

    /// Installs the Chrome Web Store bridge only on pages that actually visit
    /// the Chrome Web Store, keeping its content world and script off every other site.
    func prepareStorefront(for url: URL?, on page: WebKitEnginePage) {
        guard !page.isPrivate else { return }
        storefront.installIfNeeded(for: url, on: page)
    }

    func opened(_ page: WebKitEnginePage) {
        guard !page.isPrivate else { return }
        profiles[page.profileID]?.opened(page)
    }

    func closed(_ pageID: UUID) {
        for profile in profiles.values { profile.closed(pageID) }
    }

    /// The page showing `webView`, for the store listing that posted from it.
    func page(showing webView: WKWebView) -> WebKitEnginePage? { binding?.page(showing: webView) }
    var livePages: [WebKitEnginePage] { binding?.pages.values.compactMap(\.value) ?? [] }

    // MARK: - Actions - Commands

    func list(_ command: ListEngineExtensions) {
        guard opened(command.profileID) != nil else { return }
        report(command.profileID)
    }

    func change(_ command: ChangeEngineExtension) {
        guard let profile = opened(command.profileID) else { return }
        Task {
            switch command.change {
            case .enable: await profile.setEnabled(true, command.extensionID)
            case .disable: await profile.setEnabled(false, command.extensionID)
            case .remove: await profile.remove(command.extensionID)
            case .pin: profile.setPinned(true, command.extensionID)
            case .unpin: profile.setPinned(false, command.extensionID)
            }
            report(command.profileID)
            if command.change == .remove { prunePackages() }
        }
    }

    func setSites(_ command: SetEngineExtensionSites) {
        guard let profile = opened(command.profileID) else { return }
        Task {
            await profile.setAccess(command.access, command.extensionID)
            report(command.profileID)
        }
    }

    func erase(_ profileID: UUID) {
        if let profile = profiles.removeValue(forKey: profileID) {
            profile.erase()
        } else {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(profileID.uuidString))
        }
        prunePackages()
    }

    /// Removes the packages no profile uses, once nothing is being installed.
    private func prunePackages() {
        guard installs.isEmpty else { return }
        let folders = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        packages.prune(
            keeping: folders.reduce(into: []) { $0.formUnion(WebKitExtensionProfile.packageNames(in: $1)) })
        let liveIDs = Set(profiles.values.flatMap { $0.records.map(\.id) })
        icons = icons.filter { liveIDs.contains($0.key) }
    }

    // MARK: - Actions - Installs

    func download(_ command: DownloadExtension) {
        let task = Task { [weak self, packages] in
            do {
                let package = try await packages.package(of: command.extensionID, at: command.package)
                guard let self, self.installs[command.installID] != nil else { return }
                self.installs[command.installID]?.package = package
                self.binding?.report(
                    ExtensionDownloaded(installID: command.installID, package: packages.file(package).path))
            } catch {
                let reason: ExtensionInstallFailure =
                    error is ChromeExtensionPackage.Failure ? .refused : .downloadFailed
                self?.fail(command.installID, in: command.profileID, for: reason)
            }
        }
        installs[command.installID] = Install(extensionID: command.extensionID, download: task)
    }

    func install(_ command: InstallExtensionPackage) {
        guard let install = installs[command.installID], let package = install.package else {
            return fail(command.installID, in: command.profileID, for: .refused)
        }
        Task { [weak self, packages] in
            guard let web = try? await WKWebExtension(resourceBaseURL: packages.file(package)) else {
                self?.fail(command.installID, in: command.profileID, for: .refused)
                return
            }
            guard let self, self.installs[command.installID] != nil else { return }
            let promptID = UUID()
            self.questions[promptID] = Question(
                installID: command.installID, profileID: command.profileID, extensionID: install.extensionID, web: web)
            self.binding?.report(
                ExtensionInstallRequested(
                    promptID: promptID, installID: command.installID,
                    question: ExtensionInstallQuestion(
                        extensionID: install.extensionID, name: web.displayName ?? "", version: web.version ?? "",
                        summary: web.displayDescription ?? "", permissions: web.accessDescriptions,
                        icon: web.icon(for: CGSize(width: 64, height: 64))?.extensionIconData,
                        canWithholdSiteAccess: !web.allRequestedMatchPatterns.isEmpty, withholdsSiteAccess: false)))
        }
    }

    func settle(_ command: SettleExtensionInstall) {
        guard let question = questions.removeValue(forKey: command.promptID) else { return }
        guard command.accepted, let package = installs[question.installID]?.package,
            let profile = opened(question.profileID)
        else { return fail(question.installID, in: question.profileID, for: .canceled) }
        // The core shows the installs a person began, and none that only
        // brings WebKit an extension the Space already had.
        let isAdded = core?.state.extensionInstalls[question.installID] != nil
        Task { [weak self] in
            do {
                try await profile.install(
                    WebKitExtensionRecord(
                        id: question.extensionID, granting: question.web, onlyOnSites: command.withholdsSiteAccess,
                        package: package), isAdded: isAdded)
                self?.icons[question.extensionID] = nil
                self?.held[question.profileID]?.remove(question.extensionID)
                self?.binding?.report(
                    ExtensionInstalled(installID: question.installID, profileID: question.profileID))
            } catch {
                DiagnosticLog.pages.error("WebKit refused extension \(question.extensionID): \(error)")
                self?.fail(question.installID, in: question.profileID, for: .refused)
            }
            self?.report(question.profileID)
        }
    }

    func endInstall(_ command: EndExtensionInstall) {
        questions = questions.filter { $0.value.installID != command.installID }
        guard let install = installs.removeValue(forKey: command.installID) else { return }
        install.download?.cancel()
        prunePackages()
    }

    private func fail(_ installID: UUID, in profileID: UUID, for reason: ExtensionInstallFailure) {
        binding?.report(ExtensionInstallFailed(installID: installID, profileID: profileID, reason: reason))
    }

    // MARK: - Actions - Updates

    /// Looks for newer versions now and each day the app stays open.
    private func checkForUpdates() {
        guard updates == nil else { return }
        updates = Task { [weak self] in
            while !Task.isCancelled {
                await self?.update()
                try? await Task.sleep(for: Self.updateInterval)
            }
        }
    }

    /// Puts each newer version the store has in every open profile that uses
    /// the extension. One that asks for more than the person gave waits for
    /// them in Settings, and the version they allowed goes on.
    private func update() async {
        let records = profiles.values.flatMap(\.records)
        let versions = Dictionary(records.map { ($0.id, $0.version) }) { first, second in
            first.compare(second, options: .numeric) == .orderedAscending ? first : second
        }
        guard !versions.isEmpty else { return }
        for update in await WebKitExtensionPackages.updates(for: versions) {
            guard let package = try? await packages.package(of: update.extensionID, at: nil),
                let web = try? await WKWebExtension(resourceBaseURL: packages.file(package))
            else { continue }
            for profile in profiles.values {
                guard let record = profile.record(update.extensionID), record.version != web.version else { continue }
                guard record.covers(web) else {
                    held[profile.id, default: []].insert(record.id)
                    continue
                }
                try? await profile.install(record.updated(to: web, package: package))
                report(profile.id)
            }
            icons[update.extensionID] = nil
        }
        prunePackages()
    }

    // MARK: - Actions - Pages of extensions

    /// Opens a page an extension's own window linked to in the browser.
    func openInBrowser(_ url: URL) { extensions?.openInBrowser(url) }
}

// MARK: - Toolbar

@available(macOS 15.4, *)
extension WebKitExtensionStore: BrowserExtensionPlace {
    func action(
        of extensionID: String, for page: BrowserPlatformPage?, in pool: BrowserPlatformPagePool, space: SpaceModel
    ) -> BrowserExtensionAction? {
        profiles[space.profileID]?.action(of: extensionID, in: pool)
    }

    /// The artwork from the extension's package, which needs nothing running.
    func icon(of extensionID: String, in space: SpaceModel) async -> BrowserExtensionImage? {
        if let icon = icons[extensionID] { return icon }
        guard let profile = opened(space.profileID), let record = profile.record(extensionID),
            let web = try? await profile.web(of: record)
        else { return nil }
        icons[extensionID] = web.icon(for: CGSize(width: 96, height: 96))
        return icons[extensionID]
    }

    /// Runs the extension's action on the tab `pool` shows, as a click on its
    /// icon does. One whose popup shows closes it.
    func perform(
        _ extensionID: String, for page: BrowserPlatformPage?, in pool: BrowserPlatformPagePool, space: SpaceModel
    ) {
        guard !popup.closes(extensionID), let profile = opened(space.profileID) else { return }
        pages.personActed()
        Task {
            guard let context = await started(profile).contexts[extensionID] else { return }
            context.performAction(for: profile.activeTab(in: pool))
        }
    }

    func shownPopup(in pool: BrowserPlatformPagePool) -> String? { popup.shown(in: pool.presentationWindow) }
    func closePopup(in pool: BrowserPlatformPagePool) { popup.close() }

    func openOptions(_ extensionID: String, in space: SpaceModel) {
        guard let profile = opened(space.profileID) else { return }
        Task {
            guard let context = await started(profile).contexts[extensionID], let url = context.optionsPageURL
            else { return }
            pages.show(url, of: context)
        }
    }

    #if os(macOS)
        /// Runs the shortcut an extension of the page's profile binds to `event`.
        func performShortcut(for event: BrowserExtensionKeyEvent, page: BrowserPage) -> Bool {
            guard let profile = profiles[page.profileID] else { return false }
            pages.personActed()
            return profile.records.contains { profile.contexts[$0.id]?.performCommand(for: event) == true }
        }
    #endif

    func holdsUpdate(of extensionID: String, in space: SpaceModel) -> Bool {
        held[space.profileID]?.contains(extensionID) == true
    }

    func restateListings() { storefront.refresh() }
}

// MARK: - WebKit

@available(macOS 15.4, *)
extension WebKitExtensionStore: WKWebExtensionControllerDelegate {
    func webExtensionController(
        _ controller: WKWebExtensionController, openWindowsFor context: WKWebExtensionContext
    ) -> [any WKWebExtensionWindow] {
        profile(of: context)?.openWindows ?? []
    }

    func webExtensionController(
        _ controller: WKWebExtensionController, focusedWindowFor context: WKWebExtensionContext
    ) -> (any WKWebExtensionWindow)? {
        profile(of: context)?.openWindows.first
    }

    func webExtensionController(
        _ controller: WKWebExtensionController, openNewTabUsing configuration: WKWebExtension.TabConfiguration,
        for context: WKWebExtensionContext
    ) async throws -> (any WKWebExtensionTab)? {
        guard let profile = profile(of: context) else { return nil }
        if let url = configuration.url, url.scheme == context.baseURL.scheme {
            pages.showIfPersonActed(url, of: context)
            return nil
        }
        guard pages.hasPersonActed || !profile.mayRepeatFirstRun(context) else { return nil }
        let asked = (configuration.window as? WebKitExtensionWindow)?.pool
        guard let pool = asked ?? pools(showing: profile.id).first, let space = pool.browser.shownSpace else {
            return nil
        }
        let tabID =
            configuration.url.flatMap {
                pool.browser.openNewTab(url: $0, in: space.id, selecting: configuration.shouldBeActive)
            } ?? (configuration.url == nil ? pool.browser.openNewTab() : nil)
        pool.select()
        return tabID.flatMap { pool.residentPage(ofTab: $0) }.flatMap { profile.tabs[$0.corePage.id] }
    }

    func webExtensionController(
        _ controller: WKWebExtensionController, openOptionsPageFor context: WKWebExtensionContext
    ) async throws {
        if let url = context.optionsPageURL { pages.showIfPersonActed(url, of: context) }
    }

    func webExtensionController(
        _ controller: WKWebExtensionController, didUpdate action: WKWebExtension.Action,
        forExtensionContext context: WKWebExtensionContext
    ) {
        profile(of: context)?.actionChanged()
    }

    func webExtensionController(
        _ controller: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action,
        for context: WKWebExtensionContext
    ) async throws {
        guard let profile = profile(of: context), let extensionID = profile.identifier(of: context),
            let window = pools(showing: profile.id).first?.presentationWindow
        else { return }
        #if os(macOS)
            guard let popover = action.popupPopover,
                let source = BrowserExtensionAnchor.source(for: extensionID, in: window)
            else { return }
            popup.show(popover, of: extensionID, from: source)
        #else
            guard let viewController = action.popupViewController else { return }
            popup.show(viewController, of: extensionID, in: window)
        #endif
    }

    func webExtensionController(
        _ controller: WKWebExtensionController, promptForPermissions permissions: Set<WKWebExtension.Permission>,
        in tab: (any WKWebExtensionTab)?, for context: WKWebExtensionContext
    ) async -> (Set<WKWebExtension.Permission>, Date?) {
        let lines = WKWebExtension.descriptions(permissions: permissions, sites: [])
        guard await allows(lines.isEmpty ? permissions.map(\.rawValue).sorted() : lines, for: context) else {
            return ([], nil)
        }
        remember(permissions: Set(permissions.map(\.rawValue)), for: context)
        return (permissions, nil)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        promptForPermissionMatchPatterns patterns: Set<WKWebExtension.MatchPattern>, in tab: (any WKWebExtensionTab)?,
        for context: WKWebExtensionContext
    ) async -> (Set<WKWebExtension.MatchPattern>, Date?) {
        guard await allows(WKWebExtension.descriptions(permissions: [], sites: patterns), for: context) else {
            return ([], nil)
        }
        remember(sites: Set(patterns.map(\.string)), for: context)
        return (patterns, nil)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController, promptForPermissionToAccess urls: Set<URL>,
        in tab: (any WKWebExtensionTab)?, for context: WKWebExtensionContext
    ) async -> (Set<URL>, Date?) {
        let hosts = Set(urls.compactMap { $0.host() })
        guard !hosts.isEmpty else { return ([], nil) }
        let line = String(localized: "Read and change your data on \(hosts.sorted().formatted(.list(type: .and)))")
        guard await allows([line], for: context) else { return ([], nil) }
        remember(sites: Set(hosts.map { "*://\($0)/*" }), for: context)
        return (urls, nil)
    }

    /// Asks the person about access an extension wants beyond what it had.
    private func allows(_ access: [String], for context: WKWebExtensionContext) async -> Bool {
        let name = context.webExtension.displayName ?? String(localized: "An extension")
        guard let extensions else { return false }
        return await extensions.allowsMoreAccess(name: name, access: access)
    }

    private func remember(
        permissions: Set<String> = [], sites: Set<String> = [], for context: WKWebExtensionContext
    ) {
        guard let profile = profile(of: context), let extensionID = profile.identifier(of: context) else { return }
        profile.allow(permissions: permissions, sites: sites, for: extensionID)
        report(profile.id)
    }
}
