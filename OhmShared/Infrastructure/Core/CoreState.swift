import Foundation
import Observation

/// The Swift read model of the core's state. Views read it directly; only the
/// changes `OhmKernel` receives update it, each through its own
/// `apply(to:)` in a `Changes/Area/Change+CoreState.swift` file. It is
/// observable per entity: each workspace, Space, tab, folder and window is
/// an object of its own that notifies only when one of its values really
/// changes.
///
/// Every value is stored before it is announced, so a view that renders
/// while a change is announced reads the new value; see
/// `BrowserStoreFirstObservable`.
@MainActor
@Observable
final class CoreState {
    // MARK: - Variables

    /// Each workspace attached to this device, by workspace. The dictionary
    /// changes only when a workspace joins or leaves.
    var workspaces: [UUID: WorkspaceModel] { observed(\.workspacesStorage, as: \.workspaces) }
    @ObservationIgnored var workspacesStorage: [UUID: WorkspaceModel] = [:]
    /// The images tabs wear, which the platform keeps and the core never sees.
    let favicons = FaviconAssets()
    /// This run's download records, newest first.
    @ObservationIgnored @ObservedValue var downloads: [DownloadState] = []
    /// What each open window shows, by window. The dictionary changes only
    /// when a window opens or closes.
    var windows: [UUID: WindowStateModel] { observed(\.windowsStorage, as: \.windows) }
    @ObservationIgnored var windowsStorage: [UUID: WindowStateModel] = [:]
    /// Each page this device hosts, by page: its owner, its engine, where it
    /// stands there and its live state. The dictionary changes only when a
    /// page opens or goes, so a page's new title redraws only its readers.
    var pages: [UUID: PageStateModel] { observed(\.pagesStorage, as: \.pages) }
    @ObservationIgnored var pagesStorage: [UUID: PageStateModel] = [:]
    /// Per-tab lookup index of open pages so tab rows do not scan `pages` or
    /// redraw when unrelated tabs open or close.
    @ObservationIgnored var pageIDsByTabID: [UUID: [UUID]] = [:]
    @ObservationIgnored private var tabPageSlots: [UUID: ObservedSlot] = [:]

    /// What the content filter stopped of the document each page shows, by
    /// page. A page nothing was stopped on yet is absent.
    @ObservationIgnored @ObservedValue var pageBlocking: [UUID: PageBlocking] = [:]
    /// The engines this device registered, with what each supports and which
    /// one new pages open on, as the core last published them. Nil until an
    /// engine registers.
    @ObservationIgnored @ObservedValue var engines: EngineRoster? = nil
    /// Ordinary engine choices on this device. Private site choices are absent.
    @ObservationIgnored @ObservedValue var enginePreferences = EnginePreferences(defaultEngine: nil, rules: [])
    /// How this device shows pages: the zoom a page starts at, what a page
    /// out of sight keeps doing, and whether pages may draw faster than 60
    /// frames a second.
    @ObservationIgnored @ObservedValue var pagePreferences = PagePreferences.default
    /// Where each Space's downloads go on this device, for the Spaces that do
    /// not keep the device's Downloads folder.
    @ObservationIgnored @ObservedValue var downloadPreferences: [SpaceDownloadPreferences] = []
    /// The newest file revision the core has on disk, counting the stored
    /// session's edits and this device's saved windows; zero before its first
    /// save and for a core that keeps nothing.
    @ObservationIgnored @ObservedValue var savedRevision: Int64 = 0
    /// Why the core's last save failed, until a later save succeeds.
    @ObservationIgnored @ObservedValue var storageFailure: StorageFailure? = nil
    /// Why the core could not stage the session's latest edits for sync, until
    /// a later stage succeeds.
    @ObservationIgnored @ObservedValue var syncStagingFailure: SyncStagingFailure? = nil
    /// What the stored session's sync journal holds, as the core last
    /// published it: its records and those waiting to upload. Nil until the
    /// core attaches the journal, and for a core that keeps nothing.
    @ObservationIgnored @ObservedValue var syncJournal: SyncJournalChanged? = nil
    /// The site permission choices each Space keeps, in the order the settings
    /// list them, as the core last published them. A Space missing here keeps
    /// none.
    @ObservationIgnored @ObservedValue var sitePermissions: [UUID: [SitePermissionRecordState]] = [:]
    /// The extensions each profile has, whichever engine runs them, as the core
    /// last published them. A profile missing here has not been listed yet, or
    /// a locked Space browses with it.
    @ObservationIgnored @ObservedValue var installedExtensions: [UUID: [InstalledExtension]] = [:]
    /// Each extension install of this run as the core last published it, by
    /// install, the ended ones included.
    @ObservationIgnored @ObservedValue var extensionInstalls: [UUID: ExtensionInstallState] = [:]
    /// Advances with every site permission change the core publishes, so a
    /// view that asks the core for a decision redraws when any choice changes.
    @ObservationIgnored @ObservedValue var sitePermissionRevision: UInt64 = 0
    /// The keys each command this device offers answers to, in the order the
    /// settings list them, as the core last published them.
    @ObservationIgnored @ObservedValue var shortcutBindings: [ShortcutBinding] = []
    /// The same bindings, by command.
    @ObservationIgnored @ObservedValue var shortcuts: [ShortcutCommand: ShortcutBinding] = [:]
    /// Whether the person changed any shortcut, including one this device
    /// does not offer.
    @ObservationIgnored @ObservedValue var shortcutsAreCustomized: Bool = false
    /// This device's link preferences, as the core last published them.
    @ObservationIgnored @ObservedValue var linkPreferences: LinkPreferences? = nil
    /// Every filter list as the settings show it, as the core last published them.
    @ObservationIgnored @ObservedValue var filterLists = FilterLists(
        isOn: true, isCustomized: false, kinds: [], lists: [], customLists: [], customFilters: "", schedule: .automatic)
    /// The content rule lists a page that blocks applies, as the core last
    /// published them. Nil until WebKit's binding first asks for them.
    @ObservationIgnored @ObservedValue var contentRuleLists: ContentRuleListSet? = nil
    /// Counts the filters the core put in force for what documents hide.
    @ObservationIgnored @ObservedValue var cosmeticFilterRevision: Int = 0
    /// The sites where Spaces block no ads or trackers.
    @ObservationIgnored @ObservedValue var blockingSites: [SiteContentBlocking] = []
    /// This device's search catalog, its providers as the device searches with
    /// them and its default search, as the core last published them. Nil only
    /// until the launch restores the catalog.
    @ObservationIgnored @ObservedValue var searchCatalog: SearchCatalogChanged? = nil
    /// Whether this device has completed setup, as the core last published
    /// it. Nil until the launch adopts it.
    @ObservationIgnored @ObservedValue var setupCompleted: Bool? = nil
    /// This process's access to each Space that holds a grant or is waiting on
    /// the device owner, as the core last published it. A Space missing here
    /// holds no grant.
    var spaceAccess: [UUID: SpaceLockChanged] {
        observed(\.spaceAccessStorage, as: \.spaceAccess)
    }
    @ObservationIgnored var spaceAccessStorage: [UUID: SpaceLockChanged] = [:]

