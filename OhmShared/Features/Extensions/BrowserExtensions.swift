import Foundation
import Observation

/// The person's extensions on this Mac, whichever engine shows the page. The
/// core keeps the one list each Space has; this shows it, asks the person what
/// the core asks, and sends a click to the engine of the page in front.
@Observable
@MainActor
final class BrowserExtensions: BrowserExtensionHosting {
    // MARK: - Static Variables

    static let storeAddress = URL(string: "https://chromewebstore.google.com/category/extensions")!
    /// How often an install's caller looks again at how it stands.
    private static let installCheckInterval = Duration.milliseconds(250)

    // MARK: - Variables

    /// The engines that run extensions, the one that never has to start first.
    @ObservationIgnored let places: [any BrowserExtensionPlace]
    @ObservationIgnored private weak var core: OhmKernel?
    /// The open browser windows, the front one first.
    @ObservationIgnored let windows: @MainActor () -> [BrowserPlatformPagePool]
    /// Each extension's artwork, which every engine draws from the same file.
    private var icons: [String: BrowserExtensionImage] = [:]

    // MARK: - Initializers

    init(
        places: [any BrowserExtensionPlace], core: OhmKernel,
        windows: @escaping @MainActor () -> [BrowserPlatformPagePool]
    ) {
        self.places = places
        self.core = core
        self.windows = windows
        followList()
    }

    // MARK: - Actions - List

    /// The extensions `space` has, in toolbar order.
    func installed(in space: SpaceModel) -> [InstalledExtension] {
        core?.state.installedExtensions[space.profileID] ?? []
    }

    /// Asks the core for `space`'s list, which starts no engine.
    func list(_ space: SpaceModel) { send(ListExtensions(spaceID: space.id), reportsRefusal: false) }

