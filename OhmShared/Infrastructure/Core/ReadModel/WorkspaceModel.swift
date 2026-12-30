import Foundation

/// A workspace attached to this device, as the read model keeps it: what kind
/// of session it is, its own members and its Spaces in order. Each Space is an
/// object of its own, so a change inside one Space never notifies the readers
/// of the Space list. Each of its own values is stored before it is
/// announced; see `ObservedValue`.
///
/// The workspace also announces its session as a whole: `sessionRevision`
/// advances once for each batch of the core's changes that changed any of
/// it, for the few readers that follow the whole session, such as a window's
/// page host bringing its pages in line.
@MainActor
final class WorkspaceModel: Identifiable {
    // MARK: - Variables

    let id: UUID
    let kind: WorkspaceKind
    let spaces: ObservedList<SpaceModel>
    /// Space deletions under way on this device.
    @ObservedValue private(set) var spaceDeletions: [SpaceDeletionState]
    /// The app-wide preferences, or nil before the settings kept before the
    /// core owned them are imported. Preferences change together and seldom,
    /// so they are one observed value.
    @ObservedValue private(set) var appPreferences: AppPreferences?
    /// The Space a launch opens.
    @ObservedValue private(set) var defaultSpaceID: UUID?
    /// The session is still the disposable first-install seed.
    @ObservedValue private(set) var isDisposableSeed: Bool
    /// Advances once for each batch of the core's changes that changed the
    /// session, after the batch is applied.
    @ObservedValue private(set) var sessionRevision: UInt64 = 0
    /// Whether a change of the batch being applied changed the session.
    private var changedInBatch = false

    /// Every tab the workspace holds, open or archived.
    var tabIDs: [UUID] {
        spaces.models.flatMap(\.tabIDs)
    }

    // MARK: - Initializers

    init(_ change: WorkspaceOpened) {
        id = change.workspaceID
        kind = change.kind
        spaces = ObservedList(change.session.spaces)
        spaceDeletions = change.session.spaceDeletions
        appPreferences = change.session.appPreferences
        defaultSpaceID = change.session.defaultSpaceID
        isDisposableSeed = change.session.disposableSeedMarker != nil
        linkSpaces()
    }

    // MARK: - Actions - Reading

    /// Whether any Space of the workspace holds the tab, open or archived.
    func holds(tabID: UUID) -> Bool {
        spaces.models.contains { $0.holds(tabID: tabID) }
    }

    /// Whether any Space of the workspace holds the tab open.
    func holdsOpen(tabID: UUID) -> Bool {
        spaces.models.contains { $0.tabs.holdsWithoutObservation(tabID) }
    }

    // MARK: - Actions - Batches

    /// A change of the batch being applied changed the session.
    func sessionChanged() {
        changedInBatch = true
    }

    /// The batch ended: the session announces itself once when a change of
    /// the batch changed it. Answers whether it did.
    @discardableResult
    func finishBatch() -> Bool {
        guard changedInBatch else { return false }
        changedInBatch = false
        sessionRevision &+= 1
        return true
    }

    // MARK: - Actions - Changes

    /// The workspace joined again: it takes the whole session, keeping the
    /// object of every record the session still holds.
    func apply(_ change: WorkspaceOpened) {
        precondition(change.workspaceID == id, "A WorkspaceModel takes only its own workspace's session.")
        spaces.replace(with: change.session.spaces)
        linkSpaces()
        apply(
            WorkspaceChanged(
                workspaceID: id, defaultSpaceID: change.session.defaultSpaceID,
                isDisposableSeed: change.session.disposableSeedMarker != nil,
                spaceDeletions: change.session.spaceDeletions))
        apply(AppPreferencesChanged(workspaceID: id, preferences: change.session.appPreferences))
    }

    func apply(_ change: WorkspaceChanged) {
        defaultSpaceID = change.defaultSpaceID
        isDisposableSeed = change.isDisposableSeed
        spaceDeletions = change.spaceDeletions
    }

    func apply(_ change: AppPreferencesChanged) {
        appPreferences = change.preferences
    }

    /// The `removed` Spaces are gone and each `added` Space arrives whole
    /// after the Spaces that stay. A Space named in both arrives again whole
    /// and keeps its object, which takes the Space's new records.
    func apply(_ change: SpacesChanged) {
        let gone = Set(change.removed)
        let staying = spaces.models.map(\.id).filter { !gone.contains($0) }
        let stayingIDs = Set(staying)
        let arriving = Set(change.added.map(\.id))
        let order = change.order ?? staying + change.added.map(\.id).filter { !stayingIDs.contains($0) }
        spaces.apply(updated: change.added, removed: change.removed.filter { !arriving.contains($0) }, order: order)
        linkSpaces()
    }

    /// Lets each Space read the others of its workspace, as a Sub-Space reads
    /// the pinned tabs its group shares.
    private func linkSpaces() {
        for space in spaces.models where space.siblings !== spaces { space.siblings = spaces }
    }
}
