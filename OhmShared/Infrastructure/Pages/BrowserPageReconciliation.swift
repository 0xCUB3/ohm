import Foundation

/// One walk of a workspace in the read model supplies both runtime
/// reconciliation and archive retention. The platform still controls how pages
/// are released and presented.
@MainActor
struct BrowserPageReconciliation {
    // MARK: - Types

    /// Resident tab navigation metadata tracked apart from structural membership
    /// so a background tab's title or favicon update never triggers a full
    /// workspace reconciliation walk.
    struct ResidentMetadata: Equatable, Sendable {
        let icon: BrowserTabIconSessionItem
        let pageIconIsCurrent: Bool
        let displayTitle: String
        let customTitle: String?
        let savedURL: String?
        let keepsPageLoaded: Bool

        @MainActor
        init(_ tab: TabStateModel, images: FaviconAssets) {
            icon = BrowserTabIconSessionItem(tab, images: images)
            pageIconIsCurrent = tab.pageIconIsCurrent
            displayTitle = tab.displayTitle
            customTitle = tab.customTitle
            savedURL = tab.savedURL
            keepsPageLoaded = tab.keepsPageLoaded
        }
    }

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

    /// Register structural membership, ownership, lock, and credential inputs
    /// without reading tab titles, icons, or activation timestamps.
    static func observeStructureInputs(of workspace: WorkspaceModel?, host: BrowserPageHost) {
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
            }
        }
    }

    /// Reads navigation metadata for resident tabs only, avoiding walks across
    /// non-resident tabs and Spaces.
    static func residentMetadata(
        in workspace: WorkspaceModel?, host: BrowserPageHost, images: FaviconAssets
    ) -> [UUID: ResidentMetadata] {
        _ = host.revision
        guard !host.runtimes.isEmpty, let workspace else { return [:] }
        var metadata: [UUID: ResidentMetadata] = [:]
        metadata.reserveCapacity(host.runtimes.count)
        for (tabID, runtime) in host.runtimes {
            guard let tab = workspace.spaces.model(runtime.page.spaceID)?.shownTab(tabID) else { continue }
            metadata[tabID] = ResidentMetadata(tab, images: images)
        }
        return metadata
    }

    /// Reads icon inputs for resident tabs only, avoiding walks across
    /// non-resident tabs and Spaces.
    static func residentTabIcons(
        in workspace: WorkspaceModel?, host: BrowserPageHost, images: FaviconAssets
    ) -> [UUID: BrowserTabIconSessionItem] {
        _ = host.revision
        guard !host.runtimes.isEmpty, let workspace else { return [:] }
        var icons: [UUID: BrowserTabIconSessionItem] = [:]
        icons.reserveCapacity(host.runtimes.count)
        for (tabID, runtime) in host.runtimes {
            if let item = BrowserTabIconSessionState.item(
                for: tabID, in: workspace.spaces.model(runtime.page.spaceID), images: images)
            {
                icons[tabID] = item
            }
        }
        return icons
    }
}
