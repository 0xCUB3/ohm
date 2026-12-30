import Foundation
import OSLog
import Observation
import WebKit

/// One profile's extensions on disk, shared controller, and visible tabs/windows.
@available(macOS 15.4, *)
@Observable
@MainActor
final class WebKitExtensionProfile {
    // MARK: - Static Variables

    private static let manifestName = "extensions.json"
    private static let pageScheme = "webkit-extension"
    private static let logger = Logger(subsystem: "app.ohm.browser", category: "WebKitExtensions")
    /// WebKit marks extensions as newly installed in controllers older than 5 seconds.
    private static let freshness = Duration.seconds(5)
    /// Window after startup during which an extension may open its first-run page.
    private static let firstRunLifetime = Duration.seconds(10)

    // MARK: - Variables

    let id: UUID
    /// Created with the profile's first page so WebKit doesn't treat restored extensions as new.
    @ObservationIgnored private(set) lazy var controller = makeController()
    private(set) var records: [WebKitExtensionRecord]
    private(set) var contexts: [String: WKWebExtensionContext] = [:]
    private(set) var revision = 0
    private(set) var lastManifestError: String?
    @ObservationIgnored private(set) var tabs: [UUID: WebKitExtensionTab] = [:]
    @ObservationIgnored private var windows: [UUID: WebKitExtensionWindow] = [:]
    @ObservationIgnored private var windowByPageID: [UUID: WebKitExtensionWindow] = [:]
    @ObservationIgnored private var activeTabs: [UUID: UUID] = [:]
    @ObservationIgnored private var follows = 0
    @ObservationIgnored private var starts: [String: ContinuousClock.Instant] = [:]
    @ObservationIgnored private let store: WKWebsiteDataStore
    @ObservationIgnored private weak var delegate: (any WKWebExtensionControllerDelegate)?
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let packages: WebKitExtensionPackages
    @ObservationIgnored private let encoder = JSONEncoder()
    /// Lazily started on the profile's first page so unused profiles cost nothing.
    @ObservationIgnored private(set) var isStarted = false
    @ObservationIgnored private let pools: @MainActor () -> [BrowserPlatformPagePool]

    // MARK: - Initializers

    init(
        id: UUID, folder: URL, records: [WebKitExtensionRecord], packages: WebKitExtensionPackages,
        store: WKWebsiteDataStore,
        delegate: any WKWebExtensionControllerDelegate, pools: @escaping @MainActor () -> [BrowserPlatformPagePool]
    ) {
        (self.id, self.folder, self.packages, self.store, self.delegate, self.pools) = (
            id, folder, packages, store, delegate, pools
        )
        self.records = records
    }
    private func makeController() -> WKWebExtensionController {
        let config: WKWebExtensionController.Configuration =
            store.isPersistent ? .init(identifier: id) : .nonPersistent()
        config.defaultWebsiteDataStore = store
        let controller = WKWebExtensionController(configuration: config)
        controller.delegate = delegate
        return controller
    }

    // MARK: - Actions - Running

    func start() async {
        guard !isStarted else { return }
        isStarted = true
        _ = controller
        for record in records where record.enabled && record.isNew != true {
            do { try await run(record) } catch { recordManifestError(error, action: "start \(record.id)") }
        }
        if records.contains(where: { $0.isNew == true }) { Task { await startNew() } }
        for tab in tabs.values {
            guard let webView = tab.page?.webView, let url = webView.url,
                contexts.values.contains(where: { $0.hasInjectedContent(for: url) })
            else { continue }
            webView.reload()
        }
    }
    private func startNew() async {
        try? await Task.sleep(for: Self.freshness + .seconds(1))
        for record in records where record.isNew == true && record.enabled {
            do { try await run(record) } catch { recordManifestError(error, action: "start \(record.id)") }
        }
    }
    private func run(_ record: WebKitExtensionRecord, isAdded: Bool = false) async throws {
        let web = try await web(of: record)
        // Re-check in case the extension was disabled or removed while loading.
        guard contexts[record.id] == nil, let current = self.record(record.id), current.enabled else { return }
        let context = WKWebExtensionContext(for: web)
        context.uniqueIdentifier = record.id
        // Fixed base URL keeps extension page storage stable across launches.
        if let base = URL(string: "\(Self.pageScheme)://\(record.id)/") { context.baseURL = base }
        current.grant(to: context)
        // Non-persistent stores are used only for private browsing; private pages never attach this controller.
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
        if let context = contexts.removeValue(forKey: extensionID) { try? controller.unload(context) }
    }
    func mayRepeatFirstRun(_ context: WKWebExtensionContext) -> Bool {
        identifier(of: context).flatMap { starts[$0] }.map { $0.duration(to: .now) < Self.firstRunLifetime } ?? false
    }