    /// Restates each store listing's button when a list or an install changes.
    private func followList() {
        withObservationTracking {
            _ = core?.state.installedExtensions
            _ = core?.state.extensionInstalls
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                for place in self.places { place.restateListings() }
                self.followList()
            }
        }
    }

    // MARK: - Actions - Toolbar

    /// The place that runs `item` for `page`: its engine, or with no page, the
    /// first that can. Nil when the page's engine can't.
    func place(for item: InstalledExtension, page: BrowserPlatformPage?) -> (any BrowserExtensionPlace)? {
        let able = places.filter { !item.unavailableEngines.contains($0.engine) }
        guard let engine = page.flatMap(engine(of:)) else { return able.first }
        return able.first { $0.engine == engine }
    }

    func engine(of page: BrowserPlatformPage) -> EngineKind? { core?.state.pages[page.corePage.id]?.engine }

    /// What `item`'s button shows in `pool`'s window.
    func action(of item: InstalledExtension, in pool: BrowserPlatformPagePool, space: SpaceModel)
        -> BrowserExtensionAction
    {
        guard let place = place(for: item, page: pool.activePage) else {
            let title = String(localized: (pool.activePage.flatMap(engine(of:)) ?? .webKit).title)
            return BrowserExtensionAction(
                icon: icons[item.id], label: String(localized: "\(item.name) doesn’t work in \(title)"),
                isEnabled: false)
        }
        var action =
            place.action(of: item.id, for: pool.activePage, in: pool, space: space) ?? BrowserExtensionAction()
        action.icon = action.icon ?? icons[item.id]
        if action.label.isEmpty { action.label = item.name }
        return action
    }

    func icon(of item: InstalledExtension) -> BrowserExtensionImage? { icons[item.id] }

    /// Reads `item`'s artwork from the first engine that has it.
    func loadIcon(of item: InstalledExtension, in space: SpaceModel) async {
        guard icons[item.id] == nil else { return }
        for place in places {
            if let icon = await place.icon(of: item.id, in: space) {
                icons[item.id] = icon
                return
            }
        }
    }

    func perform(_ item: InstalledExtension, in pool: BrowserPlatformPagePool, space: SpaceModel) {
        place(for: item, page: pool.activePage)?.perform(item.id, for: pool.activePage, in: pool, space: space)
    }

    func sidePanel(of item: InstalledExtension, in pool: BrowserPlatformPagePool) -> (@MainActor () -> Void)? {
        place(for: item, page: pool.activePage)?.sidePanel(of: item.id, for: pool.activePage, in: pool)
    }

    /// Opens the settings the extension keeps in the engine of the page in
    /// front, or, from Settings, in `engine`.
    func openOptions(_ item: InstalledExtension, in space: SpaceModel, page: BrowserPlatformPage?) {
        (place(for: item, page: page) ?? place(for: item, page: nil))?.openOptions(item.id, in: space)
    }

    func openOptions(_ item: InstalledExtension, in space: SpaceModel, engine: EngineKind) {
        places.first { $0.engine == engine }?.openOptions(item.id, in: space)
    }

    // MARK: - Actions - Popup cycle

    /// The next popup Open Next Extension opens in `pool`'s window.
    private func nextPopup(in pool: BrowserPlatformPagePool, space: SpaceModel) -> ExtensionPopupStep? {
        let shown = installed(in: space).filter { $0.enabled && $0.pinned }.map { item in
            let action = action(of: item, in: pool, space: space)
            return ExtensionAction(
                id: item.id, name: item.name, badge: "", icon: nil, pinned: true, enabled: action.isEnabled,
                hasPopup: action.hasPopup)
        }
        let showing = places.lazy.compactMap { $0.shownPopup(in: pool) }.first
        return try? core?.query(NextExtensionPopup(pinned: shown, page: [], showing: showing))
    }

    func opensNextPopup(in pool: BrowserPlatformPagePool, space: SpaceModel) -> Bool {
        guard let step = nextPopup(in: pool, space: space) else { return false }
        return step.extensionID != nil || step.closesPopup
    }

    /// Opens the popup after the one that shows, or closes the last. It runs a
    /// turn later: the key can come from inside the popup, which must not go
    /// while it hands the key on.
    func openNextPopup(in pool: BrowserPlatformPagePool, space: SpaceModel) {
        Task {
            guard let step = nextPopup(in: pool, space: space) else { return }
            for place in places { place.closePopup(in: pool) }
            guard let item = installed(in: space).first(where: { $0.id == step.extensionID }) else { return }
            perform(item, in: pool, space: space)
        }
    }

    // MARK: - Actions - Changes

    func change(_ item: InstalledExtension, _ change: ExtensionChange, in space: SpaceModel) {
        send(ChangeExtension(spaceID: space.id, extensionID: item.id, change: change))
    }

    func move(_ extensionID: String, before otherID: String?, in space: SpaceModel) {
        send(MovePinnedExtension(spaceID: space.id, extensionID: extensionID, beforeExtensionID: otherID))
    }

    func setSites(_ access: ExtensionSiteAccess, of item: InstalledExtension, in space: SpaceModel) {
        send(SetExtensionSites(spaceID: space.id, extensionID: item.id, access: access))
    }

    /// Lets `item` use `host` too, or no more.
    func setAllowed(_ allowed: Bool, on host: String, of item: InstalledExtension, in space: SpaceModel) {
        let sites = (item.siteAccess?.sites ?? []).filter { $0 != host } + (allowed ? [host] : [])
        setSites(ExtensionSiteAccess(onlyOnSites: true, sites: sites), of: item, in: space)
    }

    /// Whether a newer version of `item` waits for the person's say.
    func holdsUpdate(of item: InstalledExtension, in space: SpaceModel) -> Bool {
        places.contains { $0.holdsUpdate(of: item.id, in: space) }
    }

    /// Asks the core for an intent, saying why when it refuses.
    @discardableResult
    func send(_ intent: some Intent, reportsRefusal: Bool = true) -> Bool {
        guard let core else { return false }
        do {
            _ = try core.send(intent)
            return true
        } catch {
            if reportsRefusal, let message = error.message { notify(String(localized: message)) }
            return false
        }
    }

    private func notify(_ message: String) {
        BrowserNoticeCenter.shared.post(BrowserNotice(message: message, systemImage: "puzzlepiece.extension"))
    }

    // MARK: - Actions - Installs

    /// Whether `extensionID` is being added to `space`.
    func isInstalling(_ extensionID: String, in spaceID: UUID) -> Bool {
        core?.state.extensionInstalls.values.contains {
            $0.extensionID == extensionID && $0.spaceID == spaceID && !$0.stage.hasEnded
        } == true
    }

    /// Adds the extension to the Space, once the person agrees, and says why
    /// when it could not. Returns once it ended.
    func install(_ extensionID: String, in spaceID: UUID) async {
        guard !isInstalling(extensionID, in: spaceID) else { return }
        let installID = UUID()
        guard
            send(
                InstallExtension(
                    installID: installID, spaceID: spaceID, extensionID: extensionID, copySpaceIDs: [],
                    preApproved: false))
        else { return }
        while let state = core?.state.extensionInstalls[installID], !state.stage.hasEnded {
            try? await Task.sleep(for: Self.installCheckInterval)
        }
        guard let state = core?.state.extensionInstalls[installID] else { return }
        if let failure = state.failure {
            if failure != .canceled { notify(String(localized: failure.message)) }
            return
        }
        #if os(iOS)
            if state.stage == .installed { await announceInstall(extensionID, in: spaceID) }
        #endif
    }

    // MARK: - Actions - Copies

    /// The other Spaces `item` could be added to.
    func destinations(for item: InstalledExtension, from space: SpaceModel) -> [UUID] {
        _ = core?.state.installedExtensions
        return (try? core?.query(ExtensionCopyDestinations(spaceID: space.id, extensionID: item.id)))?.spaceIDs ?? []
    }

    // MARK: - Actions - Store

    /// Does what a store listing's button asked on `pageID`, in that page's
    /// own Space, and returns once it is done.
    func answerListing(_ extensionID: String, removes: Bool, on pageID: UUID) async {
        guard let core, let page = core.state.pages[pageID],
            let space = core.state.workspaces[page.workspaceID]?.spaces.model(page.spaceID)
        else { return }
        guard removes else { return await install(extensionID, in: space.id) }
        guard let item = installed(in: space).first(where: { $0.id == extensionID }) else { return }
        confirmRemoval(item, in: space)
    }
}

extension Engines {
    /// The app's extensions, when some engine of the composition runs them.
    var browserExtensions: BrowserExtensions? { extensions as? BrowserExtensions }
    #if os(macOS)
        /// The Mac's extensions, when some engine of the composition runs them.
        var macExtensions: BrowserExtensions? { browserExtensions }
    #endif
}
