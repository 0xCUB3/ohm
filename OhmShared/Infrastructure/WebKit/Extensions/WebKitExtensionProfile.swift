import Foundation
import Observation
import WebKit

/// The extensions of one profile: what it keeps on disk, the controller its
/// pages share, and the tabs and windows those extensions see.
@available(macOS 15.4, *)
@Observable
@MainActor
final class WebKitExtensionProfile {
    // MARK: - Static Variables

    private static let manifestName = "extensions.json"
    private static let pageScheme = "webkit-extension"
    /// WebKit tells an extension it was just installed whenever it loads into
    /// a controller older than five seconds, and never in a newer one.
    private static let freshness = Duration.seconds(5)
    /// How long after it started an extension may still be opening its
    /// first-run page. Some wait a second or two before they do.
    private static let firstRunLifetime = Duration.seconds(10)

    // MARK: - Variables

    let id: UUID
    /// Made with the profile's first page, which starts the extensions while
    /// it is new, so WebKit doesn't take them for just installed.
    @ObservationIgnored private(set) lazy var controller = makeController()
    private(set) var records: [WebKitExtensionRecord]
    /// The extensions running now, by identifier.
    private(set) var contexts: [String: WKWebExtensionContext] = [:]
    /// Advances when a badge or icon changed, so the toolbar reads it again.
    private(set) var revision = 0
    @ObservationIgnored private(set) var tabs: [UUID: WebKitExtensionTab] = [:]
    @ObservationIgnored private var windows: [UUID: WebKitExtensionWindow] = [:]
    @ObservationIgnored private var activeTabs: [UUID: UUID] = [:]
    @ObservationIgnored private var follows = 0
    /// When each extension started, other than one the person just added.
    @ObservationIgnored private var starts: [String: ContinuousClock.Instant] = [:]
    @ObservationIgnored private let store: WKWebsiteDataStore
    @ObservationIgnored private weak var delegate: (any WKWebExtensionControllerDelegate)?
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let packages: WebKitExtensionPackages
    @ObservationIgnored private let encoder = JSONEncoder()
    /// The extensions run from the profile's first page on, so a profile no
    /// page uses costs nothing.
    @ObservationIgnored private(set) var isStarted = false
    /// The browser windows showing one of the profile's unlocked Spaces, the front one first.
    @ObservationIgnored private let pools: @MainActor () -> [BrowserPlatformPagePool]

    // MARK: - Initializers

    init(
        id: UUID, folder: URL, packages: WebKitExtensionPackages, store: WKWebsiteDataStore,
        delegate: any WKWebExtensionControllerDelegate,
        pools: @escaping @MainActor () -> [BrowserPlatformPagePool]
    ) {
        self.id = id
        self.folder = folder
        self.packages = packages
        self.store = store
        self.delegate = delegate
        self.pools = pools
        let manifest = try? Data(contentsOf: folder.appendingPathComponent(Self.manifestName))
        records = manifest.flatMap { try? JSONDecoder().decode([WebKitExtensionRecord].self, from: $0) } ?? []
    }

    private func makeController() -> WKWebExtensionController {
        let configuration: WKWebExtensionController.Configuration =
            store.isPersistent ? .init(identifier: id) : .nonPersistent()
        configuration.defaultWebsiteDataStore = store
        let controller = WKWebExtensionController(configuration: configuration)
        controller.delegate = delegate
        return controller
    }

    // MARK: - Actions - Running

    /// Starts every extension that is on, once. A page that loaded first, as a
    /// restored tab can, loads again when one of them runs on it.
    func start() async {
        guard !isStarted else { return }
        isStarted = true
        _ = controller
        for record in records where record.enabled && record.isNew != true { try? await run(record) }
        if records.contains(where: { $0.isNew == true }) { Task { await startNew() } }
        for tab in tabs.values {
            guard let webView = tab.page?.webView, let url = webView.url,
                contexts.values.contains(where: { $0.hasInjectedContent(for: url) })
            else { continue }
            webView.reload()
        }
    }

    /// Starts what was added while no page used the profile, once WebKit
    /// tells it that it was installed.
    private func startNew() async {
        try? await Task.sleep(for: Self.freshness + .seconds(1))
        for record in records where record.isNew == true && record.enabled { try? await run(record) }
    }

    /// Runs `record`'s extension, which the person just added when `isAdded`.
    private func run(_ record: WebKitExtensionRecord, isAdded: Bool = false) async throws {
        let web = try await web(of: record)
        // It may have been turned off or removed while its files were read.
        guard contexts[record.id] == nil, let current = self.record(record.id), current.enabled else { return }
        let context = WKWebExtensionContext(for: web)
        context.uniqueIdentifier = record.id
        // A fixed address keeps what its own pages stored between launches.
        if let base = URL(string: "\(Self.pageScheme)://\(record.id)/") { context.baseURL = base }
        current.grant(to: context)
        // WebKit takes a store kept only in memory for private browsing. The
        // browser's private pages never get this controller.
        context.hasAccessToPrivateData = !controller.configuration.isPersistent
        starts[record.id] = isAdded ? nil : .now
        try controller.load(context)
        contexts[record.id] = context
        for tab in tabs.values {
            guard let page = tab.page, page.ownsUserContentController else { continue }
            WebKitExtensionPageScripts.install(in: page.webView.configuration.userContentController)
        }
        if current.isNew == true { update(record.id) { $0.isNew = nil } }
        if current.options != context.optionsPageURL?.absoluteString {
            update(record.id) { $0.options = context.optionsPageURL?.absoluteString }
        }
        if web.hasBackgroundContent { context.loadBackgroundContent { _ in } }
    }