    // MARK: - Actions - Records

    func record(_ extensionID: String) -> WebKitExtensionRecord? { records.first { $0.id == extensionID } }
    func identifier(of context: WKWebExtensionContext) -> String? { contexts.first { $0.value === context }?.key }
    func web(of record: WebKitExtensionRecord) async throws -> WKWebExtension {
        try await WKWebExtension(resourceBaseURL: archive(of: record))
    }
    func install(_ record: WebKitExtensionRecord, isAdded: Bool = false) async throws {
        let former = self.record(record.id)
        defer {
            if former?.package == nil, self.record(record.id)?.package != nil {
                try? FileManager.default.removeItem(at: legacyArchive(of: record.id))
            }
        }
        guard isStarted else { return try await keep(record) }
        stop(record.id)
        upsert(record)
        do {
            try await run(record, isAdded: isAdded)
            try save()
            lastManifestError = nil
        } catch {
            stop(record.id)
            if let former {
                upsert(former)
            } else {
                records.removeAll { $0.id == record.id }
            }
            recordManifestError(error, action: "install \(record.id)")
            if let former { try? await run(former) }
            throw error
        }
    }
    private func keep(_ record: WebKitExtensionRecord) async throws {
        let trial = WKWebExtensionController(configuration: .nonPersistent())
        let context = try await WKWebExtensionContext(for: web(of: record))
        try trial.load(context)
        try? trial.unload(context)
        var record = record
        record.isNew = self.record(record.id).map(\.isNew) ?? true
        let previousRecords = records
        upsert(record)
        do {
            try save()
            lastManifestError = nil
        } catch {
            records = previousRecords
            recordManifestError(error, action: "keep \(record.id)")
            throw error
        }
        if isStarted { await startNew() }
    }
    func setEnabled(_ enabled: Bool, _ extensionID: String) async {
        guard update(extensionID, { $0.enabled = enabled }), let record = record(extensionID) else { return }
        if !enabled {
            stop(extensionID)
        } else if isStarted {
            do { try await run(record) } catch { recordManifestError(error, action: "enable \(extensionID)") }
        }
    }
    /// Updates site access and restarts the extension if running so injected scripts stay scoped.
    func setAccess(_ access: ExtensionSiteAccess, _ extensionID: String) async {
        guard let record = record(extensionID), let web = try? await web(of: record) else { return }
        guard
            update(
                extensionID,
                {
                    $0.asksForSites = !web.allRequestedMatchPatterns.isEmpty
                    $0.onlyOnSites = access.onlyOnSites
                    $0.sites = Set(
                        access.onlyOnSites
                            ? access.sites.map(WebKitExtensionRecord.pattern(for:))
                            : web.allRequestedMatchPatterns.map(\.string))
                })
        else { return }
        guard contexts[extensionID] != nil, let record = self.record(extensionID) else { return }
        stop(extensionID)
        do { try await run(record) } catch { recordManifestError(error, action: "update access for \(extensionID)") }
    }
    func setPinned(_ pinned: Bool, _ extensionID: String) { update(extensionID) { $0.pinned = pinned } }
    func allow(permissions: Set<String> = [], sites: Set<String> = [], for extensionID: String) {
        update(extensionID) {
            $0.permissions.formUnion(permissions)
            $0.sites.formUnion(sites)
        }
    }
    func remove(_ extensionID: String) async {
        let previous = records
        records.removeAll { $0.id == extensionID }
        do {
            try save()
            lastManifestError = nil
        } catch {
            records = previous
            recordManifestError(error, action: "remove \(extensionID)")
            return
        }
        stop(extensionID)
        try? FileManager.default.removeItem(at: legacyArchive(of: extensionID))
        let types = WKWebExtensionController.allExtensionDataTypes
        let controller = isStarted ? controller : makeController()
        let stored = await controller.dataRecords(ofTypes: types).filter { $0.uniqueIdentifier == extensionID }
        // Guard against re-installation while data records were being fetched.
        if !stored.isEmpty, record(extensionID) == nil { await controller.removeData(ofTypes: types, from: stored) }
    }
    func erase() {
        for extensionID in Array(contexts.keys) { stop(extensionID) }
        records = []
        try? FileManager.default.removeItem(at: folder)
    }
    private func upsert(_ record: WebKitExtensionRecord) {
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index] = record
        } else {
            records.append(record)
        }
    }
    @discardableResult
    private func update(_ extensionID: String, _ change: (inout WebKitExtensionRecord) -> Void) -> Bool {
        guard let index = records.firstIndex(where: { $0.id == extensionID }) else { return false }
        let previous = records[index]
        change(&records[index])
        do {
            try save()
            lastManifestError = nil
            return true
        } catch {
            records[index] = previous
            recordManifestError(error, action: "update \(extensionID)")
            return false
        }
    }
    private func recordManifestError(_ error: any Error, action: String) {
        lastManifestError = error.localizedDescription
        Self.logger.error(
            "Extension profile failed to \(action, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
    private func save() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try encoder.encode(records).write(to: folder.appendingPathComponent(Self.manifestName), options: .atomic)
    }
    private func archive(of record: WebKitExtensionRecord) -> URL {
        record.package.map(packages.file) ?? legacyArchive(of: record.id)
    }
    private func legacyArchive(of extensionID: String) -> URL { folder.appendingPathComponent("\(extensionID).zip") }
    static func loadRecords(from folder: URL) -> [WebKitExtensionRecord] {
        let data = try? Data(contentsOf: folder.appendingPathComponent(manifestName))
        return data.flatMap { try? JSONDecoder().decode([WebKitExtensionRecord].self, from: $0) } ?? []
    }
    static func packageNames(in folder: URL) -> Set<String> { Set(loadRecords(from: folder).compactMap(\.package)) }

    // MARK: - Actions - Tabs

    func opened(_ page: WebKitEnginePage) {
        let tab = WebKitExtensionTab(page: page, profile: self)
        tabs[page.id] = tab
        // The window places the page after the engine creates it.
        Task { [weak self] in
            guard let self, self.tabs[page.id] === tab else { return }
            self.controller.didOpenTab(tab)
            self.followWindows()
        }
    }
    func closed(_ pageID: UUID) {
        windowByPageID.removeValue(forKey: pageID)
        if let tab = tabs.removeValue(forKey: pageID) { controller.didCloseTab(tab, windowIsClosing: false) }
    }
    func changed(_ property: WKWebExtension.TabChangedProperties, of tab: WebKitExtensionTab) {
        if tabs[tab.pageID] === tab { controller.didChangeTabProperties(property, for: tab) }
    }
    func actionChanged() { revision &+= 1 }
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
        if let cached = windowByPageID[tab.pageID], cached.pool != nil, cached.model(of: tab) != nil {
            return cached
        }
        if let found = openWindows.first(where: { $0.model(of: tab) != nil }) {
            windowByPageID[tab.pageID] = found
            return found
        }
        windowByPageID.removeValue(forKey: tab.pageID)
        return nil
    }
    func activeTab(in pool: BrowserPlatformPagePool?) -> WebKitExtensionTab? {
        pool?.activePage.flatMap { tabs[$0.corePage.id] }
    }
    /// Reports closed windows and newly active tabs; only the latest invocation keeps observing.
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
        let ids = Set(windows(of: pools).compactMap(\.pool?.windowID))
        for (windowID, window) in windows where !ids.contains(windowID) {
            windows[windowID] = nil
            windowByPageID = windowByPageID.filter { $0.value !== window }
            controller.didCloseWindow(window)
        }
        for (windowID, pageID) in shown where activeTabs[windowID] != pageID {
            guard let tab = tabs[pageID] else { continue }
            controller.didActivateTab(tab, previousActiveTab: activeTabs[windowID].flatMap { tabs[$0] })
        }
        activeTabs = shown
    }
}
