import Foundation

/// One walk of a workspace in the read model supplies both runtime
/// reconciliation and archive retention. The platform still controls how pages
/// are released and presented.
@MainActor
struct BrowserPageReconciliation {
    // MARK: - Variables

    let validAssignments: Set<BrowserTabRuntimeAssignment>
    let invalidTabIDs: Set<UUID>
    let tabIDsToArchive: Set<UUID>
    let navigationContexts: [(page: BrowserPlatformPage, tab: BrowserPageTab)]
    let retainedTabIDsByProfileID: [UUID: Set<UUID>]

    // MARK: - Initializers

    /// Reconciles `residentPages` with `workspace`, whose tabs wear the icons
    /// `images` keeps. A workspace the core no longer holds keeps no page.
    init(
        workspace: WorkspaceModel?,
        images: FaviconAssets,
        residentPages: some Sequence<(UUID, BrowserPlatformPage)>
    ) {
        var tabsByID: [UUID: (tab: TabStateModel, assignment: BrowserTabRuntimeAssignment)] = [:]
        var archivedAssignments: [UUID: BrowserSpaceRuntimeAssignment] = [:]
        var keptTabIDsByProfileID: [UUID: Set<UUID>] = [:]
        for space in workspace?.spaces.models ?? [] {
            let spaceAssignment = BrowserSpaceRuntimeAssignment(space: space)
            for tab in space.tabs.models {
                let assignment = BrowserTabRuntimeAssignment(
                    tabID: tab.id, spaceID: space.id, profileID: space.profileID)
                precondition(tabsByID[tab.id] == nil)
                tabsByID[tab.id] = (tab, assignment)
            }
            for archived in space.archive.entries {
                precondition(archivedAssignments[archived.tab.id] == nil)
                archivedAssignments[archived.tab.id] = spaceAssignment
            }
            keptTabIDsByProfileID[space.profileID, default: []].formUnion(space.tabIDs)
        }
        validAssignments = Set(tabsByID.values.lazy.map(\.assignment))
        retainedTabIDsByProfileID = keptTabIDsByProfileID

        var invalid: Set<UUID> = []
        var toArchive: Set<UUID> = []
        var contexts: [(page: BrowserPlatformPage, tab: BrowserPageTab)] = []
        for (tabID, page) in residentPages {
            // A pinned tab a group shares keeps the page it opened in any
            // Space of the group that shows it.
            if let entry = tabsByID[tabID], entry.tab.nativeContent == nil,
                entry.assignment.spaceID == page.spaceID
                    || workspace?.spaces.model(page.spaceID)?.shownTab(tabID) != nil,
                entry.assignment.profileID == page.profileID
            {
                contexts.append((page, BrowserPageTab(entry.tab, images: images)))
                continue
            }
            invalid.insert(tabID)
            if let assignment = archivedAssignments[tabID],
                assignment.spaceID == page.spaceID,
                assignment.profileID == page.profileID
            {
                toArchive.insert(tabID)
            }
        }
        invalidTabIDs = invalid
        tabIDsToArchive = toArchive
        navigationContexts = contexts
    }

    // MARK: - Actions - Observation

    /// Register the inputs to host reconciliation without reading the whole
    /// tab record, which would also observe every activation timestamp.
    static func observeInputs(of workspace: WorkspaceModel?, host: BrowserPageHost, images: FaviconAssets) {
        _ = host.revision
        _ = host.nativeTabs.residencyRevision
        _ = workspace?.spaceDeletions
        for space in workspace?.spaces.models ?? [] {
            _ = space.profileID
            _ = space.membership
            _ = space.pinOwnerID
            _ = space.splitGroups
            _ = space.archive.entries
            _ = space.requiresAuthentication
            _ = space.settings.credentialPreferences
            for tab in space.tabs.models {
                _ = tab.nativeContent
                _ = tab.placement
                guard host.runtimes[tab.id] != nil else { continue }
                _ = BrowserTabIconSessionItem(tab, images: images)
                _ = tab.pageIconIsCurrent
                _ = tab.displayTitle
                _ = tab.customTitle
                _ = tab.savedURL
                _ = tab.keepsPageLoaded
            }
        }
    }
}
