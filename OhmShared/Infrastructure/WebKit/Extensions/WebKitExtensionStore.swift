import WebKit

/// Runs per-profile extensions in WebKit; private windows run none.
@available(macOS 15.4, *)
@MainActor
final class WebKitExtensionStore: NSObject, WebKitExtensionHosting {
    // MARK: - Types

    private struct Install {
        let extensionID: String
        var download: Task<Void, Never>?
        var package: String?
    }

    private struct Question {
        let installID: UUID
        let profileID: UUID
        let extensionID: String
        let web: WKWebExtension
    }

    // MARK: - Static Variables

    private static let packagesName = "Packages"
    private static let updateInterval = Duration.seconds(24 * 60 * 60)

    // MARK: - Variables

    let engine = EngineKind.webKit
    private weak var binding: WebKitEngineBinding?
    private let folder: URL
    private let packages: WebKitExtensionPackages
    private let windows: @MainActor () -> [BrowserPlatformPagePool]
    private let isLocked: @MainActor (SpaceModel) -> Bool
    private var profiles: [UUID: WebKitExtensionProfile] = [:]
    private var profilesWithExtensions: [UUID: Bool] = [:]
    private var installs: [UUID: Install] = [:]
    private var questions: [UUID: Question] = [:]
    private var icons: [String: BrowserExtensionImage] = [:]
    private var held: [UUID: Set<String>] = [:]
    nonisolated(unsafe) private var updates: Task<Void, Never>?
    private lazy var storefront = WebKitExtensionStorefront(store: self)
    private lazy var pages = WebKitExtensionPages(store: self)
    private let popup = WebKitExtensionPopup()

    var core: OhmKernel? { binding?.core }
    var extensions: BrowserExtensions? { core?.engines.browserExtensions }

    // MARK: - Initializers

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

    deinit {
        updates?.cancel()
    }

    // MARK: - Actions - Profiles

    private func hasInstalledExtensions(_ profileID: UUID) -> Bool {
        if let profile = profiles[profileID] { return !profile.records.isEmpty }
        if let cached = profilesWithExtensions[profileID] { return cached }
        let manifestURL = folder.appendingPathComponent(profileID.uuidString).appendingPathComponent("extensions.json")
        let hasAny: Bool = {
            guard let data = try? Data(contentsOf: manifestURL), !data.isEmpty,
                let records = try? JSONDecoder().decode([WebKitExtensionRecord].self, from: data)
            else { return false }
            return !records.isEmpty
        }()
        profilesWithExtensions[profileID] = hasAny
        return hasAny
    }

    private func profile(_ profileID: UUID, store: WKWebsiteDataStore) -> WebKitExtensionProfile {
        if let profile = profiles[profileID] { return profile }
        let profile = WebKitExtensionProfile(
            id: profileID, folder: folder.appendingPathComponent(profileID.uuidString), packages: packages,
            store: store, delegate: self, pools: { [weak self] in self?.pools(showing: profileID) ?? [] })
        profiles[profileID] = profile
        profilesWithExtensions[profileID] = !profile.records.isEmpty
        return profile
    }

    private func opened(_ profileID: UUID) -> WebKitExtensionProfile? {
        profiles[profileID] ?? binding.map { profile(profileID, store: $0.store(for: profileID)) }
    }

