import Foundation
import Observation
import WebKit

/// The extensions of one profile: what it keeps on disk, the controller its
/// pages share, and the tabs and windows those extensions see.
@available(macOS 15.4, *)
@Observable
@MainActor
final class WebKitExtensionProfile {
    // MARK: - Types

    /// What an extension's button shows for one tab.
    struct Action {
        let icon: NSImage?
        let badge: String
        let label: String
        let isEnabled: Bool
    }

    // MARK: - Static Variables

    private static let manifestName = "extensions.json"
    private static let pageScheme = "webkit-extension"

    // MARK: - Variables

    let id: UUID
    let controller: WKWebExtensionController
    private(set) var records: [WebKitExtensionRecord]
    /// The extensions running now, by identifier.
    private(set) var contexts: [String: WKWebExtensionContext] = [:]
    /// Advances when a badge or icon changed, so the toolbar reads it again.
    private(set) var revision = 0
    @ObservationIgnored private(set) var tabs: [UUID: WebKitExtensionTab] = [:]
    @ObservationIgnored private var windows: [UUID: WebKitExtensionWindow] = [:]
    @ObservationIgnored private var activeTabs: [UUID: UUID] = [:]
    @ObservationIgnored private let folder: URL
    /// The browser windows showing one of the profile's unlocked Spaces, the front one first.
    @ObservationIgnored private let pools: @MainActor () -> [BrowserPagePool]

    // MARK: - Initializers

    init(
        id: UUID, folder: URL, store: WKWebsiteDataStore, delegate: any WKWebExtensionControllerDelegate,
        pools: @escaping @MainActor () -> [BrowserPagePool]
    ) {
        self.id = id
        self.folder = folder
        self.pools = pools
        let configuration: WKWebExtensionController.Configuration =
            store.isPersistent ? .init(identifier: id) : .nonPersistent()
        configuration.defaultWebsiteDataStore = store
        controller = WKWebExtensionController(configuration: configuration)
        let manifest = try? Data(contentsOf: folder.appendingPathComponent(Self.manifestName))
        records = manifest.flatMap { try? JSONDecoder().decode([WebKitExtensionRecord].self, from: $0) } ?? []
        controller.delegate = delegate
    }

    // MARK: - Actions - Running

    /// Starts every extension that is on. A page that loaded first, as a
    /// restored tab can, loads again when one of them runs on it.
    func start() async {
        for record in records where record.enabled { try? await run(record) }
        for tab in tabs.values {
            guard let webView = tab.page?.webView, let url = webView.url,
                contexts.values.contains(where: { $0.hasInjectedContent(for: url) })
            else { continue }
            webView.reload()
        }
    }

    private func run(_ record: WebKitExtensionRecord) async throws {
        let web = try await WKWebExtension(resourceBaseURL: archive(of: record.id))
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
        try controller.load(context)
        contexts[record.id] = context
        if web.hasBackgroundContent { context.loadBackgroundContent { _ in } }
    }

    private func stop(_ extensionID: String) {
        guard let context = contexts.removeValue(forKey: extensionID) else { return }
        try? controller.unload(context)
    }

    // MARK: - Actions - Records

    func record(_ extensionID: String) -> WebKitExtensionRecord? { records.first { $0.id == extensionID } }

    func identifier(of context: WKWebExtensionContext) -> String? {
        contexts.first { $0.value === context }?.key
    }

    /// Adds `record` with the files at `archive`, in place of an older version.
    func install(_ record: WebKitExtensionRecord, from archive: URL) async throws {
        stop(record.id)
        let destination = self.archive(of: record.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.copyItem(at: archive, to: destination)
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index] = record
        } else {
            records.append(record)
        }
        do {
            try await run(record)
            try save()
        } catch {
            await remove(record.id)
            throw error
        }
    }

    func setEnabled(_ enabled: Bool, _ extensionID: String) async {
        guard update(extensionID, { $0.enabled = enabled }), let record = record(extensionID) else { return }
        if enabled { try? await run(record) } else { stop(extensionID) }
    }

    func setPinned(_ pinned: Bool, _ extensionID: String) {
        update(extensionID) { $0.pinned = pinned }
    }

    func movePin(_ extensionID: String, before otherID: String?) {
        guard let index = records.firstIndex(where: { $0.id == extensionID }) else { return }
        let record = records.remove(at: index)
        records.insert(record, at: otherID.flatMap { id in records.firstIndex { $0.id == id } } ?? records.endIndex)
        try? save()
    }

    /// Keeps access the person gave an extension that asked for more.
    func allow(permissions: Set<String> = [], sites: Set<String> = [], for extensionID: String) {
        update(extensionID) {
            $0.permissions.formUnion(permissions)
            $0.sites.formUnion(sites)
        }
    }

    /// Removes the extension, its files and everything it stored.
    func remove(_ extensionID: String) async {
        let context = contexts[extensionID]
        records.removeAll { $0.id == extensionID }
        try? save()
        if let context {
            let types = WKWebExtensionController.allExtensionDataTypes
            if let stored = await controller.dataRecord(ofTypes: types, for: context) {
                await controller.removeData(ofTypes: types, from: [stored])
            }
        }
        stop(extensionID)
        try? FileManager.default.removeItem(at: archive(of: extensionID))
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
        try JSONEncoder().encode(records).write(
            to: folder.appendingPathComponent(Self.manifestName), options: .atomic)
    }

    private func archive(of extensionID: String) -> URL { folder.appendingPathComponent("\(extensionID).zip") }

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
    func action(of extensionID: String, in pool: BrowserPagePool?) -> Action? {
        _ = revision
        return contexts[extensionID]?.action(for: activeTab(in: pool)).map {
            Action(
                icon: $0.icon(for: CGSize(width: 32, height: 32)), badge: $0.badgeText, label: $0.label,
                isEnabled: $0.isEnabled)
        }
    }

    // MARK: - Actions - Windows

    /// The windows extensions may see, the front one first.
    var openWindows: [WebKitExtensionWindow] {
        pools().map { pool in
            if let window = windows[pool.windowID], window.pool === pool { return window }
            let window = WebKitExtensionWindow(pool: pool, profile: self)
            windows[pool.windowID] = window
            return window
        }
    }

    func window(holding tab: WebKitExtensionTab) -> WebKitExtensionWindow? {
        openWindows.first { $0.model(of: tab) != nil }
    }

    func window(for pool: BrowserPagePool) -> WebKitExtensionWindow? { openWindows.first { $0.pool === pool } }

    /// The tab showing in `pool`'s window.
    func activeTab(in pool: BrowserPagePool?) -> WebKitExtensionTab? {
        pool?.activePage.flatMap { tabs[$0.corePage.id] }
    }

    /// Tells the extensions which windows and tabs came forward, now and
    /// each time that changes.
    func followWindows() {
        let shown = withObservationTracking {
            Dictionary(
                pools().compactMap { pool in pool.activePage.map { (pool.windowID, $0.corePage.id) } },
                uniquingKeysWith: { first, _ in first })
        } onChange: { [weak self] in
            Task { @MainActor in self?.followWindows() }
        }
        let open = openWindows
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