    private func stop(_ extensionID: String) {
        guard let context = contexts.removeValue(forKey: extensionID) else { return }
        try? controller.unload(context)
    }

    /// Whether what `context`'s extension opens by itself now may be its
    /// first-run page, though the person has had the extension. One that
    /// starts again, or reaches WebKit from another engine, can take itself
    /// for new.
    func mayRepeatFirstRun(_ context: WKWebExtensionContext) -> Bool {
        identifier(of: context).flatMap { starts[$0] }.map { $0.duration(to: .now) < Self.firstRunLifetime } ?? false
    }

    // MARK: - Actions - Records

    func record(_ extensionID: String) -> WebKitExtensionRecord? { records.first { $0.id == extensionID } }

    func identifier(of context: WKWebExtensionContext) -> String? {
        contexts.first { $0.value === context }?.key
    }

    /// The extension `record` names, read from its package.
    func web(of record: WebKitExtensionRecord) async throws -> WKWebExtension {
        try await WKWebExtension(resourceBaseURL: archive(of: record))
    }

    /// Adds `record`, in place of an older version, once WebKit could run it.
    /// `isAdded` says the person just added it. A profile no page uses yet
    /// only tries it, and starts it as new with its first page.
    func install(_ record: WebKitExtensionRecord, isAdded: Bool = false) async throws {
        let former = self.record(record.id)
        defer {
            if former?.package == nil, self.record(record.id)?.package != nil {
                try? FileManager.default.removeItem(at: legacyArchive(of: record.id))
            }
        }
        guard isStarted else { return try await keep(record) }
        stop(record.id)
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index] = record
        } else {
            records.append(record)
        }
        do {
            try await run(record, isAdded: isAdded)
            try save()
        } catch {
            guard let former else {
                await remove(record.id)
                throw error
            }
            update(record.id) { $0 = former }
            try? await run(former)
            throw error
        }
    }

    /// Keeps `record` for the profile's first page to start, once a controller
    /// that stores nothing could load it.
    private func keep(_ record: WebKitExtensionRecord) async throws {
        let trial = WKWebExtensionController(configuration: .nonPersistent())
        let context = try await WKWebExtensionContext(for: web(of: record))
        try trial.load(context)
        try? trial.unload(context)
        var record = record
        let index = records.firstIndex { $0.id == record.id }
        record.isNew = index.map { records[$0].isNew } ?? true
        if let index { records[index] = record } else { records.append(record) }
        try save()
        if isStarted { await startNew() }
    }

    func setEnabled(_ enabled: Bool, _ extensionID: String) async {
        guard update(extensionID, { $0.enabled = enabled }), let record = record(extensionID) else { return }
        if !enabled { stop(extensionID) } else if isStarted { try? await run(record) }
    }

    /// Lets the extension use the websites `access` names, or every one it
    /// asks for. A running one starts again, so its scripts keep to them.
    func setAccess(_ access: ExtensionSiteAccess, _ extensionID: String) async {
        guard let record = record(extensionID), let web = try? await web(of: record) else { return }
        update(extensionID) {
            $0.asksForSites = !web.allRequestedMatchPatterns.isEmpty
            $0.onlyOnSites = access.onlyOnSites
            $0.sites =
                access.onlyOnSites
                ? Set(access.sites.map(WebKitExtensionRecord.pattern(for:)))
                : Set(web.allRequestedMatchPatterns.map(\.string))
        }
        guard contexts[extensionID] != nil, let record = self.record(extensionID) else { return }
        stop(extensionID)
        try? await run(record)
    }

    func setPinned(_ pinned: Bool, _ extensionID: String) {
        update(extensionID) { $0.pinned = pinned }
    }

    /// Keeps access the person gave an extension that asked for more.
    func allow(permissions: Set<String> = [], sites: Set<String> = [], for extensionID: String) {
        update(extensionID) {
            $0.permissions.formUnion(permissions)
            $0.sites.formUnion(sites)
        }
    }

    /// Removes the extension, its files and everything it stored, whether or
    /// not it runs.
    func remove(_ extensionID: String) async {
        records.removeAll { $0.id == extensionID }
        try? save()
        stop(extensionID)
        try? FileManager.default.removeItem(at: legacyArchive(of: extensionID))
        let types = WKWebExtensionController.allExtensionDataTypes
        let controller = isStarted ? controller : makeController()
        let stored = await controller.dataRecords(ofTypes: types).filter { $0.uniqueIdentifier == extensionID }
        // It may have been added again meanwhile.
        if !stored.isEmpty, record(extensionID) == nil { await controller.removeData(ofTypes: types, from: stored) }
    }

    /// Stops every extension and forgets the profile's folder.
    func erase() {
        for extensionID in Array(contexts.keys) { stop(extensionID) }
        records = []
        try? FileManager.default.removeItem(at: folder)
    }

    @discardableResult
    private func update(_ extensionID: String, _ change: (inout WebKitExtensionRecord) -> Void) -> Bool {
        guard let index = records.firstIndex(where: { $0.id == extensionID }) else { return false }
        change(&records[index])
        try? save()
        return true
    }

    private func save() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try encoder.encode(records).write(
            to: folder.appendingPathComponent(Self.manifestName), options: .atomic)
    }

    private func archive(of record: WebKitExtensionRecord) -> URL {
        record.package.map(packages.file) ?? legacyArchive(of: record.id)
    }

    private func legacyArchive(of extensionID: String) -> URL { folder.appendingPathComponent("\(extensionID).zip") }

    /// The package names the profile in `folder` uses.
    static func packageNames(in folder: URL) -> Set<String> {
        let manifest = try? Data(contentsOf: folder.appendingPathComponent(manifestName))
        let records = manifest.flatMap { try? JSONDecoder().decode([WebKitExtensionRecord].self, from: $0) } ?? []
        return Set(records.compactMap(\.package))
    }

    // MARK: - Actions - Tabs

    func opened(_ page: WebKitEnginePage) {
        let tab = WebKitExtensionTab(page: page, profile: self)
        tabs[page.id] = tab
        // The window places the page after the engine made it.
        Task { [weak self] in
            guard let self, self.tabs[page.id] === tab else { return }
            self.controller.didOpenTab(tab)
            self.followWindows()
        }
    }

    func closed(_ pageID: UUID) {
        guard let tab = tabs.removeValue(forKey: pageID) else { return }
        controller.didCloseTab(tab, windowIsClosing: false)
    }

    func changed(_ property: WKWebExtension.TabChangedProperties, of tab: WebKitExtensionTab) {
        guard tabs[tab.pageID] === tab else { return }
        controller.didChangeTabProperties(property, for: tab)
    }

    func actionChanged() { revision &+= 1 }

    /// The button of an extension for the tab showing in `pool`'s window.
    func action(of extensionID: String, in pool: BrowserPlatformPagePool?) -> BrowserExtensionAction? {
        _ = revision
        guard let context = contexts[extensionID] else { return nil }
        let activeTab = activeTab(in: pool)
        let isActive = activeTab?.page?.webView.url.map { context.hasInjectedContent(for: $0) } ?? false
        return context.action(for: activeTab).map {
            BrowserExtensionAction(
                icon: $0.icon(for: CGSize(width: 32, height: 32)), badge: $0.badgeText, label: $0.label,
                isEnabled: $0.isEnabled, hasPopup: $0.presentsPopup, isActive: isActive)
        }
    }

    // MARK: - Actions - Windows

    /// The windows extensions may see, the front one first.
    var openWindows: [WebKitExtensionWindow] { windows(of: pools()) }

    private func windows(of pools: [BrowserPlatformPagePool]) -> [WebKitExtensionWindow] {
        pools.map { pool in
            if let window = windows[pool.windowID], window.pool === pool { return window }
            let window = WebKitExtensionWindow(pool: pool, profile: self)
            windows[pool.windowID] = window
            return window
        }
    }

    func window(holding tab: WebKitExtensionTab) -> WebKitExtensionWindow? {
        openWindows.first { $0.model(of: tab) != nil }
    }

    /// The tab showing in `pool`'s window.
    func activeTab(in pool: BrowserPlatformPagePool?) -> WebKitExtensionTab? {
        pool?.activePage.flatMap { tabs[$0.corePage.id] }
    }

    /// Tells the extensions which windows and tabs came forward, now and
    /// each time that changes. Every page that opens asks for it, and only the
    /// latest call goes on following.
    func followWindows() {
        follows &+= 1
        let follow = follows
        let (pools, shown) = withObservationTracking {
            let pools = pools()
            let pages = pools.compactMap { pool in pool.activePage.map { (pool.windowID, $0.corePage.id) } }
            return (pools, Dictionary(pages, uniquingKeysWith: { first, _ in first }))
        } onChange: { [weak self] in
            Task { @MainActor in if self?.follows == follow { self?.followWindows() } }
        }
        let open = windows(of: pools)
        let ids = Set(open.compactMap(\.pool?.windowID))
        for (windowID, window) in windows where !ids.contains(windowID) {
            windows[windowID] = nil
            controller.didCloseWindow(window)
        }
        for (windowID, pageID) in shown where activeTabs[windowID] != pageID {
            guard let tab = tabs[pageID] else { continue }
            controller.didActivateTab(tab, previousActiveTab: activeTabs[windowID].flatMap { tabs[$0] })
        }
        activeTabs = shown
    }
}
