import AppKit
import WebKit

/// Runs extensions from the Chrome Web Store in WebKit's pages. Each profile
/// keeps its own, so a Space's extensions never see another profile's pages,
/// and private windows run none.
@available(macOS 15.4, *)
@MainActor
final class WebKitExtensionStore: NSObject, WebKitExtensionHosting {
    // MARK: - Types

    /// A package being installed, from its download until the core ends it.
    private struct Install {
        let extensionID: String
        var download: Task<Void, Never>?
        var archive: URL?
    }

    /// A verified extension waiting on the person's answer.
    private struct Question {
        let installID: UUID
        let profileID: UUID
        let extensionID: String
        let web: WKWebExtension
    }

    // MARK: - Static Variables

    /// The Chrome version the store is asked for packages for.
    private nonisolated static let chromeVersion = "150.0.0.0"

    // MARK: - Variables

    private weak var binding: WebKitEngineBinding?
    private let folder: URL
    /// The open browser windows, the front one first.
    private let windows: @MainActor () -> [BrowserPagePool]
    private let isLocked: @MainActor (SpaceModel) -> Bool
    private var profiles: [UUID: WebKitExtensionProfile] = [:]
    private var installs: [UUID: Install] = [:]
    private var questions: [UUID: Question] = [:]
    private lazy var storefront = WebKitExtensionStorefront(store: self)
    private lazy var pages = WebKitExtensionPages(store: self)

    var core: OhmKernel? { binding?.core }

    // MARK: - Initializers

    /// A host keeping its extensions in `folder`, or nowhere past this launch without one.
    init(
        binding: WebKitEngineBinding, folder: URL?, windows: @escaping @MainActor () -> [BrowserPagePool],
        isLocked: @escaping @MainActor (SpaceModel) -> Bool
    ) {
        self.binding = binding
        self.folder =
            folder ?? FileManager.default.temporaryDirectory.appendingPathComponent("Extensions-\(UUID().uuidString)")
        self.windows = windows
        self.isLocked = isLocked
    }

    // MARK: - Actions - Profiles

    func profile(_ profileID: UUID) -> WebKitExtensionProfile? { profiles[profileID] }

    private func profile(_ profileID: UUID, store: WKWebsiteDataStore) -> WebKitExtensionProfile {
        if let profile = profiles[profileID] { return profile }
        let profile = WebKitExtensionProfile(
            id: profileID, folder: folder.appendingPathComponent(profileID.uuidString), store: store, delegate: self,
            pools: { [weak self] in self?.pools(showing: profileID) ?? [] })
        profiles[profileID] = profile
        Task { [weak self] in
            await profile.start()
            self?.report(profileID)
        }
        return profile
    }

    /// The profile a command names, opened when no page has yet.
    private func opened(_ profileID: UUID) -> WebKitExtensionProfile? {
        profiles[profileID] ?? binding.map { profile(profileID, store: $0.store(for: profileID)) }
    }

    private func profile(of context: WKWebExtensionContext) -> WebKitExtensionProfile? {
        profiles.values.first { $0.controller === context.webExtensionController }
    }