    // MARK: - Initializers

    init() {
        favicons.mayFetchIcon = { [weak self] tabID in
            self?.workspacesStorage.values.contains { !$0.kind.isPrivate && $0.holds(tabID: tabID) } == true
        }
    }

    // MARK: - Actions - Pages

    /// The active page held by an engine for `tabID`, observing only that tab.
    func enginePage(forTab tabID: UUID) -> PageStateModel? {
        tabPageSlot(for: tabID).read()
        guard let ids = pageIDsByTabID[tabID] else { return nil }
        for id in ids {
            if let page = pagesStorage[id], page.phase.holdsEnginePage { return page }
        }
        return nil
    }

    func indexPageOpened(_ page: PageStateModel) {
        guard let tabID = page.tabID else { return }
        pageIDsByTabID[tabID, default: []].append(page.id)
        tabPageSlots[tabID]?.announce()
    }

    func indexPageChanged(pageID: UUID, from oldTabID: UUID?, to newTabID: UUID?, phaseChanged: Bool) {
        if oldTabID != newTabID {
            if let oldTabID, var ids = pageIDsByTabID[oldTabID] {
                ids.removeAll { $0 == pageID }
                pageIDsByTabID[oldTabID] = ids.isEmpty ? nil : ids
                tabPageSlots[oldTabID]?.announce()
            }
            if let newTabID {
                if pageIDsByTabID[newTabID]?.contains(pageID) != true {
                    pageIDsByTabID[newTabID, default: []].append(pageID)
                }
                tabPageSlots[newTabID]?.announce()
            }
        } else if phaseChanged, let newTabID {
            tabPageSlots[newTabID]?.announce()
        }
    }

    func indexPageRemoved(_ page: PageStateModel) {
        guard let tabID = page.tabID, var ids = pageIDsByTabID[tabID] else { return }
        ids.removeAll { $0 == page.id }
        pageIDsByTabID[tabID] = ids.isEmpty ? nil : ids
        tabPageSlots[tabID]?.announce()
    }

    private func tabPageSlot(for tabID: UUID) -> ObservedSlot {
        if let slot = tabPageSlots[tabID] { return slot }
        let slot = ObservedSlot()
        tabPageSlots[tabID] = slot
        return slot
    }

    // MARK: - Actions - Shortcuts

    /// Stores every offered command's shortcut binding at once.
    func setShortcuts(bindings: [ShortcutBinding], isCustomized: Bool) {
        shortcutBindings = bindings
        shortcuts = Dictionary(bindings.map { ($0.command, $0) }, uniquingKeysWith: { first, _ in first })
        shortcutsAreCustomized = isCustomized
    }
}

extension CoreState: BrowserStoreFirstObservable {}