    @discardableResult
    private func started(_ profile: WebKitExtensionProfile) async -> WebKitExtensionProfile {
        guard !profile.isStarted else { return profile }
        await profile.start()
        report(profile.id)
        if !profile.records.isEmpty { checkForUpdates() }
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
                extensions: profile.records.map { r in
                    InstalledExtension(
                        id: r.id, name: r.name, version: r.version, description: r.summary, enabled: r.enabled,
                        changeable: true, permissions: WKWebExtension.descriptions(of: r), fromWebStore: true,
                        optionsURL: r.options, pinned: r.pinned, siteAccess: r.siteAccess, unavailableEngines: [])
                }))
    }

    // MARK: - Actions - Pages

    func prepare(_ configuration: WKWebViewConfiguration, for profileID: UUID, store: WKWebsiteDataStore) {
        // Avoid allocating a WKWebExtensionController when this profile has no installed extensions on disk.
        guard hasInstalledExtensions(profileID) else { return }
        let profile = profile(profileID, store: store)
        configuration.webExtensionController = profile.controller
        // Avoid allocating the extension scripts world when no extension is enabled.
        if profile.records.contains(where: \.enabled) {
            WebKitExtensionPageScripts.install(in: configuration.userContentController)
        }
        Task { await started(profile) }
    }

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

    func page(showing webView: WKWebView) -> WebKitEnginePage? { binding?.page(showing: webView) }
    var livePages: [WebKitEnginePage] { binding?.pages.values.compactMap(\.value) ?? [] }

    // MARK: - Actions - Commands

    func list(_ command: ListEngineExtensions) {
        guard hasInstalledExtensions(command.profileID) else {
            binding?.report(ExtensionsListed(profileID: command.profileID, extensions: []))
            return
        }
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
            profilesWithExtensions[command.profileID] = !profile.records.isEmpty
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
        profilesWithExtensions[profileID] = false
        if let profile = profiles.removeValue(forKey: profileID) {
            profile.erase()
        } else {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(profileID.uuidString))
        }
        prunePackages()
    }

    private func prunePackages() {
        guard installs.isEmpty else { return }
        let folders = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        packages.prune(keeping: folders.reduce(into: []) { $0.formUnion(WebKitExtensionProfile.packageNames(in: $1)) })
        guard !icons.isEmpty else { return }
        let liveIDs = profiles.values.reduce(into: Set<String>()) { ids, p in
            for r in p.records { ids.insert(r.id) }
        }
        icons = icons.filter { liveIDs.contains($0.key) }
    }

    // MARK: - Actions - Installs

    func download(_ command: DownloadExtension) {
        installs[command.installID] = Install(
            extensionID: command.extensionID,
            download: Task { [weak self, packages] in
                do {
                    let package = try await packages.package(of: command.extensionID, at: command.package)
                    guard let self, self.installs[command.installID] != nil else { return }
                    self.installs[command.installID]?.package = package
                    self.binding?.report(
                        ExtensionDownloaded(installID: command.installID, package: packages.file(package).path))
                } catch {
                    self?.fail(
                        command.installID, in: command.profileID,
                        for: error is ChromeExtensionPackage.Failure ? .refused : .downloadFailed)
                }
            })
    }

    func install(_ command: InstallExtensionPackage) {
        guard let install = installs[command.installID], let package = install.package else {
            return fail(command.installID, in: command.profileID, for: .refused)
        }
        Task { [weak self, packages] in
            guard let web = try? await WKWebExtension(resourceBaseURL: packages.file(package)) else {
                return self?.fail(command.installID, in: command.profileID, for: .refused) ?? ()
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
        // Only installs the person started appear as added; migration installs do not.
        let isAdded = core?.state.extensionInstalls[question.installID] != nil
        Task { [weak self] in
            do {
                try await profile.install(
                    WebKitExtensionRecord(
                        id: question.extensionID, granting: question.web, onlyOnSites: command.withholdsSiteAccess,
                        package: package), isAdded: isAdded)
                self?.profilesWithExtensions[question.profileID] = true
                self?.icons[question.extensionID] = nil
                self?.held[question.profileID]?.remove(question.extensionID)
                self?.binding?.report(ExtensionInstalled(installID: question.installID, profileID: question.profileID))
                self?.checkForUpdates()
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

    private func checkForUpdates() {
        guard updates == nil else { return }
        updates = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    guard let self else { break }
                    await self.update()
                }
                guard self != nil else { break }
                try? await Task.sleep(for: Self.updateInterval)
            }
        }
    }

    private func update() async {
        var versions: [String: String] = [:]
        for profile in profiles.values {
            for r in profile.records {
                if let cur = versions[r.id], cur.compare(r.version, options: .numeric) == .orderedAscending { continue }
                versions[r.id] = r.version
            }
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

    func icon(of extensionID: String, in space: SpaceModel) async -> BrowserExtensionImage? {
        if let icon = icons[extensionID] { return icon }
        guard let profile = opened(space.profileID), let record = profile.record(extensionID),
            let web = try? await profile.web(of: record)
        else { return nil }
        icons[extensionID] = web.icon(for: CGSize(width: 96, height: 96))
        return icons[extensionID]
    }

    func perform(
        _ extensionID: String, for page: BrowserPlatformPage?, in pool: BrowserPlatformPagePool, space: SpaceModel
    ) {
        guard !popup.closes(extensionID), let profile = opened(space.profileID) else { return }
        pages.personActed()
        Task { await started(profile).contexts[extensionID]?.performAction(for: profile.activeTab(in: pool)) }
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
    ) -> [any WKWebExtensionWindow] { profile(of: context)?.openWindows ?? [] }

    func webExtensionController(
        _ controller: WKWebExtensionController, focusedWindowFor context: WKWebExtensionContext
    ) -> (any WKWebExtensionWindow)? { profile(of: context)?.openWindows.first }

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
    ) async throws { if let url = context.optionsPageURL { pages.showIfPersonActed(url, of: context) } }

    func webExtensionController(
        _ controller: WKWebExtensionController, didUpdate action: WKWebExtension.Action,
        forExtensionContext context: WKWebExtensionContext
    ) { profile(of: context)?.actionChanged() }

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
        return await grant(
            permissions, lines: lines.isEmpty ? permissions.map(\.rawValue).sorted() : lines,
            permissions: Set(permissions.lazy.map(\.rawValue)), for: context)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        promptForPermissionMatchPatterns patterns: Set<WKWebExtension.MatchPattern>, in tab: (any WKWebExtensionTab)?,
        for context: WKWebExtensionContext
    ) async -> (Set<WKWebExtension.MatchPattern>, Date?) {
        await grant(
            patterns, lines: WKWebExtension.descriptions(permissions: [], sites: patterns),
            sites: Set(patterns.lazy.map(\.string)), for: context)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController, promptForPermissionToAccess urls: Set<URL>,
        in tab: (any WKWebExtensionTab)?, for context: WKWebExtensionContext
    ) async -> (Set<URL>, Date?) {
        let hosts = Set(urls.lazy.compactMap { $0.host() })
        guard !hosts.isEmpty else { return ([], nil) }
        let line = String(localized: "Read and change your data on \(hosts.sorted().formatted(.list(type: .and)))")
        return await grant(urls, lines: [line], sites: Set(hosts.lazy.map { "*://\($0)/*" }), for: context)
    }

    private func grant<T: Hashable>(
        _ items: Set<T>, lines: [String], permissions: Set<String> = [], sites: Set<String> = [],
        for context: WKWebExtensionContext
    ) async -> (Set<T>, Date?) {
        guard await allows(lines, for: context) else { return ([], nil) }
        remember(permissions: permissions, sites: sites, for: context)
        return (items, nil)
    }

    private func allows(_ access: [String], for context: WKWebExtensionContext) async -> Bool {
        guard let extensions else { return false }
        let name = context.webExtension.displayName ?? String(localized: "An extension")
        return await extensions.allowsMoreAccess(name: name, access: access)
    }

    private func remember(permissions: Set<String> = [], sites: Set<String> = [], for context: WKWebExtensionContext) {
        guard let profile = profile(of: context), let extensionID = profile.identifier(of: context) else { return }
        profile.allow(permissions: permissions, sites: sites, for: extensionID)
        report(profile.id)
    }
}