    private func pools(showing profileID: UUID) -> [BrowserPagePool] {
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
                    let web = profile.contexts[record.id]?.webExtension
                    return InstalledExtension(
                        id: record.id, name: record.name, version: record.version, description: record.summary,
                        enabled: record.enabled, changeable: true, permissions: web?.accessDescriptions ?? [],
                        fromWebStore: true, optionsURL: profile.contexts[record.id]?.optionsPageURL?.absoluteString)
                }))
        storefront.refresh()
    }

    // MARK: - Actions - Pages

    func prepare(_ configuration: WKWebViewConfiguration, for profileID: UUID, store: WKWebsiteDataStore) {
        configuration.webExtensionController = profile(profileID, store: store).controller
        WebKitExtensionPageScripts.install(in: configuration.userContentController)
        storefront.install(in: configuration.userContentController)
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
        }
    }

    func movePin(_ command: MoveEngineExtensionPin) {
        opened(command.profileID)?.movePin(command.extensionID, before: command.beforeExtensionID)
        report(command.profileID)
    }

    func erase(_ profileID: UUID) {
        if let profile = profiles.removeValue(forKey: profileID) {
            profile.erase()
        } else {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(profileID.uuidString))
        }
    }

    // MARK: - Actions - Installs

    func isInstalling(_ extensionID: String) -> Bool { installs.values.contains { $0.extensionID == extensionID } }

    func download(_ command: DownloadExtension) {
        let task = Task { [weak self] in
            do {
                let archive = try await Self.archive(of: command.extensionID)
                guard let self, self.installs[command.installID] != nil else {
                    try? FileManager.default.removeItem(at: archive)
                    return
                }
                self.installs[command.installID]?.archive = archive
                self.binding?.report(ExtensionDownloaded(installID: command.installID))
            } catch {
                let reason: ExtensionInstallFailure =
                    error is ChromeExtensionPackage.Failure ? .refused : .downloadFailed
                self?.fail(command.installID, in: command.profileID, for: reason)
            }
        }
        installs[command.installID] = Install(extensionID: command.extensionID, download: task)
    }

    /// Downloads the extension's package from the Chrome Web Store, checks
    /// its signatures and keeps its files.
    private nonisolated static func archive(of extensionID: String) async throws -> URL {
        var components = URLComponents(string: "https://clients2.google.com/service/update2/crx")
        components?.queryItems = [
            URLQueryItem(name: "response", value: "redirect"),
            URLQueryItem(name: "prodversion", value: chromeVersion),
            URLQueryItem(name: "acceptformat", value: "crx3"),
            URLQueryItem(name: "x", value: "id=\(extensionID)&installsource=ondemand&uc"),
        ]
        guard let url = components?.url else { throw URLError(.badURL) }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (file, response) = try await session.download(from: url)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let package = try ChromeExtensionPackage(
            verifying: Data(contentsOf: file, options: .mappedIfSafe), as: extensionID)
        let archive = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).zip")
        try package.archive.write(to: archive)
        return archive
    }

    func install(_ command: InstallExtensionPackage) {
        guard let install = installs[command.installID], let archive = install.archive else {
            return fail(command.installID, in: command.profileID, for: .refused)
        }
        Task { [weak self] in
            guard let web = try? await WKWebExtension(resourceBaseURL: archive) else {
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
                        extensionID: install.extensionID, name: web.displayName ?? "",
                        version: web.displayVersion ?? web.version ?? "", summary: web.displayDescription ?? "",
                        permissions: web.accessDescriptions,
                        icon: web.icon(for: CGSize(width: 64, height: 64))?.tiffRepresentation,
                        canWithholdSiteAccess: false, withholdsSiteAccess: false)))
        }
    }

    func settle(_ command: SettleExtensionInstall) {
        guard let question = questions.removeValue(forKey: command.promptID) else { return }
        guard command.accepted, let archive = installs[question.installID]?.archive,
            let profile = opened(question.profileID)
        else { return fail(question.installID, in: question.profileID, for: .canceled) }
        Task { [weak self] in
            do {
                try await profile.install(
                    WebKitExtensionRecord(id: question.extensionID, granting: question.web), from: archive)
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
        if let archive = install.archive { try? FileManager.default.removeItem(at: archive) }
        storefront.refresh()
    }

    private func fail(_ installID: UUID, in profileID: UUID, for reason: ExtensionInstallFailure) {
        binding?.report(ExtensionInstallFailed(installID: installID, profileID: profileID, reason: reason))
        guard reason != .canceled else { return }
        BrowserNoticeCenter.shared.post(
            BrowserNotice(message: String(localized: reason.message), systemImage: "puzzlepiece.extension"))
    }

    // MARK: - Actions - Requests

    /// Asks the core for an intent, saying why when it refuses.
    @discardableResult
    func send(_ intent: some Intent) -> Bool {
        guard let core else { return false }
        do {
            _ = try core.send(intent)
            return true
        } catch {
            if let message = error.message {
                BrowserNoticeCenter.shared.post(
                    BrowserNotice(message: String(localized: message), systemImage: "puzzlepiece.extension"))
            }
            return false
        }
    }

    /// Asks the person whether to add the extension the core verified.
    func ask(_ asked: ExtensionInstallAsked) {
        guard questions[asked.promptID] != nil else { return }
        let question = asked.question
        let alert = NSAlert()
        alert.messageText = String(localized: "Add “\(question.name.isEmpty ? question.extensionID : question.name)”?")
        alert.informativeText =
            question.permissions.isEmpty
            ? String(localized: "It doesn’t ask for any special access.")
            : String(localized: "It can:") + "\n" + question.permissions.map { "• \($0)" }.joined(separator: "\n")
        alert.icon = question.icon.flatMap(NSImage.init(data:))
        alert.addButton(withTitle: String(localized: "Add Extension"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        present(alert) { [weak self] accepted in
            self?.send(
                AnswerExtensionInstall(
                    promptID: asked.promptID, accepted: accepted, withholdsSiteAccess: false, copySpaceIDs: []))
        }
    }

    /// Confirms removing the extension from `space`.
    func confirmRemoval(_ extensionID: String, in space: SpaceModel) {
        guard let record = profiles[space.profileID]?.record(extensionID) else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Remove “\(record.name)”?")
        alert.informativeText = String(localized: "Its settings and data are removed too.")
        alert.addButton(withTitle: String(localized: "Remove")).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel"))
        let spaceID = space.id
        present(alert) { [weak self] accepted in
            if accepted { self?.change(extensionID, .remove, in: spaceID) }
        }
    }

    private func present(_ alert: NSAlert, answer: @escaping @MainActor (Bool) -> Void) {
        guard let window = windows().first?.presentationWindow else {
            return answer(alert.runModal() == .alertFirstButtonReturn)
        }
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated { answer(response == .alertFirstButtonReturn) }
        }
    }

    func change(_ extensionID: String, _ change: ExtensionChange, in spaceID: UUID) {
        send(ChangeExtension(spaceID: spaceID, engine: .webKit, extensionID: extensionID, change: change))
    }

    // MARK: - Actions - Toolbar

    /// Runs the extension's action on the tab `pool` shows, as a click on its icon does.
    func perform(_ extensionID: String, in pool: BrowserPagePool) {
        guard let space = pool.browser.shownSpace, let profile = profiles[space.profileID],
            let context = profile.contexts[extensionID]
        else { return }
        pages.personActed()
        context.performAction(for: profile.activeTab(in: pool))
    }

    func openOptions(_ extensionID: String, in space: SpaceModel) {
        guard let context = profiles[space.profileID]?.contexts[extensionID], let url = context.optionsPageURL
        else { return }
        pages.show(url, of: context)
    }

    /// Runs the shortcut an extension of `profileID` binds to `event`.
    func performCommand(for event: NSEvent, in profileID: UUID) -> Bool {
        guard let profile = profiles[profileID] else { return false }
        pages.personActed()
        return profile.records.contains { profile.contexts[$0.id]?.performCommand(for: event) == true }
    }

    /// Opens a page an extension's own window linked to in the browser.
    func openInBrowser(_ url: URL) {
        guard let pool = windows().first, pool.browser.openNewTab(url: url) != nil else { return }
        pool.select()
        pool.presentationWindow?.makeKeyAndOrderFront(nil)
    }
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
            let popover = action.popupPopover, let window = pools(showing: profile.id).first?.presentationWindow
        else { return }
        popover.behavior = .transient
        if let anchor = WebKitExtensionAnchor.view(for: extensionID, in: window) {
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: anchor.isFlipped ? .maxY : .minY)
        } else if let content = window.contentView {
            let top = content.isFlipped ? content.safeAreaInsets.top : content.bounds.maxY - content.safeAreaInsets.top
            popover.show(
                relativeTo: NSRect(x: content.bounds.maxX - 40, y: top, width: 1, height: 1), of: content,
                preferredEdge: content.isFlipped ? .maxY : .minY)
        }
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
        let alert = NSAlert()
        alert.messageText = String(localized: "“\(name)” wants more access")
        alert.informativeText = access.map { "• \($0)" }.joined(separator: "\n")
        alert.addButton(withTitle: String(localized: "Allow"))
        alert.addButton(withTitle: String(localized: "Don’t Allow"))
        return await withCheckedContinuation { continuation in
            present(alert) { continuation.resume(returning: $0) }
        }
    }

    private func remember(
        permissions: Set<String> = [], sites: Set<String> = [], for context: WKWebExtensionContext
    ) {
        guard let profile = profile(of: context), let extensionID = profile.identifier(of: context) else { return }
        profile.allow(permissions: permissions, sites: sites, for: extensionID)
    }
}
